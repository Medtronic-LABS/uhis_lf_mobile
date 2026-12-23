import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';

/// LEAP-288 — v65 adds pregnancy_detail.pnc_visit_no (Spice
/// PregnancyDetail.pncVisitNo) to a database created before it.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  Future<Set<String>> columns(Database db) async => {
        for (final c in await db.rawQuery(
          'PRAGMA table_info(${AppDatabase.tablePregnancyDetail})',
        ))
          c['name']! as String,
      };

  test('upgrade from v64 adds pnc_visit_no', () async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);
    // pregnancy_detail as v64 had it.
    await db.execute('''
      CREATE TABLE ${AppDatabase.tablePregnancyDetail} (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        household_member_local_id INTEGER NOT NULL,
        pregnancy_episode_id TEXT NOT NULL UNIQUE,
        anc_visit_no INTEGER
      )''');
    // Every database this old has it, and v66 alters it.
    await db.execute(
      'CREATE TABLE ${AppDatabase.tableVisitContentTelemetry} '
      '(id TEXT PRIMARY KEY)',
    );

    await AppDatabase.onUpgrade(db, 64, 65);

    expect(await columns(db), contains('pnc_visit_no'));
  });

  test('a fresh database has it too', () async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
        singleInstance: false,
      ),
    );
    addTearDown(db.close);
    expect(await columns(db), contains('pnc_visit_no'));
  });
}
