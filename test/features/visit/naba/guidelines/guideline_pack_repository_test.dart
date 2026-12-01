import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/guideline_pack_dao.dart';
import 'package:uhis_next/core/db/sync_meta_dao.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_exceptions.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_sync_state.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_repository.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_sync_service.dart';

import 'guideline_pack_fixtures.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase db;
  late GuidelinePackDao dao;
  late LocalGuidelinePackRepository repo;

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
    repo = LocalGuidelinePackRepository(dao);
  });

  tearDown(() => db.close());

  Future<void> storeRaw(
    String payload, {
    String hash = 'h1',
    int schemaVersion = 1,
  }) => dao.upsertAll([
    GuidelinePackRow(
      programme: 'ANC',
      packVersion: 'v',
      packHash: hash,
      schemaVersion: schemaVersion,
      pointerCount: 1,
      payloadJson: payload,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(1),
    ),
  ]);

  test('a storage failure is a typed exception, not a sqflite one', () async {
    await db.close();
    await expectLater(
      repo.packFor('ANC'),
      throwsA(isA<GuidelinePackStorageException>()),
    );
    await expectLater(
      GuidelinePackSyncState(SyncMetaDao(db)).offlineEnabled(),
      throwsA(isA<GuidelinePackStorageException>()),
    );
  });

  test('null when no pack is stored', () async {
    expect(await repo.packFor('ANC'), isNull);
  });

  test('returns the pack a sync stored', () async {
    final sync = GuidelinePackSyncService(
      remote: FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ]),
      dao: dao,
      state: GuidelinePackSyncState(SyncMetaDao(db)),
    );
    await sync.refresh();

    final pack = (await repo.packFor('ANC'))!;
    expect(pack.programme, 'ANC');
    expect(pack.pointers, hasLength(66));
    expect(pack.scopes['PWPROFILE'], isNotEmpty);
  });

  test('the stored download time travels with the pack', () async {
    final sync = GuidelinePackSyncService(
      remote: FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ]),
      dao: dao,
      state: GuidelinePackSyncState(SyncMetaDao(db)),
      now: () => DateTime.utc(2026, 12, 1, 8),
    );
    await sync.refresh();

    final pack = (await repo.packFor('ANC'))!;
    expect(pack.fetchedAt, (await dao.get('ANC'))!.fetchedAt);
    expect(pack.forGestation(20).fetchedAt, pack.fetchedAt);
    expect(pack.toJson().containsKey('fetchedAt'), isFalse);
  });

  test('null, not a throw, for a corrupt stored row', () async {
    await storeRaw('{not json');
    expect(await repo.packFor('ANC'), isNull);

    await storeRaw('{"programme":"ANC"}');
    expect(await repo.packFor('ANC'), isNull);

    await storeRaw('[1,2]');
    expect(await repo.packFor('ANC'), isNull, reason: 'JSON but not an object');
  });

  test('null for a pack written by a newer schema', () async {
    final sync = GuidelinePackSyncService(
      remote: FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
      ]),
      dao: dao,
      state: GuidelinePackSyncState(SyncMetaDao(db)),
    );
    await sync.refresh();
    final row = (await dao.get('ANC'))!;
    await dao.upsertAll([
      GuidelinePackRow(
        programme: 'ANC',
        packVersion: row.packVersion,
        packHash: row.packHash,
        schemaVersion: 2,
        pointerCount: row.pointerCount,
        payloadJson: row.payloadJson,
        fetchedAt: row.fetchedAt,
      ),
    ]);

    expect(await repo.packFor('ANC'), isNull);
  });

  test('parse is cached by hash and refreshed when the hash changes', () async {
    final sync = GuidelinePackSyncService(
      remote: FakeGuidelinePackRemoteSource([
        download([ancWireEntry()]),
        download([ancWireEntry(hash: 'b' * 64, version: 'next')]),
      ]),
      dao: dao,
      state: GuidelinePackSyncState(SyncMetaDao(db)),
    );
    await sync.refresh();
    final first = await repo.packFor('ANC');
    expect(identical(await repo.packFor('ANC'), first), isTrue);

    await sync.refresh(force: true);
    final second = (await repo.packFor('ANC'))!;
    expect(second.packHash, 'b' * 64);
    expect(second.packVersion, 'next');
  });
}
