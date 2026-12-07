import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:uhis_next/core/api/frappe_client.dart';
import 'package:uhis_next/core/clinical/guidelines/guideline_engine.dart';
import 'package:uhis_next/core/clinical/guidelines/guideline_models.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/guideline_pack_dao.dart';
import 'package:uhis_next/core/db/sync_meta_dao.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_exceptions.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_limits.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_sync_state.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_sync_service.dart';

import 'guideline_pack_fixtures.dart';

/// Counts full-table reads, to show stored packs are parsed only when a fetch
/// will happen.
class _CountingDao extends GuidelinePackDao {
  _CountingDao(super.db);
  int getAllCalls = 0;

  @override
  Future<List<GuidelinePackRow>> getAll() {
    getAllCalls++;
    return super.getAll();
  }
}

/// Records when packs are written, to order them against the switch write.
class _OrderDao extends GuidelinePackDao {
  _OrderDao(super.db, this.order);
  final List<String> order;

  @override
  Future<void> upsertAll(List<GuidelinePackRow> rows) {
    order.add('packs');
    return super.upsertAll(rows);
  }
}

class _OrderState extends GuidelinePackSyncState {
  _OrderState(super.meta, this.order);
  final List<String> order;

  @override
  Future<void> saveOfflineEnabled(bool enabled) {
    order.add('switch');
    return super.saveOfflineEnabled(enabled);
  }
}

class _FailingIntervalState extends GuidelinePackSyncState {
  _FailingIntervalState(super.meta);

  @override
  Future<void> saveRefreshAfterSeconds(int seconds) =>
      throw _TestDatabaseException();
}

class _FailingSwitchState extends GuidelinePackSyncState {
  _FailingSwitchState(super.meta);

  @override
  Future<void> saveOfflineEnabled(bool enabled) =>
      throw _TestDatabaseException();
}

class _TestDatabaseException extends DatabaseException {
  _TestDatabaseException() : super('write failed');

  @override
  int? getResultCode() => null;

  @override
  dynamic get result => null;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase db;
  late GuidelinePackDao dao;
  late DateTime clock;

  setUp(() async {
    final raw = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
      ),
    );
    db = AppDatabase.forTesting(raw);
    dao = GuidelinePackDao(db);
    clock = DateTime(2026, 12, 1, 8);
  });

  tearDown(() => db.close());

  GuidelinePackSyncService service(
    FakeGuidelinePackRemoteSource remote, {
    Duration retryDelay = Duration.zero,
  }) => GuidelinePackSyncService(
    remote: remote,
    dao: dao,
    state: GuidelinePackSyncState(SyncMetaDao(db)),
    now: () => clock,
    loginRetryDelay: retryDelay,
  );

  /// A small valid stored pack (fake content) so the table has a usable row.
  final seededPayload = jsonEncode({
    'programme': 'ANC',
    'packVersion': 'old',
    'packHash': 'c' * 64,
    'source': 's',
    'pointerCount': 1,
    'scopes': <String, Object?>{},
    'pointers': [
      {
        'id': 'ANC-1.1',
        'section': 's',
        'text': 't',
        'bn': null,
        'trimesters': <int>[],
        'minWeeks': null,
      },
    ],
  });

  Future<void> seed({String? hash}) => dao.upsertAll([
    GuidelinePackRow(
      programme: 'ANC',
      packVersion: 'old',
      packHash: hash ?? 'c' * 64,
      schemaVersion: 1,
      pointerCount: 1,
      payloadJson: seededPayload,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(1),
    ),
  ]);

  Future<void> expectOldKept() async {
    final row = (await dao.get('ANC'))!;
    expect(row.packVersion, 'old');
    expect(row.payloadJson, seededPayload);
  }

  test('first sync stores ANC, validated and re-serialised', () async {
    final remote = FakeGuidelinePackRemoteSource([
      download([ancWireEntry()]),
    ]);

    final result = await service(remote).refresh();

    expect(result.updated, ['ANC']);
    expect(result.failed, isEmpty);
    expect(remote.requests.single, isEmpty);
    final row = (await dao.get('ANC'))!;
    expect(row.schemaVersion, 1);
    expect(row.pointerCount, 66);
    expect(row.fetchedAt, clock);
    final stored = jsonDecode(row.payloadJson) as Map<String, dynamic>;
    expect(stored.keys.toSet(), {
      'programme',
      'packVersion',
      'packHash',
      'source',
      'pointerCount',
      'scopes',
      'pointers',
    });
    expect(GuidelinePack.fromJson(stored).pointers, hasLength(66));
  });

  test('stored payload holds only the validated fields', () async {
    final entry = ancWireEntry()..['injected'] = '<script>';
    (entry['pointers'] as List).cast<Map<String, dynamic>>().first['extra'] =
        'x';

    await service(
      FakeGuidelinePackRemoteSource([
        download([entry]),
      ]),
    ).refresh();

    final raw = (await dao.get('ANC'))!.payloadJson;
    expect(raw, isNot(contains('injected')));
    expect(raw, isNot(contains('"extra"')));
    expect(raw, isNot(contains('changed')));
  });

  test('sends stored hashes; an unchanged pack causes no write', () async {
    await seed(hash: 'd' * 64);
    final remote = FakeGuidelinePackRemoteSource([
      download([ancWireEntry(changed: false, hash: 'd' * 64)]),
    ]);

    final result = await service(remote).refresh();

    expect(remote.requests.single, {'d' * 64});
    expect(result.unchanged, ['ANC']);
    expect(result.updated, isEmpty);
    await expectOldKept();
  });

  test('a changed:false entry is never parsed into a pack', () async {
    await seed(hash: 'd' * 64);
    final entry = ancWireEntry(changed: false, hash: 'd' * 64)
      ..['pointers'] = 'not even a list';

    final result = await service(
      FakeGuidelinePackRemoteSource([
        download([entry]),
      ]),
    ).refresh();

    expect(result.unchanged, ['ANC']);
    expect(result.failed, isEmpty);
    await expectOldKept();
  });

  test('response schemaVersion 2 keeps the old pack', () async {
    await seed();
    final result = await service(
      FakeGuidelinePackRemoteSource([
        download([ancWireEntry()], schemaVersion: 2),
      ]),
    ).refresh();

    expect(result.requestError, GuidelinePackSyncError.schemaTooNew);
    expect(result.updated, isEmpty);
    await expectOldKept();
  });

  for (final kind in [
    FrappeErrorKind.unauthorized,
    FrappeErrorKind.rateLimited,
    FrappeErrorKind.network,
  ]) {
    test('${kind.name} keeps the old pack and does not throw', () async {
      await seed();
      final result = await service(
        FakeGuidelinePackRemoteSource([frappeError(kind)]),
      ).refresh();

      expect(result.requestError, isNotNull);
      expect(result.hasFailures, isTrue);
      await expectOldKept();
    });
  }

  test('a malformed pack response keeps the old pack', () async {
    await seed();
    final result = await service(
      FakeGuidelinePackRemoteSource([const FormatException('bad shape')]),
    ).refresh();

    expect(result.requestError, GuidelinePackSyncError.badResponse);
    await expectOldKept();
  });

  test('a pack in unavailable keeps the stored copy', () async {
    await seed();
    final result = await service(
      FakeGuidelinePackRemoteSource([
        download([], unavailable: ['ANC']),
      ]),
    ).refresh();

    expect(result.failed, ['ANC']);
    await expectOldKept();
  });

  test('a malformed pack entry keeps the old pack', () async {
    await seed();
    final entry = ancWireEntry()..['pointers'] = 'nope';

    final result = await service(
      FakeGuidelinePackRemoteSource([
        download([entry]),
      ]),
    ).refresh();

    expect(result.failed, ['ANC']);
    await expectOldKept();
  });

  test(
    'a pack whose pointerCount disagrees with its pointers is rejected',
    () async {
      await seed();
      final entry = ancWireEntry()..['pointerCount'] = 67;

      final result = await service(
        FakeGuidelinePackRemoteSource([
          download([entry]),
        ]),
      ).refresh();

      expect(result.failed, ['ANC']);
      await expectOldKept();
    },
  );

  test('a bad pack does not block a good one in the same response', () async {
    final good = ancWireEntry();
    final bad = {...ancWireEntry(), 'programme': 'NCD', 'pointers': 'nope'};

    final result = await service(
      FakeGuidelinePackRemoteSource([
        download([bad, good]),
      ]),
    ).refresh();

    expect(result.updated, ['ANC']);
    expect(result.failed, ['NCD']);
    expect(await dao.get('ANC'), isNotNull);
    expect(await dao.get('NCD'), isNull);
  });

  test('single-flight: two concurrent calls make one request', () async {
    final gate = Completer<void>();
    final remote = FakeGuidelinePackRemoteSource([
      download([ancWireEntry()]),
    ])..gate = gate.future;
    final svc = service(remote);

    final a = svc.refresh();
    final b = svc.refresh();
    gate.complete();
    final results = await Future.wait([a, b]);

    expect(remote.callCount, 1);
    expect(results.first.updated, ['ANC']);
    expect(results.last.updated, ['ANC']);
  });

  test(
    'throttle skips within 6 hours; force bypasses; expiry refreshes',
    () async {
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ]);
      final svc = service(remote);

      await svc.refresh();
      clock = clock.add(const Duration(hours: 5, minutes: 59));
      final skipped = await svc.refresh();
      expect(skipped.skipped, isTrue);
      expect(remote.callCount, 1);

      await svc.refresh(force: true);
      expect(remote.callCount, 2);

      clock = clock.add(const Duration(hours: 6, minutes: 1));
      await svc.refresh();
      expect(remote.callCount, 3);
    },
  );

  test('the throttle survives a restart (state is persisted)', () async {
    final remote = FakeGuidelinePackRemoteSource([
      download([ancWireEntry()]),
    ]);
    await service(remote).refresh();

    final restarted = await service(remote).refresh();

    expect(restarted.skipped, isTrue);
    expect(remote.callCount, 1);
  });

  test(
    'a valid response stamps the throttle even with a failed pack',
    () async {
      await seed();
      final remote = FakeGuidelinePackRemoteSource([
        download([], unavailable: ['ANC']),
      ]);
      final svc = service(remote);

      final first = await svc.refresh();
      final second = await svc.refresh();

      expect(first.failed, ['ANC']);
      expect(second.skipped, isTrue);
      expect(remote.callCount, 1);
    },
  );

  test(
    'an empty table after a valid-but-empty response backs off, not free',
    () async {
      final remote = FakeGuidelinePackRemoteSource([
        download([], unavailable: ['ANC']),
        download([ancWireEntry()]),
      ]);
      final svc = service(remote);

      final first = await svc.refresh(); // first ever: not throttled
      expect(first.failed, ['ANC']);

      expect((await svc.refresh()).skipped, isTrue);
      expect(remote.callCount, 1);

      clock = clock.add(const Duration(minutes: 5, seconds: 1));
      final second = await svc.refresh();
      expect(second.updated, ['ANC']);
      expect(remote.callCount, 2);
    },
  );

  test('forced login still fetches while the empty table backs off', () async {
    final remote = FakeGuidelinePackRemoteSource([
      download([], unavailable: ['ANC']),
      download([ancWireEntry()]),
    ]);
    final svc = service(remote);
    await svc.refresh();

    expect((await svc.refresh(force: true)).updated, ['ANC']);
  });

  test('a stored pack is stamped after the packs are written', () async {
    final svc = service(
      FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ]),
    );
    await svc.refresh();
    final snap = await GuidelinePackSyncState(SyncMetaDao(db)).load(clock);
    expect(snap.lastValidAt, clock);
    expect(snap.backoffUntil, isNull);
    expect(snap.attemptStartedAt, isNull);
  });

  group('a wrong device clock cannot lock refresh out', () {
    test('a stamp from the future is expired', () async {
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ]);
      final svc = service(remote);
      await svc.refresh();

      clock = clock.subtract(const Duration(days: 1));

      expect((await svc.refresh()).skipped, isFalse);
      expect(remote.callCount, 2);
    });

    test('a backoff end beyond the cap is expired', () async {
      await seed();
      final remote = FakeGuidelinePackRemoteSource([
        frappeError(FrappeErrorKind.network),
        download([ancWireEntry()]),
      ]);
      final svc = service(remote);
      await svc.refresh();

      clock = clock.subtract(const Duration(days: 1));

      expect((await svc.refresh()).updated, ['ANC']);
    });

    test(
      'a Retry-After end beyond the cap is expired, even for force',
      () async {
        await seed();
        final remote = FakeGuidelinePackRemoteSource([
          frappeError(
            FrappeErrorKind.rateLimited,
            retryAfter: const Duration(minutes: 30),
          ),
          download([ancWireEntry()]),
        ]);
        final svc = service(remote);
        await svc.refresh();

        clock = clock.subtract(const Duration(days: 1));

        expect((await svc.refresh(force: true)).updated, ['ANC']);
      },
    );

    test('a stamp inside its horizon still applies', () async {
      await seed();
      final remote = FakeGuidelinePackRemoteSource([
        frappeError(FrappeErrorKind.network),
      ]);
      final svc = service(remote);
      await svc.refresh();

      clock = clock.subtract(const Duration(hours: 1));

      expect((await svc.refresh()).skipped, isTrue);
    });
  });

  test('Retry-After is capped at 6 h', () async {
    await seed();
    final remote = FakeGuidelinePackRemoteSource([
      frappeError(
        FrappeErrorKind.rateLimited,
        retryAfter: const Duration(days: 3),
      ),
      download([ancWireEntry()]),
    ]);
    final svc = service(remote);
    await svc.refresh();

    clock = clock.add(
      GuidelinePackLimits.retryAfterMax - const Duration(seconds: 1),
    );
    expect((await svc.refresh(force: true)).skipped, isTrue);
    clock = clock.add(const Duration(seconds: 2));
    expect((await svc.refresh(force: true)).updated, ['ANC']);
  });

  test(
    'an attempt that never completed counts as a failure next time',
    () async {
      await seed();
      final state = GuidelinePackSyncState(SyncMetaDao(db));
      await state.markAttempt(clock); // simulates a crash mid-response
      clock = clock.add(const Duration(minutes: 1));
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ]);

      final result = await service(remote).refresh();

      expect(result.skipped, isTrue, reason: 'the crash started a backoff');
      expect(remote.callCount, 0);
      final snap = await state.load(clock);
      expect(snap.attemptStartedAt, isNull);
      expect(snap.failures, 1);
    },
  );

  test(
    'the attempt marker is cleared after success and after failure',
    () async {
      await seed();
      final state = GuidelinePackSyncState(SyncMetaDao(db));
      final remote = FakeGuidelinePackRemoteSource([
        frappeError(FrappeErrorKind.network),
        download([ancWireEntry()]),
      ]);
      final svc = service(remote);

      await svc.refresh();
      expect((await state.load(clock)).attemptStartedAt, isNull);
      await svc.refresh(force: true);
      expect((await state.load(clock)).attemptStartedAt, isNull);
    },
  );

  test(
    'only an unparsable row: throttled plain, forced fetches without its hash',
    () async {
      await dao.upsertAll([
        GuidelinePackRow(
          programme: 'ANC',
          packVersion: 'v',
          packHash: 'e' * 64,
          schemaVersion: 1,
          pointerCount: 1,
          payloadJson: '{broken',
          fetchedAt: DateTime.fromMillisecondsSinceEpoch(1),
        ),
      ]);
      await GuidelinePackSyncState(
        SyncMetaDao(db),
      ).recordValidResponse(clock, failuresSoFar: 0, storedNothing: false);
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ]);
      final svc = service(remote);

      expect((await svc.refresh()).skipped, isTrue);
      expect(remote.callCount, 0);

      final forced = await svc.refresh(force: true);

      expect(remote.requests.single, isEmpty);
      expect(forced.updated, ['ANC']);
      expect(
        GuidelinePack.fromJson(
          jsonDecode((await dao.get('ANC'))!.payloadJson)
              as Map<String, dynamic>,
        ).pointers,
        hasLength(66),
      );
    },
  );

  test('stored packs are parsed only when a fetch will happen', () async {
    final countingDao = _CountingDao(db);
    final remote = FakeGuidelinePackRemoteSource([
      download([ancWireEntry()]),
    ]);
    final svc = GuidelinePackSyncService(
      remote: remote,
      dao: countingDao,
      state: GuidelinePackSyncState(SyncMetaDao(db)),
      now: () => clock,
      loginRetryDelay: Duration.zero,
    );

    await svc.refresh(); // fetches
    expect(countingDao.getAllCalls, 1);

    await svc.refresh(); // throttled: no table read
    expect(countingDao.getAllCalls, 1);

    await svc.refresh(force: true); // fetches again
    expect(countingDao.getAllCalls, 2);
  });

  test('an unexpected error ends the attempt as badResponse', () async {
    await seed();
    final remote = FakeGuidelinePackRemoteSource([StateError('odd entry')]);
    final svc = service(remote);

    final r = await svc.refresh();

    expect(r.requestError, GuidelinePackSyncError.badResponse);
    final snap = await GuidelinePackSyncState(SyncMetaDao(db)).load(clock);
    expect(snap.attemptStartedAt, isNull);
    expect(snap.failures, 1);
    expect(snap.backoffUntil, clock.add(const Duration(minutes: 5)));
  });

  test(
    'in debug a programming Error is reported and still backs off',
    () async {
      await seed();
      final svc = service(
        FakeGuidelinePackRemoteSource([ArgumentError('bug')]),
      );
      final reported = <FlutterErrorDetails>[];
      final saved = FlutterError.onError;
      FlutterError.onError = reported.add;
      addTearDown(() => FlutterError.onError = saved);

      final r = await svc.refresh();

      expect(r.requestError, GuidelinePackSyncError.badResponse);
      final snap = await GuidelinePackSyncState(SyncMetaDao(db)).load(clock);
      expect(snap.failures, 1);
      expect(snap.backoffUntil, clock.add(const Duration(minutes: 5)));
      expect(reported, hasLength(1));
      expect(reported.single.exception.toString(), contains('ArgumentError'));
      expect(reported.single.exception.toString(), isNot(contains('bug')));
    },
  );

  test('a request error backs off 5 min, doubling to a 6 h cap', () async {
    await seed();
    final remote = FakeGuidelinePackRemoteSource([
      frappeError(FrappeErrorKind.network),
    ]);
    final svc = service(remote);
    var calls = 0;

    Future<void> failAndExpectWindow(Duration window) async {
      final r = await svc.refresh();
      calls++;
      expect(r.requestError, isNotNull);
      expect(remote.callCount, calls);
      clock = clock.add(window - const Duration(seconds: 1));
      expect((await svc.refresh()).skipped, isTrue, reason: '$window');
      expect(remote.callCount, calls);
      clock = clock.add(const Duration(seconds: 2));
    }

    await failAndExpectWindow(const Duration(minutes: 5));
    await failAndExpectWindow(const Duration(minutes: 10));
    await failAndExpectWindow(const Duration(minutes: 20));
    for (var i = 0; i < 6; i++) {
      await svc.refresh();
      calls++;
      clock = clock.add(const Duration(hours: 6, minutes: 1));
    }
    await failAndExpectWindow(GuidelinePackLimits.backoffMax);
  });

  test('a valid response resets the backoff', () async {
    await seed();
    final remote = FakeGuidelinePackRemoteSource([
      frappeError(FrappeErrorKind.network),
      download([ancWireEntry()]),
      frappeError(FrappeErrorKind.network),
    ]);
    final svc = service(remote);

    await svc.refresh();
    clock = clock.add(const Duration(minutes: 5, seconds: 1));
    await svc.refresh(); // valid
    clock = clock.add(const Duration(hours: 6, minutes: 1));
    await svc.refresh(); // fails again: window is 5 min, not 10
    clock = clock.add(const Duration(minutes: 5, seconds: 1));

    expect((await svc.refresh()).skipped, isFalse);
    expect(remote.callCount, 4);
  });

  test('force bypasses the 6 h throttle and the backoff', () async {
    await seed();
    final remote = FakeGuidelinePackRemoteSource([
      frappeError(FrappeErrorKind.network),
      download([ancWireEntry()]),
    ]);
    final svc = service(remote);
    await svc.refresh();

    final forced = await svc.refresh(force: true);

    expect(remote.callCount, 2);
    expect(forced.updated, ['ANC']);
  });

  test('429 with Retry-After is honoured, even by force', () async {
    await seed();
    final remote = FakeGuidelinePackRemoteSource([
      frappeError(
        FrappeErrorKind.rateLimited,
        retryAfter: const Duration(minutes: 30),
      ),
      download([ancWireEntry()]),
    ]);
    final svc = service(remote);
    await svc.refresh();

    expect((await svc.refresh(force: true)).skipped, isTrue);
    expect(remote.callCount, 1);

    clock = clock.add(const Duration(minutes: 30, seconds: 1));
    expect((await svc.refresh(force: true)).updated, ['ANC']);
  });

  test('429 without Retry-After uses the backoff', () async {
    await seed();
    final remote = FakeGuidelinePackRemoteSource([
      frappeError(FrappeErrorKind.rateLimited),
    ]);
    final svc = service(remote);
    await svc.refresh();

    expect((await svc.refresh()).skipped, isTrue);
    expect((await svc.refresh(force: true)).skipped, isFalse);
  });

  test(
    'a forced call joining a skipped plain call runs its own pass',
    () async {
      final gate = Completer<void>();
      await seed();
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ])..gate = gate.future;
      final svc = service(remote);
      // Throttle the plain call: first a completed refresh.
      gate.complete();
      await svc.refresh();
      final gate2 = Completer<void>();
      remote.gate = gate2.future;

      final plain = svc.refresh(); // skipped by the throttle
      final forced = svc.refresh(force: true);
      gate2.complete();
      final results = await Future.wait([plain, forced]);

      expect(results.first.skipped, isTrue);
      expect(remote.callCount, 2);
      expect(results.last.skipped, isFalse);
    },
  );

  test('a forced call joining a failed plain call retries once', () async {
    final gate = Completer<void>();
    final remote = FakeGuidelinePackRemoteSource([
      frappeError(FrappeErrorKind.network),
      download([ancWireEntry()]),
    ])..gate = gate.future;
    final svc = service(remote);

    final plain = svc.refresh();
    final forced = svc.refresh(force: true);
    gate.complete();
    final results = await Future.wait([plain, forced]);

    expect(results.first.requestError, isNotNull);
    expect(results.last.updated, ['ANC']);
    expect(remote.callCount, 2);
  });

  group('bounds', () {
    Future<GuidelinePackSyncResult> sync(Map<String, dynamic> entry) => service(
      FakeGuidelinePackRemoteSource([
        download([entry]),
      ]),
    ).refresh();

    Map<String, dynamic> mutate(void Function(Map<String, dynamic>) f) {
      final entry = ancWireEntry();
      f(entry);
      return entry;
    }

    for (final programme in ['anc', '1ANC', 'A' * 33, 'ANC-X', '']) {
      test('rejects programme "$programme"', () async {
        await seed();
        final r = await sync(mutate((e) => e['programme'] = programme));
        expect(r.updated, isEmpty);
        expect(r.failed, hasLength(1));
        await expectOldKept();
      });
    }

    for (final hash in ['short', 'G' * 64, 'A' * 64, 'a' * 65]) {
      test('rejects packHash "$hash"', () async {
        await seed();
        final r = await sync(mutate((e) => e['packHash'] = hash));
        expect(r.failed, ['ANC']);
        await expectOldKept();
      });
    }

    test('rejects more than the pointer cap', () async {
      await seed();
      final r = await sync(
        mutate((e) {
          final first = (e['pointers'] as List).first as Map<String, dynamic>;
          final many = [
            for (var i = 0; i <= GuidelinePackLimits.maxPointers; i++)
              {...first, 'id': 'ANC-$i'},
          ];
          e['pointers'] = many;
          e['pointerCount'] = many.length;
        }),
      );
      expect(r.failed, ['ANC']);
      await expectOldKept();
    });

    for (final field in ['text', 'bn']) {
      test('rejects an over-long $field', () async {
        await seed();
        final r = await sync(
          mutate((e) {
            ((e['pointers'] as List).first as Map<String, dynamic>)[field] =
                'x' * (GuidelinePackLimits.maxTextLength + 1);
          }),
        );
        expect(r.failed, ['ANC']);
        await expectOldKept();
      });
    }

    test('accepts text exactly at the cap', () async {
      final r = await sync(
        mutate((e) {
          ((e['pointers'] as List).first as Map<String, dynamic>)['text'] =
              'x' * GuidelinePackLimits.maxTextLength;
        }),
      );
      expect(r.updated, ['ANC']);
    });

    test(
      'rejects a pack whose re-serialised form is over the size cap',
      () async {
        await seed();
        final r = await sync(
          mutate((e) {
            final first = (e['pointers'] as List).first as Map<String, dynamic>;
            final big = [
              for (var i = 0; i < 100; i++)
                {
                  ...first,
                  'id': 'ANC-$i',
                  'text': 'x' * GuidelinePackLimits.maxTextLength,
                  'bn': 'y' * GuidelinePackLimits.maxTextLength,
                },
            ];
            e['pointers'] = big;
            e['pointerCount'] = big.length;
          }),
        );
        expect(r.failed, ['ANC']);
        await expectOldKept();
      },
    );

    test('stores at most the programme cap', () async {
      final entries = [
        for (var i = 0; i < GuidelinePackLimits.maxProgrammes + 2; i++)
          {...ancWireEntry(), 'programme': 'P${String.fromCharCode(65 + i)}'},
      ];
      final r = await service(
        FakeGuidelinePackRemoteSource([download(entries)]),
      ).refresh();
      expect(r.updated, hasLength(GuidelinePackLimits.maxProgrammes));
      expect(r.failed, hasLength(2));
      expect(await dao.getAll(), hasLength(GuidelinePackLimits.maxProgrammes));
    });

    test('sends at most the hash cap and skips unparsable rows', () async {
      Future<void> put(String programme, String hash, String payload) =>
          dao.upsertAll([
            GuidelinePackRow(
              programme: programme,
              packVersion: 'v',
              packHash: hash,
              schemaVersion: 1,
              pointerCount: 1,
              payloadJson: payload,
              fetchedAt: DateTime.fromMillisecondsSinceEpoch(1),
            ),
          ]);
      await put('BAD', 'bad-hash', '{broken');
      final good = ancWireEntry(hash: 'a' * 64);
      await service(
        FakeGuidelinePackRemoteSource([
          download([good]),
        ]),
      ).refresh();
      final remote = FakeGuidelinePackRemoteSource([download([])]);

      await service(remote).refresh(force: true);

      expect(
        remote.requests.single,
        {'a' * 64},
        reason: 'the unparsable row is left out so it is re-fetched',
      );
    });
  });

  test('server-supplied names are truncated in results', () async {
    final long = 'N' * 100;
    final r = await service(
      FakeGuidelinePackRemoteSource([
        download([], unavailable: [long]),
      ]),
    ).refresh();
    expect(r.failed.single.length, GuidelinePackLimits.maxLogLength);
  });

  test('sync state is cleared by a different-SK wipe', () async {
    final svc = service(
      FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ]),
    );
    await svc.refresh();
    await db.wipeAllData();

    final snapshot = await GuidelinePackSyncState(SyncMetaDao(db)).load(clock);

    expect(snapshot.lastValidAt, isNull);
    expect(snapshot.backoffUntil, isNull);
  });

  group('server-controlled refresh interval', () {
    GuidelinePackSyncState freshState() =>
        GuidelinePackSyncState(SyncMetaDao(db));

    Future<int> callsAfter(Duration wait, {int? seconds}) async {
      await db.wipeAllData();
      clock = DateTime(2026, 12, 1, 8);
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()], refreshAfterSeconds: seconds),
      ]);
      final svc = service(remote);
      await svc.refresh();
      clock = clock.add(wait);
      await svc.refresh();
      return remote.callCount;
    }

    test('nothing stored: no interval', () async {
      expect(await freshState().refreshAfterSeconds(), isNull);
    });

    test('a valid response persists it', () async {
      await service(
        FakeGuidelinePackRemoteSource([
          download([ancWireEntry()], refreshAfterSeconds: 7200),
        ]),
      ).refresh();
      expect(await freshState().refreshAfterSeconds(), 7200);
    });

    test('a different-SK wipe clears it', () async {
      await service(
        FakeGuidelinePackRemoteSource([
          download([ancWireEntry()], refreshAfterSeconds: 7200),
        ]),
      ).refresh();
      await db.wipeAllData();
      expect(await freshState().refreshAfterSeconds(), isNull);
    });

    test('a stored 2 h skips at 1h59m and runs at 2h', () async {
      expect(
        await callsAfter(const Duration(hours: 1, minutes: 59), seconds: 7200),
        1,
      );
      expect(await callsAfter(const Duration(hours: 2), seconds: 7200), 2);
    });

    test('0 and 30 s clamp up to 1 h', () async {
      for (final s in [0, 30]) {
        expect(
          await callsAfter(const Duration(minutes: 59), seconds: s),
          1,
          reason: '$s',
        );
        expect(await callsAfter(const Duration(hours: 1), seconds: s), 2);
      }
    });

    test('100 h clamps down to 24 h', () async {
      expect(
        await callsAfter(
          const Duration(hours: 23, minutes: 59),
          seconds: 360000,
        ),
        1,
      );
      expect(await callsAfter(const Duration(hours: 24), seconds: 360000), 2);
    });

    test('absent falls back to the 6 h default', () async {
      expect(await callsAfter(const Duration(hours: 5, minutes: 59)), 1);
      expect(await callsAfter(const Duration(hours: 6)), 2);
    });

    test('a valid response omitting it clears the stored value', () async {
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()], refreshAfterSeconds: 7200),
        download([]),
        download([]),
      ]);
      final svc = service(remote);
      await svc.refresh();
      clock = clock.add(const Duration(hours: 2));
      await svc.refresh();
      expect(await freshState().refreshAfterSeconds(), isNull);

      clock = clock.add(const Duration(hours: 5, minutes: 59));
      await svc.refresh();
      expect(remote.callCount, 2, reason: 'back on the 6 h default');
      clock = clock.add(const Duration(minutes: 1));
      await svc.refresh();
      expect(remote.callCount, 3);
    });

    test('huge values clamp to 24 h without overflowing', () async {
      for (final s in [10000000000000, 9223372036854775807]) {
        expect(
          await callsAfter(const Duration(hours: 23, minutes: 59), seconds: s),
          1,
          reason: '$s',
        );
        expect(
          await callsAfter(const Duration(hours: 24), seconds: s),
          2,
          reason: '$s',
        );
      }
    });

    test('a malformed envelope carrying it persists it', () async {
      await service(
        FakeGuidelinePackRemoteSource([
          GuidelinePackEnvelopeException(
            'malformed',
            refreshAfterSeconds: 7200,
          ),
        ]),
      ).refresh();
      expect(await freshState().refreshAfterSeconds(), 7200);
    });

    test('a too-new schema response still persists it', () async {
      final r = await service(
        FakeGuidelinePackRemoteSource([
          download(
            [ancWireEntry()],
            schemaVersion: 2,
            refreshAfterSeconds: 7200,
          ),
        ]),
      ).refresh();
      expect(r.requestError, GuidelinePackSyncError.schemaTooNew);
      expect(await freshState().refreshAfterSeconds(), 7200);
    });

    test('a failed interval save leaves the stored switch intact', () async {
      await GuidelinePackSyncState(SyncMetaDao(db)).saveOfflineEnabled(false);
      final svc = GuidelinePackSyncService(
        remote: FakeGuidelinePackRemoteSource([
          GuidelinePackEnvelopeException(
            'malformed',
            refreshAfterSeconds: 7200,
          ),
        ]),
        dao: dao,
        state: _FailingIntervalState(SyncMetaDao(db)),
        now: () => clock,
        loginRetryDelay: Duration.zero,
      );
      final r = await svc.refresh();
      expect(r.requestError, GuidelinePackSyncError.badResponse);
      expect(await freshState().offlineEnabled(), isFalse);
    });

    test('a failed switch save still persists the interval', () async {
      final svc = GuidelinePackSyncService(
        remote: FakeGuidelinePackRemoteSource([
          GuidelinePackEnvelopeException(
            'malformed',
            offlineEnabled: false,
            refreshAfterSeconds: 7200,
          ),
        ]),
        dao: dao,
        state: _FailingSwitchState(SyncMetaDao(db)),
        now: () => clock,
        loginRetryDelay: Duration.zero,
      );
      final r = await svc.refresh();
      expect(r.requestError, GuidelinePackSyncError.badResponse);
      expect(await freshState().refreshAfterSeconds(), 7200);
    });

    test('a malformed envelope without it keeps the stored value', () async {
      await freshState().saveRefreshAfterSeconds(7200);
      final r = await service(
        FakeGuidelinePackRemoteSource([
          GuidelinePackEnvelopeException('malformed'),
        ]),
      ).refresh();
      expect(r.requestError, GuidelinePackSyncError.badResponse);
      expect(await freshState().refreshAfterSeconds(), 7200);
    });
  });

  group('server offline switch', () {
    GuidelinePackSyncState freshState() =>
        GuidelinePackSyncState(SyncMetaDao(db));

    test('never synced: off (fails closed)', () async {
      expect(await freshState().offlineEnabled(), isFalse);
    });

    test('a valid response persists the value', () async {
      await service(
        FakeGuidelinePackRemoteSource([
          download([ancWireEntry()], offlineEnabled: false),
        ]),
      ).refresh();
      expect(await freshState().offlineEnabled(), isFalse);
    });

    test('it follows the latest valid response', () async {
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()], offlineEnabled: false),
        download([], offlineEnabled: true),
      ]);
      final svc = service(remote);
      await svc.refresh();
      await svc.refresh(force: true);
      expect(await freshState().offlineEnabled(), isTrue);
    });

    test('a failed request leaves the stored value alone', () async {
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()], offlineEnabled: false),
        frappeError(FrappeErrorKind.network),
      ]);
      final svc = service(remote);
      await svc.refresh();
      await svc.refresh(force: true);
      expect(await freshState().offlineEnabled(), isFalse);
    });

    test('absent after an explicit off stays off', () async {
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()], offlineEnabled: false),
        download([]),
      ]);
      final svc = service(remote);
      await svc.refresh();
      await svc.refresh(force: true);
      expect(await freshState().offlineEnabled(), isFalse);
    });

    test('absent when never stored is off', () async {
      await service(
        FakeGuidelinePackRemoteSource([
          download([ancWireEntry()]),
        ]),
      ).refresh();
      expect(await freshState().offlineEnabled(), isFalse);
    });

    test('a valid response without it turns a stored on off', () async {
      await freshState().saveOfflineEnabled(true);
      await service(
        FakeGuidelinePackRemoteSource([
          download([ancWireEntry()]),
        ]),
      ).refresh();
      expect(await freshState().offlineEnabled(), isFalse);
    });

    test('a malformed envelope without it keeps a stored on', () async {
      await freshState().saveOfflineEnabled(true);
      await service(
        FakeGuidelinePackRemoteSource([
          GuidelinePackEnvelopeException('malformed'),
        ]),
      ).refresh();
      expect(await freshState().offlineEnabled(), isTrue);
    });

    test('a too-new schema response still delivers the switch', () async {
      await seed();
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()], schemaVersion: 2, offlineEnabled: false),
      ]);
      final svc = service(remote);

      final result = await svc.refresh();

      expect(result.requestError, GuidelinePackSyncError.schemaTooNew);
      expect(await freshState().offlineEnabled(), isFalse);
      await expectOldKept();
      // The failure still backs off, as before.
      expect((await svc.refresh()).skipped, isTrue);
    });

    test('rejected packs still deliver the switch', () async {
      final bad = {...ancWireEntry(), 'pointers': 'nope'};
      await service(
        FakeGuidelinePackRemoteSource([
          download([bad], offlineEnabled: false),
        ]),
      ).refresh();
      expect(await freshState().offlineEnabled(), isFalse);
    });

    test('an unavailable pack still delivers the switch', () async {
      await service(
        FakeGuidelinePackRemoteSource([
          download([], unavailable: ['ANC'], offlineEnabled: false),
        ]),
      ).refresh();
      expect(await freshState().offlineEnabled(), isFalse);
    });

    test('the switch is stored before the packs are written', () async {
      final order = <String>[];
      final spy = _OrderDao(db, order);
      final svc = GuidelinePackSyncService(
        remote: FakeGuidelinePackRemoteSource([
          download([ancWireEntry()], offlineEnabled: false),
        ]),
        dao: spy,
        state: _OrderState(SyncMetaDao(db), order),
        now: () => clock,
        loginRetryDelay: Duration.zero,
      );
      await svc.refresh();
      expect(order.indexOf('switch'), isNonNegative);
      expect(order.indexOf('switch'), lessThan(order.indexOf('packs')));
    });

    test('it survives a restart', () async {
      await service(
        FakeGuidelinePackRemoteSource([
          download([ancWireEntry()], offlineEnabled: false),
        ]),
      ).refresh();
      // A brand-new state object over the same database.
      expect(
        await GuidelinePackSyncState(SyncMetaDao(db)).offlineEnabled(),
        isFalse,
      );
    });

    test('a different-SK wipe clears it back to off', () async {
      await service(
        FakeGuidelinePackRemoteSource([
          download([ancWireEntry()], offlineEnabled: true),
        ]),
      ).refresh();
      await db.wipeAllData();
      expect(await freshState().offlineEnabled(), isFalse);
    });
  });

  group('refresh summary log (for the device test script)', () {
    Future<List<String>> logsOf(Future<void> Function() body) async {
      final lines = <String>[];
      final saved = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => lines.add(m ?? '');
      try {
        await body();
      } finally {
        debugPrint = saved;
      }
      return lines;
    }

    test('a valid refresh logs counts only, no pack content', () async {
      final lines = await logsOf(
        () => service(
          FakeGuidelinePackRemoteSource([
            download([ancWireEntry()]),
          ]),
        ).refresh(),
      );
      final summary = lines.singleWhere((l) => l.contains('refresh: updated='));
      expect(summary, contains('updated=1'));
      expect(summary, contains('unchanged=0'));
      expect(summary, contains('failed=0'));
      expect(summary, isNot(contains('ANC')));
    });

    test('a throttled call logs nothing', () async {
      final svc = service(
        FakeGuidelinePackRemoteSource([
          download([ancWireEntry()]),
        ]),
      );
      await svc.refresh();
      final lines = await logsOf(() => svc.refresh());
      expect(lines.where((l) => l.contains('refresh: updated=')), isEmpty);
    });
  });

  test('login refresh forces and retries once after a failure', () async {
    final remote = FakeGuidelinePackRemoteSource([
      frappeError(FrappeErrorKind.network),
      download([ancWireEntry()]),
    ]);

    final result = await service(remote).refreshForLogin();

    expect(remote.callCount, 2);
    expect(result.updated, ['ANC']);
  });

  test('login refresh retries only once', () async {
    final remote = FakeGuidelinePackRemoteSource([
      frappeError(FrappeErrorKind.network),
    ]);

    final result = await service(remote).refreshForLogin();

    expect(remote.callCount, 2);
    expect(result.hasFailures, isTrue);
  });

  test(
    'login refresh does not retry for a server-listed unavailable pack',
    () async {
      final remote = FakeGuidelinePackRemoteSource([
        download([], unavailable: ['ANC']),
      ]);

      final result = await service(remote).refreshForLogin();

      expect(result.failed, ['ANC']);
      expect(result.requestError, isNull);
      expect(remote.callCount, 1);
    },
  );

  test('login refresh does not retry for a rejected pack', () async {
    final bad = {...ancWireEntry(), 'pointers': 'nope'};
    final remote = FakeGuidelinePackRemoteSource([
      download([bad]),
    ]);

    await service(remote).refreshForLogin();

    expect(remote.callCount, 1);
  });

  test('a malformed envelope still stores the switch it carried', () async {
    await seed();
    final remote = FakeGuidelinePackRemoteSource([
      GuidelinePackEnvelopeException(
        'guideline packs: malformed response',
        offlineEnabled: false,
      ),
    ]);

    final result = await service(remote).refresh();

    expect(result.requestError, GuidelinePackSyncError.badResponse);
    expect(
      await GuidelinePackSyncState(SyncMetaDao(db)).offlineEnabled(),
      isFalse,
    );
    await expectOldKept();
  });

  test(
    'a malformed envelope with no switch leaves the stored one alone',
    () async {
      final remote = FakeGuidelinePackRemoteSource([
        download([ancWireEntry()], offlineEnabled: false),
        GuidelinePackEnvelopeException('malformed'),
      ]);
      final svc = service(remote);
      await svc.refresh();
      await svc.refresh(force: true);
      expect(
        await GuidelinePackSyncState(SyncMetaDao(db)).offlineEnabled(),
        isFalse,
      );
    },
  );

  test('login refresh does not retry after a clean sync', () async {
    final remote = FakeGuidelinePackRemoteSource([
      download([ancWireEntry()]),
    ]);

    await service(remote).refreshForLogin();

    expect(remote.callCount, 1);
  });

  test('schema exception is typed and carries both versions', () {
    const e = GuidelinePackSchemaException(2);
    expect(e.serverVersion, 2);
    expect(e.supportedVersion, GuidelineEngine.supportedSchemaVersion);
  });
}
