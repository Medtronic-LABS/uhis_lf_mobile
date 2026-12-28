import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/member_dao.dart';

/// LEAP-306 — optional member QR code (Spice HouseholdMemberEntity.qr_code).
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  Future<Set<String>> memberColumns(Database db) async => {
        for (final c in await db.rawQuery(
          'PRAGMA table_info(${AppDatabase.tableMembers})',
        ))
          c['name']! as String,
      };

  Future<Database> openFresh() => databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppDatabase.schemaVersion,
          onCreate: AppDatabase.createSchema,
          singleInstance: false,
        ),
      );

  HouseholdMemberEntity member({
    String? fhirId,
    String? qrCode,
    String syncStatus = 'NotSynced',
  }) =>
      HouseholdMemberEntity(
        id: '0',
        fhirId: fhirId,
        name: 'Rahima',
        gender: 'female',
        dob: '1995-03-02',
        villageId: '5',
        qrCode: qrCode,
        syncStatus: syncStatus,
      );

  test('upgrade from v65 adds qr_code', () async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);
    await db.execute('''
      CREATE TABLE ${AppDatabase.tableMembers} (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT
      )''');

    await AppDatabase.onUpgrade(db, 65, 66);

    expect(await memberColumns(db), contains('qr_code'));
  });

  test('a fresh database has qr_code', () async {
    final db = await openFresh();
    addTearDown(db.close);
    expect(await memberColumns(db), contains('qr_code'));
  });

  group('with a members table', () {
    late Database raw;
    late MemberDao dao;

    setUp(() async {
      raw = await openFresh();
      dao = MemberDao(AppDatabase.forTesting(raw));
    });

    tearDown(() => raw.close());

    test('a saved QR code reads back', () async {
      final id = await dao.insertLocal(member(qrCode: 'QR-1'));
      expect((await dao.getById(id))!.qrCode, 'QR-1');
    });

    test('isQrCodeTaken finds another member holding the code', () async {
      await dao.insertLocal(member(qrCode: 'QR-1'));
      expect(await dao.isQrCodeTaken('QR-1'), isTrue);
      expect(await dao.isQrCodeTaken(' QR-1 '), isTrue);
      expect(await dao.isQrCodeTaken('QR-2'), isFalse);
      expect(await dao.isQrCodeTaken(''), isFalse);
    });

    test("isQrCodeTaken skips the member's own row", () async {
      final id = await dao.insertLocal(member(qrCode: 'QR-1'));
      expect(await dao.isQrCodeTaken('QR-1', excludeMemberId: id), isFalse);
    });

    test('a pull without a QR keeps the one on the phone', () async {
      await dao.insertLocal(
        member(fhirId: 'F1', qrCode: 'QR-1', syncStatus: 'Success'),
      );
      final id = await dao.insertOrUpdateFromBE(member(fhirId: 'F1'));
      expect((await dao.getById(id))!.qrCode, 'QR-1');
    });

    test("a pull with a QR takes the server's value", () async {
      await dao.insertLocal(
        member(fhirId: 'F1', qrCode: 'QR-1', syncStatus: 'Success'),
      );
      final id = await dao.insertOrUpdateFromBE(
        member(fhirId: 'F1', qrCode: 'QR-9'),
      );
      expect((await dao.getById(id))!.qrCode, 'QR-9');
    });
  });
}
