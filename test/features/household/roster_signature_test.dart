import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/features/household/roster_signature.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database db;

  setUp(() async {
    db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
        singleInstance: false,
      ),
    );
    await db.insert(AppDatabase.tableMembers,
        {'name': 'Karima Akter', 'updated_at': 1000});
  });

  tearDown(() => db.close());

  test('is stable when nothing changed', () async {
    expect(await rosterSignature(db), await rosterSignature(db));
  });

  test('changes when a member is added', () async {
    final before = await rosterSignature(db);
    await db.insert(AppDatabase.tableMembers,
        {'name': 'Habibour', 'updated_at': 1000});
    expect(await rosterSignature(db), isNot(before));
  });

  test('changes when a member is edited (updated_at stamped)', () async {
    final before = await rosterSignature(db);
    await db.update(AppDatabase.tableMembers,
        {'is_active': 0, 'updated_at': 2000});
    expect(await rosterSignature(db), isNot(before));
  });

  test('changes when a visit is saved locally', () async {
    final before = await rosterSignature(db);
    final cols = await db.rawQuery(
        'PRAGMA table_info(${AppDatabase.tableLocalAssessments})');
    final row = <String, Object?>{};
    for (final c in cols) {
      if (c['notnull'] == 1 && c['dflt_value'] == null) {
        row[c['name'] as String] =
            (c['type'] as String).toUpperCase().contains('INT') ? 1 : 'x';
      }
    }
    row['updated_at'] = 3000;
    await db.insert(AppDatabase.tableLocalAssessments, row);
    expect(await rosterSignature(db), isNot(before));
  });
}
