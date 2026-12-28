import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/auth/auth_repository.dart';
import 'package:uhis_next/core/auth/user_hierarchy_service.dart';

/// PR #806 review: `loadCachedOnly()` must never apply the (older) disk copy
/// over a network load, nor one user's copy after a sign-out.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> entity(String villageName) => {
        'villages': [
          {'id': 5, 'name': villageName},
        ],
      };

  /// Tag a disk copy as SK 7's (the fake's signed-in user).
  Map<String, dynamic> mine(Map<String, dynamic> cache) =>
      {...cache, '_ownerUserId': 7};

  test('a failed disk read during a failed load does not block later loads',
      () async {
    // Review round 5 #1: the loads are chained; one failure must not stick.
    final auth = _FakeAuth()
      ..saveGate.complete()
      ..failDiskRead = true;
    final api = await ApiClient.create();
    final adapter = _JsonAdapter({'entity': entity('FRESH')}, status: 500);
    api.dio.httpClientAdapter = adapter;
    final hierarchy = UserHierarchyService(api, auth);

    await hierarchy.prefetch(); // network fails, disk read throws
    expect(hierarchy.villages, isNull);

    adapter.status = 200;
    await hierarchy.prefetch().timeout(const Duration(seconds: 5));
    expect(hierarchy.villages?.single.name, 'FRESH');
  });

  test('after the update, a copy from the old build is kept for its SK',
      () async {
    // Round 6 E: old copies have no owner key. At app start (before any
    // login can replace the stored id) the copy is tagged with the stored
    // user, so that SK still gets village options offline.
    final auth = _FakeAuth(currentUser: 7)
      ..saveGate.complete()
      ..storeSaves = true;
    final hierarchy = UserHierarchyService(await ApiClient.create(), auth);
    auth.diskRead.complete(entity('OLD BUILD'));

    await hierarchy.loadCachedOnly();
    expect(hierarchy.villages?.single.name, 'OLD BUILD');
    expect(auth.saved.single['_ownerUserId'], 7);

    // Signing out and in as another SK: the copy is now 7's, not theirs.
    hierarchy.invalidate();
    auth.currentUser = 8;
    await hierarchy.loadCachedOnly();
    expect(hierarchy.villages, isNull);
  });

  test('the upgrade step never writes the old copy over a fresh one',
      () async {
    // Round 7 #2: the app-start upgrade read is slow; the network load saves
    // its fresh copy first. The upgrade step must then skip its own write,
    // so the old copy never overwrites the fresh one.
    final auth = _FakeAuth()..saveGate.complete();
    final api = await ApiClient.create();
    api.dio.httpClientAdapter = _JsonAdapter({'entity': entity('FRESH')});
    final hierarchy = UserHierarchyService(api, auth);

    await hierarchy.prefetch().timeout(const Duration(seconds: 5));
    expect((auth.saved.single['villages'] as List).single['name'], 'FRESH');

    auth.diskRead.complete(entity('OLD BUILD')); // untagged legacy copy
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(hierarchy.villages?.single.name, 'FRESH');
    expect((auth.saved.last['villages'] as List).single['name'], 'FRESH');
  });

  test('a copy with no owner, or with empty lists, is never used', () async {
    final noOwner = _FakeAuth()..saveGate.complete();
    final h1 = UserHierarchyService(await ApiClient.create(), noOwner);
    noOwner.diskRead.complete({...entity('SOMEONE'), '_ownerUserId': null});
    await h1.loadCachedOnly();
    expect(h1.villages, isNull);

    final empty = _FakeAuth()..saveGate.complete();
    final h2 = UserHierarchyService(await ApiClient.create(), empty);
    empty.diskRead.complete(mine({'villages': <Object>[]}));
    await h2.loadCachedOnly();
    expect(h2.villages, isNull);
  });

  test('a damaged copy changes nothing (no half-loaded lists)', () async {
    // Round 6 C: SS workers and villages parse, sub-villages do not (a
    // non-string key fails Map<String, dynamic>.from).
    final auth = _FakeAuth()..saveGate.complete();
    final hierarchy = UserHierarchyService(await ApiClient.create(), auth);
    auth.diskRead.complete(mine({
      ...entity('X'),
      'ssWorkers': [
        {'id': 3, 'name': 'SS'},
      ],
      'subVillages': [
        {1: 'bad'},
      ],
    }));
    await hierarchy.loadCachedOnly();
    expect(hierarchy.villages, isNull);
    expect(hierarchy.ssWorkers, isNull);
  });

  test('no user id: the lists are not saved as an untagged copy', () async {
    final auth = _FakeAuth(currentUser: null)..saveGate.complete();
    final api = await ApiClient.create();
    api.dio.httpClientAdapter = _JsonAdapter({'entity': entity('FRESH')});
    final hierarchy = UserHierarchyService(api, auth);

    await hierarchy.prefetch();
    expect(hierarchy.villages?.single.name, 'FRESH');
    expect(auth.saved, isEmpty);
  });

  test('a sign-out part-way through saving side data stops the rest',
      () async {
    // Round 5 #3: SK A's area must not be saved after SK A signed out.
    final auth = _FakeAuth()
      ..saveGate.complete()
      ..upazilaGate = Completer<void>();
    final api = await ApiClient.create();
    api.dio.httpClientAdapter = _JsonAdapter({'entity': entity('SK A')});
    final hierarchy = UserHierarchyService(api, auth);

    final load = hierarchy.prefetch();
    await auth.upazilaStarted.future;
    hierarchy.invalidate();
    auth.upazilaGate!.complete();
    await load;

    expect(auth.areaSaves, 0);
    expect(auth.saved, isEmpty);
  });

  test('a disk read that lands while the network load is saving is dropped',
      () async {
    final auth = _FakeAuth();
    final api = await ApiClient.create();
    api.dio.httpClientAdapter = _JsonAdapter({'entity': entity('FRESH')});
    final hierarchy = UserHierarchyService(api, auth);

    // Hold the network load inside its disk write: fresh data is in memory
    // but the load has not finished.
    final fetch = hierarchy.prefetch();
    await auth.saveStarted.future;
    expect(hierarchy.villages?.single.name, 'FRESH');

    final cached = hierarchy.loadCachedOnly();
    auth.diskRead.complete(mine(entity('STALE')));
    await cached;
    expect(hierarchy.villages?.single.name, 'FRESH');

    auth.saveGate.complete();
    await fetch;
    expect(hierarchy.villages?.single.name, 'FRESH');
    // What was written back to disk is the fresh copy, not the stale one.
    expect((auth.saved.last['villages'] as List).single['name'], 'FRESH');
  });

  test('signing out during a network load: the old load is dropped and the '
      "next SK's load runs", () async {
    final auth = _FakeAuth(currentUser: 7)..saveGate.complete();
    final api = await ApiClient.create();
    final responseA = Completer<void>();
    final adapter =
        _JsonAdapter({'entity': entity('SK A VILLAGE')}, gate: responseA);
    api.dio.httpClientAdapter = adapter;
    final hierarchy = UserHierarchyService(api, auth);

    final loadA = hierarchy.prefetch(); // SK A, request still running
    await Future<void>.delayed(Duration.zero);
    hierarchy.invalidate(); // A signs out; B signs in
    auth.currentUser = 8;
    adapter
      ..body = {'entity': entity('SK B VILLAGE')}
      ..gate = null;
    // B's load must run, not be skipped as "already loading".
    await hierarchy.prefetch().timeout(const Duration(seconds: 5));
    expect(hierarchy.villages?.single.name, 'SK B VILLAGE');

    // A's response turns up late; it must not replace B's lists.
    adapter.body = {'entity': entity('SK A VILLAGE')};
    responseA.complete();
    await loadA.timeout(const Duration(seconds: 5), onTimeout: () {});
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(hierarchy.villages?.single.name, 'SK B VILLAGE');
    expect(auth.saved.map((c) => (c['villages'] as List).single['name']),
        everyElement('SK B VILLAGE'),
        reason: "A's result is never written to disk");
  });

  test('while a network load is still running, saves get the disk copy',
      () async {
    final auth = _FakeAuth()..saveGate.complete();
    final api = await ApiClient.create();
    final adapter =
        _JsonAdapter({'entity': entity('FRESH')}, gate: Completer<void>());
    api.dio.httpClientAdapter = adapter;
    final hierarchy = UserHierarchyService(api, auth);

    final fetch = hierarchy.prefetch(); // e.g. offline: waiting on timeouts
    final cached = hierarchy.loadCachedOnly();
    auth.diskRead.complete({...entity('CACHED'), '_ownerUserId': 7});
    await cached;
    expect(hierarchy.villages?.single.name, 'CACHED');

    adapter.gate!.complete();
    await fetch;
    expect(hierarchy.villages?.single.name, 'FRESH');
  });

  test("the disk copy survives sign-out but is only read for its owner",
      () async {
    final auth = _FakeAuth(currentUser: 8)..saveGate.complete();
    final hierarchy = UserHierarchyService(await ApiClient.create(), auth);
    auth.diskRead.complete({...entity('SK A VILLAGE'), '_ownerUserId': 7});

    await hierarchy.loadCachedOnly();
    expect(hierarchy.villages, isNull, reason: "SK B never sees SK A's copy");

    auth.currentUser = 7;
    await hierarchy.loadCachedOnly();
    expect(hierarchy.villages?.single.name, 'SK A VILLAGE');
  });

  test('a disk read started before a sign-out is not applied', () async {
    final auth = _FakeAuth()..saveGate.complete();
    final hierarchy = UserHierarchyService(await ApiClient.create(), auth);

    final cached = hierarchy.loadCachedOnly();
    hierarchy.invalidate();
    auth.diskRead.complete(mine(entity('PREVIOUS USER')));
    await cached;
    expect(hierarchy.villages, isNull);
  });

  test('with nothing else running, the disk copy is applied once', () async {
    final auth = _FakeAuth()..saveGate.complete();
    final hierarchy = UserHierarchyService(await ApiClient.create(), auth);

    final cached = hierarchy.loadCachedOnly();
    auth.diskRead.complete(mine(entity('CACHED')));
    await cached;
    expect(hierarchy.villages?.single.name, 'CACHED');

    final reads = auth.diskReads; // includes the app-start upgrade check
    await hierarchy.loadCachedOnly();
    expect(auth.diskReads, reads);
  });

  group('loadForPush — peerSupervisorId after the LEAP-288 upgrade', () {
    Map<String, dynamic> withProfile(Map<String, dynamic> profile) =>
        mine({...entity('CACHED'), 'skProfile': profile});

    Future<(UserHierarchyService, _JsonAdapter)> start(
      Map<String, dynamic> cache, {
      int status = 200,
    }) async {
      final auth = _FakeAuth()..saveGate.complete();
      final api = await ApiClient.create();
      final adapter = _JsonAdapter(
        {
          'entity': {
            ...entity('FRESH'),
            'userProfile': {
              'id': 402,
              'supervisor': {'id': 31},
            },
          },
        },
        status: status,
      );
      api.dio.httpClientAdapter = adapter;
      final hierarchy = UserHierarchyService(api, auth);
      auth.diskRead.complete(cache);
      return (hierarchy, adapter);
    }

    test('a profile saved before supervisorId is downloaded again', () async {
      final (hierarchy, adapter) = await start(withProfile({'id': '402'}));

      await hierarchy.loadForPush().timeout(const Duration(seconds: 5));

      expect(adapter.userDataCalls, 1);
      expect(hierarchy.skProfile?.supervisorId, 31);
    });

    test('a saved "no supervisor" profile is used as is', () async {
      final (hierarchy, adapter) = await start(
        withProfile(
          const SkProfile(id: '402', name: 'SK').toJson(),
        ),
      );

      await hierarchy.loadForPush();

      expect(adapter.userDataCalls, 0);
      expect(hierarchy.skProfile?.supervisorId, isNull);
    });

    test('a slow network holds the push for maxWait only, loading once',
        () async {
      final (hierarchy, adapter) = await start(withProfile({'id': '402'}));
      adapter.gate = Completer<void>(); // the download hangs

      const wait = Duration(milliseconds: 50);
      await hierarchy.loadForPush(maxWait: wait);
      expect(hierarchy.villages?.single.name, 'CACHED');
      expect(hierarchy.skProfile?.supervisorId, isNull);

      // The next push shares the running download instead of a second one.
      await hierarchy.loadForPush(maxWait: wait);
      expect(adapter.userDataCalls, 1);

      // It lands in the background; later pushes send the supervisor.
      adapter.gate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(hierarchy.skProfile?.supervisorId, 31);
    });
  });

  // LEAP-302: the household Terms and Conditions come with user-data and
  // must survive a restart offline, like the village lists.
  group('household consent', () {
    Map<String, dynamic> withConsent() => {
          ...entity('V'),
          'consentForm': {
            'household': '<p>EN ##LOGGEDIN_USER_NAME##</p>',
            'householdCulture': '<p>BN</p>',
          },
        };

    test('is read from user-data and kept in the disk copy', () async {
      final auth = _FakeAuth()
        ..saveGate.complete()
        ..storeSaves = true;
      final api = await ApiClient.create();
      api.dio.httpClientAdapter = _JsonAdapter({'entity': withConsent()});
      final online = UserHierarchyService(api, auth);

      await online.prefetch().timeout(const Duration(seconds: 5));
      expect(online.householdConsent.english, contains('EN'));
      expect(online.householdConsent.bangla, '<p>BN</p>');
      expect(auth.saved.last['consentForm'], {
        'household': '<p>EN ##LOGGEDIN_USER_NAME##</p>',
        'householdCulture': '<p>BN</p>',
      });

      // Next start, offline: the same text comes back from disk.
      final offline = UserHierarchyService(await ApiClient.create(), auth);
      await offline.loadCachedOnly();
      expect(offline.householdConsent.bangla, '<p>BN</p>');
    });

    test('is cleared on sign-out', () async {
      final auth = _FakeAuth()..saveGate.complete();
      final api = await ApiClient.create();
      api.dio.httpClientAdapter = _JsonAdapter({'entity': withConsent()});
      final hierarchy = UserHierarchyService(api, auth);
      await hierarchy.prefetch().timeout(const Duration(seconds: 5));

      hierarchy.invalidate();
      expect(hierarchy.householdConsent.english, isNull);
      expect(hierarchy.householdConsent.bangla, isNull);
    });
  });
}


class _FakeAuth implements AuthRepository {
  _FakeAuth({this.currentUser = 7});

  int? currentUser;
  bool failDiskRead = false;

  /// Behave like real storage: once something is saved, reads return it.
  bool storeSaves = false;
  Completer<void>? upazilaGate;
  final upazilaStarted = Completer<void>();
  int areaSaves = 0;
  final diskRead = Completer<Map<String, dynamic>?>();
  final saveStarted = Completer<void>();
  final saveGate = Completer<void>();
  final saved = <Map<String, dynamic>>[];
  int diskReads = 0;

  @override
  Future<Map<String, dynamic>?> loadUserHierarchyCache() {
    diskReads++;
    if (failDiskRead) return Future.error(StateError('keystore failure'));
    if (storeSaves && saved.isNotEmpty) return Future.value(saved.last);
    return diskRead.future;
  }

  @override
  Future<void> saveUserHierarchyCache(Map<String, dynamic> cache) async {
    saved.add(cache);
    if (!saveStarted.isCompleted) saveStarted.complete();
    await saveGate.future;
  }

  @override
  Future<int?> userId() async => currentUser;
  @override
  Future<void> clearUserHierarchyCache() async {}
  @override
  Future<void> saveArea(String? label) async => areaSaves++;
  @override
  Future<void> saveUpazila(String? name) async {
    if (!upazilaStarted.isCompleted) upazilaStarted.complete();
    await upazilaGate?.future;
  }
  @override
  Future<void> saveUserFhirId(String? fhirId) async {}
  @override
  Future<void> saveOrganizationFhirId(String? fhirId) async {}
  @override
  Future<void> saveLinkedVillageIds(List<int> ids) async {}
  @override
  Future<void> saveSsWorkerIds(List<int> ids) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.body, {this.gate, this.status = 200});

  Object body;
  int status;

  /// When set, `static-data/user-data` waits for it (cancellable).
  Completer<void>? gate;

  /// `static-data/user-data` calls made.
  int userDataCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path.contains('user-data')) userDataCalls++;
    final g = gate;
    if (g != null && options.path.contains('user-data')) {
      await Future.any([
        g.future,
        if (cancelFuture != null)
          cancelFuture.then((_) => throw DioException.requestCancelled(
                requestOptions: options,
                reason: 'cancelled',
              )),
      ]);
    }
    return _respond();
  }

  ResponseBody _respond() =>
      ResponseBody.fromString(
        jsonEncode(body),
        status,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  void close({bool force = false}) {}
}
