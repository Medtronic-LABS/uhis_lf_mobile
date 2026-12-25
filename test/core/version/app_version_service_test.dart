import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/api/endpoints.dart';
import 'package:uhis_next/core/api/frappe_client.dart';
import 'package:uhis_next/core/version/app_version_service.dart';

const _user = 'sk1';

/// Per-user, like [SecureAppVersionPolicyStore]; [policy] is [_user]'s.
class _MemoryStore implements AppVersionPolicyStore {
  final Map<String?, AppVersionPolicy> byUser = {};
  int writes = 0;

  AppVersionPolicy? get policy => byUser[_user];
  set policy(AppVersionPolicy? p) =>
      p == null ? byUser.remove(_user) : byUser[_user] = p;

  @override
  Future<AppVersionPolicy?> read(String? userName) async => byUser[userName];

  @override
  Future<void> write(String? userName, AppVersionPolicy p) async {
    writes++;
    byUser[userName] = p;
  }
}

/// Answers every request with [body] and records the last request.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.body, {this.status = 200});
  final Object body;
  final int status;
  RequestOptions? last;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    last = options;
    return ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

AppVersionPolicy _policy({int min = 7, int latest = 9, bool exempt = false}) =>
    AppVersionPolicy(
      minAppVersionCode: min,
      minAppVersionLabel: 'v1.0.$min',
      latestAppVersionCode: latest,
      latestAppVersionLabel: 'v1.0.$latest',
      versionCheckExempt: exempt,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ApiClient api;
  setUpAll(() async => api = await ApiClient.create());
  setUp(AppVersionService.invalidateSessionCache);

  AppVersionService service({
    required int installed,
    required _MemoryStore store,
    AppVersionPolicy? Function()? server,
  }) => AppVersionService(
    api,
    store: store,
    installedVersionCode: () => installed,
    fetchPolicy: () async {
      final p = server?.call();
      if (p == null) throw Exception('offline');
      return p;
    },
  );

  test('checkUrl points at Frappe get_controls', () {
    expect(
      AppVersionService.checkUrl(),
      endsWith('/api/method/spice_next_core.api.controls.get_controls'),
    );
  });

  group('AppVersionPolicy.fromControls (LEAP-258)', () {
    test('reads codes and names from the get_controls body', () {
      final p = AppVersionPolicy.fromControls({
        'minAppVersionCode': 18,
        'minAppVersion': '1.1.3',
        'latestAppVersionCode': 21,
        'latestAppVersion': '1.1.5',
        'language': 'bn',
        'AIFeature': true,
      })!;
      expect(p.minAppVersionCode, 18);
      expect(p.minAppVersionLabel, '1.1.3');
      expect(p.latestAppVersionCode, 21);
      expect(p.latestAppVersionLabel, '1.1.5');
      expect(p.versionCheckExempt, isFalse);
    });

    test('codes not set by the admin (0) never block or prompt', () {
      final p = AppVersionPolicy.fromControls({
        'minAppVersionCode': 0,
        'minAppVersion': '',
        'latestAppVersionCode': 0,
        'latestAppVersion': '',
      })!;
      expect(p.evaluate(1), isA<AppVersionUpToDate>());
    });

    test('backend without the codes → null, so the cache is kept', () {
      expect(
        AppVersionPolicy.fromControls({
          'minAppVersion': '1.4.0',
          'latestAppVersion': '1.6.2',
        }),
        isNull,
      );
      expect(AppVersionPolicy.fromControls('nope'), isNull);
    });

    test('survives the on-device cache round trip', () {
      final p = AppVersionPolicy.fromControls({
        'minAppVersionCode': 18,
        'minAppVersion': '1.1.3',
        'latestAppVersionCode': 21,
        'latestAppVersion': '1.1.5',
      })!;
      final back = AppVersionPolicy.fromJson(p.toJson())!;
      expect(back.minAppVersionCode, 18);
      expect(back.latestAppVersionLabel, '1.1.5');
    });
  });

  group('AppVersionService fetch from Frappe', () {
    FrappeClient client(_FakeAdapter adapter) {
      final dio = Dio(BaseOptions(baseUrl: 'https://example.test/admin-api'))
        ..httpClientAdapter = adapter;
      return FrappeClient(
        baseUrl: 'https://example.test/admin-api',
        authTokenProvider: () async => 'tok',
        tenantIdProvider: () async => '7',
        dio: dio,
      );
    }

    test(
      'POSTs get_controls with the session token and applies the policy',
      () async {
        final adapter = _FakeAdapter({
          'message': {
            'minAppVersionCode': 18,
            'minAppVersion': '1.1.3',
            'latestAppVersionCode': 21,
            'latestAppVersion': '1.1.5',
          },
        });
        final store = _MemoryStore();
        final s = AppVersionService(
          api,
          store: store,
          controlsClient: client(adapter),
          installedVersionCode: () => 17,
        );

        final r = await s.check(userName: _user);
        expect(r, isA<AppVersionUpdateRequired>());
        expect((r as AppVersionUpdateRequired).minVersionLabel, '1.1.3');
        expect(store.policy?.minAppVersionCode, 18);
        expect(adapter.last?.method, 'POST');
        expect(adapter.last?.path, Endpoints.spiceNextCoreControls);
        expect(adapter.last?.headers['X-Auth-Token'], 'Bearer tok');
        expect(adapter.last?.headers['tenantId'], '7');
      },
    );

    test('server error falls back to the cached policy', () async {
      final store = _MemoryStore()..policy = _policy();
      final s = AppVersionService(
        api,
        store: store,
        controlsClient: client(_FakeAdapter({'exc': 'boom'}, status: 500)),
        installedVersionCode: () => 6,
      );
      expect(await s.check(userName: _user), isA<AppVersionUpdateRequired>());
    });
  });

  group('AppVersionPolicy.evaluate', () {
    test('below minimum → update required with the min label', () {
      final r = _policy().evaluate(6);
      expect(r, isA<AppVersionUpdateRequired>());
      expect((r as AppVersionUpdateRequired).minVersionLabel, 'v1.0.7');
    });

    test('between minimum and latest → optional update', () {
      final r = _policy().evaluate(8);
      expect(r, isA<AppVersionUpdateAvailable>());
      expect((r as AppVersionUpdateAvailable).latestVersionLabel, 'v1.0.9');
    });

    test('at or above latest → up to date', () {
      expect(_policy().evaluate(9), isA<AppVersionUpToDate>());
      expect(_policy().evaluate(10), isA<AppVersionUpToDate>());
    });

    test('exempt user is never blocked', () {
      expect(_policy(exempt: true).evaluate(1), isA<AppVersionUpToDate>());
    });

    test('unknown installed code never blocks', () {
      expect(_policy().evaluate(0), isA<AppVersionUpToDate>());
    });
  });

  group('AppVersionPolicy.fromJson', () {
    test('parses the leapfrog-ai-service body', () {
      final p = AppVersionPolicy.fromJson({
        'status': true,
        'minAppVersionCode': 14,
        'minAppVersionLabel': '1.1.0',
        'latestAppVersionCode': '15',
        'latestAppVersionLabel': '1.1.1',
        'versionCheckExempt': false,
      })!;
      expect(p.minAppVersionCode, 14);
      expect(p.latestAppVersionCode, 15);
      expect(p.latestAppVersionLabel, '1.1.1');
    });

    test('missing minimum → null (never blocks on an unreadable policy)', () {
      expect(AppVersionPolicy.fromJson({'message': 'x'}), isNull);
      expect(AppVersionPolicy.fromJson('nope'), isNull);
    });

    test('latest defaults to minimum when absent', () {
      final p = AppVersionPolicy.fromJson({'minAppVersionCode': 5})!;
      expect(p.latestAppVersionCode, 5);
    });
  });

  group('AppVersionService.check', () {
    test('fetches, caches and evaluates the server policy', () async {
      final store = _MemoryStore();
      final s = service(installed: 6, store: store, server: _policy);

      expect(await s.check(userName: _user), isA<AppVersionUpdateRequired>());
      expect(store.policy?.minAppVersionCode, 7);
    });

    test('offline falls back to the cached policy', () async {
      final store = _MemoryStore()..policy = _policy();
      final s = service(installed: 6, store: store);

      expect(await s.check(userName: _user), isA<AppVersionUpdateRequired>());
    });

    // Review on #801: Frappe applies a user's override to their response, so
    // an exempt login's policy must not decide for the next user.
    test("one user's policy is not used for another user", () async {
      final store = _MemoryStore();
      final exempt = service(
        installed: 6,
        store: store,
        server: () => _policy(min: 1, latest: 1),
      );
      await exempt.check(userName: 'qa');
      final offline = service(installed: 6, store: store);
      expect(
        await offline.check(userName: _user),
        isA<AppVersionCheckFailed>(),
      );
      expect(
        await offline.cachedResult(userName: _user),
        isA<AppVersionUpToDate>(),
      );
      store.policy = _policy();
      expect(
        await offline.cachedResult(userName: _user),
        isA<AppVersionUpdateRequired>(),
      );
      expect(
        await offline.cachedResult(userName: 'qa'),
        isA<AppVersionUpToDate>(),
      );
    });

    test(
      'both codes 0 keeps the saved policy and does not overwrite it',
      () async {
        final store = _MemoryStore()..policy = _policy();
        final s = service(
          installed: 6,
          store: store,
          server: () => _policy(min: 0, latest: 0),
        );
        expect(await s.check(userName: _user), isA<AppVersionUpdateRequired>());
        expect(store.policy?.minAppVersionCode, 7);
        expect(store.writes, 0);
      },
    );

    test(
      'both codes 0 with nothing saved → up to date, nothing saved',
      () async {
        final store = _MemoryStore();
        final s = service(
          installed: 6,
          store: store,
          server: () => _policy(min: 0, latest: 0),
        );
        expect(await s.check(userName: _user), isA<AppVersionUpToDate>());
        expect(store.writes, 0);
      },
    );

    test('a minimum of 1 lifts a saved block', () async {
      final store = _MemoryStore()..policy = _policy();
      final s = service(
        installed: 6,
        store: store,
        server: () => _policy(min: 1, latest: 0),
      );
      expect(await s.check(userName: _user), isA<AppVersionUpToDate>());
      expect(store.policy?.minAppVersionCode, 1);
    });

    test('offline with nothing cached → check failed', () async {
      final s = service(installed: 6, store: _MemoryStore());
      expect(await s.check(userName: _user), isA<AppVersionCheckFailed>());
    });

    test('optional update sets the one-time prompt flag', () async {
      final s = service(installed: 8, store: _MemoryStore(), server: _policy);

      await s.check(userName: _user);
      expect(AppVersionService.needsOptionalPrompt, isTrue);
      expect(AppVersionService.optionalUpdateLabel, 'v1.0.9');

      AppVersionService.markOptionalPromptShown();
      expect(AppVersionService.needsOptionalPrompt, isFalse);

      AppVersionService.invalidateSessionCache();
      expect(AppVersionService.needsOptionalPrompt, isFalse);
    });
  });

  group('AppVersionService.cachedResult', () {
    test('uses the cache only — no policy means up to date', () async {
      var fetched = false;
      final s = AppVersionService(
        api,
        store: _MemoryStore(),
        installedVersionCode: () => 1,
        fetchPolicy: () async {
          fetched = true;
          return _policy();
        },
      );
      expect(await s.cachedResult(userName: _user), isA<AppVersionUpToDate>());
      expect(fetched, isFalse);
    });

    test('enforces a cached minimum without the network', () async {
      final store = _MemoryStore()..policy = _policy();
      final s = service(installed: 6, store: store);
      expect(
        await s.cachedResult(userName: _user),
        isA<AppVersionUpdateRequired>(),
      );
    });
  });
}
