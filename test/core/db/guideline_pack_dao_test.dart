/// Tests for [GuidelinePackDao] and the v60 `guideline_packs` table.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/guideline_pack_dao.dart';

Future<AppDatabase> _openInMemoryDb() async {
  final rawDb = await databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: AppDatabase.schemaVersion,
      onCreate: AppDatabase.createSchema,
    ),
  );
  return AppDatabase.forTesting(rawDb);
}

GuidelinePackRow _row(
  String programme, {
  String version = '2026.2',
  String hash = 'hash-a',
  String payload = '{"pointers":[]}',
  int fetchedAtMs = 1000,
}) => GuidelinePackRow(
  programme: programme,
  packVersion: version,
  packHash: hash,
  schemaVersion: 1,
  pointerCount: 3,
  payloadJson: payload,
  fetchedAt: DateTime.fromMillisecondsSinceEpoch(fetchedAtMs),
);

/// A row whose map omits a NOT NULL column, to force a mid-batch failure.
class _BrokenRow extends GuidelinePackRow {
  _BrokenRow(String programme)
    : super(
        programme: programme,
        packVersion: 'v',
        packHash: 'h',
        schemaVersion: 1,
        pointerCount: 1,
        payloadJson: '{}',
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(1),
      );

  @override
  Map<String, Object?> toMap() => {...super.toMap(), 'payload_json': null};
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase db;
  late GuidelinePackDao dao;

  setUp(() async {
    db = await _openInMemoryDb();
    dao = GuidelinePackDao(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('schema is version 61', () {
    expect(AppDatabase.schemaVersion, 61);
  });

  test('upsert then read back every field', () async {
    await dao.upsertAll([_row('ANC')]);

    final got = (await dao.get('ANC'))!;
    expect(got.programme, 'ANC');
    expect(got.packVersion, '2026.2');
    expect(got.packHash, 'hash-a');
    expect(got.schemaVersion, 1);
    expect(got.pointerCount, 3);
    expect(got.payloadJson, '{"pointers":[]}');
    expect(got.fetchedAt.millisecondsSinceEpoch, 1000);
    expect(await dao.get('NCD'), isNull);
  });

  test('a second upsert replaces the row', () async {
    await dao.upsertAll([_row('ANC')]);
    await dao.upsertAll([_row('ANC', version: '2026.3', hash: 'hash-b')]);

    final all = await dao.getAll();
    expect(all, hasLength(1));
    expect(all.single.packVersion, '2026.3');
    expect(all.single.packHash, 'hash-b');
  });

  test('knownHashes maps programme to hash; empty when none', () async {
    expect(await dao.knownHashes(), isEmpty);
    await dao.upsertAll([_row('ANC'), _row('NCD', hash: 'hash-n')]);
    expect(await dao.knownHashes(), {'ANC': 'hash-a', 'NCD': 'hash-n'});
  });

  test('lastFetchedAt is the newest fetch; null when empty', () async {
    expect(await dao.lastFetchedAt(), isNull);
    await dao.upsertAll([
      _row('ANC', fetchedAtMs: 1000),
      _row('NCD', fetchedAtMs: 5000),
    ]);
    expect((await dao.lastFetchedAt())!.millisecondsSinceEpoch, 5000);
  });

  test(
    'upsertAll is atomic: a mid-batch failure leaves the old rows',
    () async {
      await dao.upsertAll([_row('ANC', hash: 'old')]);

      await expectLater(
        dao.upsertAll([_row('ANC', hash: 'new'), _BrokenRow('NCD')]),
        throwsA(isA<DatabaseException>()),
      );

      final all = await dao.getAll();
      expect(all, hasLength(1));
      expect(all.single.packHash, 'old');
    },
  );

  test('a pack absent from a later upsert is kept', () async {
    await dao.upsertAll([_row('ANC'), _row('NCD')]);
    await dao.upsertAll([_row('ANC', hash: 'hash-b')]);
    expect(await dao.knownHashes(), {'ANC': 'hash-b', 'NCD': 'hash-a'});
  });

  test('a different-SK wipe clears the table', () async {
    await dao.upsertAll([_row('ANC')]);
    expect(
      AppDatabase.allTablesForTesting,
      contains(AppDatabase.tableGuidelinePacks),
    );

    await db.wipeAllData();

    expect(await dao.getAll(), isEmpty);
  });

  test(
    'migration from v59 creates the table and keeps existing data',
    () async {
      await db.db.execute('DROP TABLE ${AppDatabase.tableGuidelinePacks}');
      await db.db.insert(AppDatabase.tableAiResponseCache, {
        'cache_key': 'keep',
        'kind': 'k',
        'content_hash': 'h',
        'payload': '{}',
        'created_at': 1,
        'expires_at': 2,
      });

      await AppDatabase.onUpgrade(db.db, 59, AppDatabase.schemaVersion);

      await dao.upsertAll([_row('ANC')]);
      expect(await dao.getAll(), hasLength(1));
      expect(await db.db.query(AppDatabase.tableAiResponseCache), hasLength(1));
    },
  );

  test('re-running the migration keeps existing packs', () async {
    await dao.upsertAll([_row('ANC')]);
    await AppDatabase.onUpgrade(db.db, 59, AppDatabase.schemaVersion);
    expect(await dao.getAll(), hasLength(1));
  });

  test('telemetry stays excluded from the wipe list', () {
    expect(
      AppDatabase.allTablesForTesting,
      isNot(contains(AppDatabase.tableTelemetryEvents)),
    );
  });
}
