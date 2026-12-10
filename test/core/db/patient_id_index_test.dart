import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';

const _indexes = ['idx_members_patient_id', 'idx_patients_patient_id'];

Future<List<String>> _indexNames(Database db) async {
  final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'");
  return rows.map((r) => r['name'] as String).toList();
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  Future<Database> openFresh() => databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppDatabase.schemaVersion,
          onCreate: AppDatabase.createSchema,
          singleInstance: false,
        ),
      );

  test('fresh install creates the patient_id indexes', () async {
    final db = await openFresh();
    expect(await _indexNames(db), containsAll(_indexes));
    await db.close();
  });

  test('v61 upgrade adds the patient_id indexes to an existing database',
      () async {
    final db = await openFresh();
    for (final name in _indexes) {
      await db.execute('DROP INDEX $name');
    }
    expect(await _indexNames(db), isNot(contains(_indexes.first)));

    await AppDatabase.onUpgrade(db, 60, AppDatabase.schemaVersion);

    expect(await _indexNames(db), containsAll(_indexes));
    await db.close();
  });

  test('lookups by members.patient_id use the index', () async {
    final db = await openFresh();
    final plan = await db.rawQuery(
        'EXPLAIN QUERY PLAN SELECT * FROM ${AppDatabase.tableMembers} '
        'WHERE patient_id = ? LIMIT 1',
        ['06401932853901']);
    expect(plan.map((r) => r['detail']).join(' '),
        contains('idx_members_patient_id'));
    await db.close();
  });
}
