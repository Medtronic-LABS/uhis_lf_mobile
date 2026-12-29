import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/features/search/scan_search.dart';

/// LEAP-300 — scan to search: QR card first, then NID, this phone only.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database raw;
  late MemberDao members;

  setUp(() async {
    raw = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
        singleInstance: false,
      ),
    );
    members = MemberDao(AppDatabase.forTesting(raw));
  });

  tearDown(() => raw.close());

  Future<String> add(
    String name, {
    String? nid,
    String? qr,
    bool isActive = true,
  }) =>
      members.insertLocal(HouseholdMemberEntity(
        id: '0',
        name: name,
        gender: 'female',
        dob: '1995-03-02',
        villageId: '5',
        nationalId: nid,
        qrCode: qr,
        isActive: isActive,
        syncStatus: 'Success',
      ));

  List<String?> names(ScanSearchOutcome o) =>
      o.members.map((m) => m.name).toList();

  test('an NID read from the card text finds its member', () async {
    await add('Rahima', nid: '1990123456789');

    final o = await searchScannedCard(
      members,
      const ScannedCard(nid: '1990123456789'),
    );

    expect(o.match, ScanMatch.nid);
    expect(o.nid, '1990123456789');
    expect(names(o), ['Rahima']);
  });

  test('an NID barcode finds the member by its NID', () async {
    await add('Rahima', nid: '1990123456789');

    final o = await searchScannedCard(
      members,
      const ScannedCard(code: 'NID: 1990123456789\nName: RAHIMA BEGUM'),
    );

    expect(o.match, ScanMatch.nid);
    expect(names(o), ['Rahima']);
  });

  test('a QR card finds the member linked to it', () async {
    await add('Karim', qr: 'QR-ABC');

    final o =
        await searchScannedCard(members, const ScannedCard(code: 'QR-ABC'));

    expect(o.match, ScanMatch.qr);
    expect(names(o), ['Karim']);
  });

  test("a QR card equal to another member's NID opens the card's owner",
      () async {
    await add('By NID', nid: '1234567890');
    await add('By QR', qr: '1234567890');

    final o = await searchScannedCard(
      members,
      const ScannedCard(code: '1234567890'),
    );

    expect(o.match, ScanMatch.qr);
    expect(names(o), ['By QR']);
  });

  test('a code linked to no QR card is tried as an NID', () async {
    await add('By NID', nid: '1234567890');

    final o = await searchScannedCard(
      members,
      const ScannedCard(code: '1234567890'),
    );

    expect(o.match, ScanMatch.nid);
    expect(names(o), ['By NID']);
  });

  test('a QR card whose value looks like an NID still finds its member',
      () async {
    await add('By QR', qr: '1234567890');

    final o = await searchScannedCard(
      members,
      const ScannedCard(code: '1234567890'),
    );

    expect(o.match, ScanMatch.qr);
    expect(names(o), ['By QR']);
  });

  test('NID matching is exact', () async {
    await add('Long NID', nid: '19901234567890123');

    final o = await searchScannedCard(
      members,
      const ScannedCard(nid: '1990123456'),
    );

    expect(o.members, isEmpty);
  });

  test('active members are listed before deceased ones', () async {
    await add('Deceased', nid: '1990123456789', isActive: false);
    await add('Active', nid: '1990123456789');

    final o = await searchScannedCard(
      members,
      const ScannedCard(nid: '1990123456789'),
    );

    expect(names(o), ['Active', 'Deceased']);
  });

  group('no member found', () {
    test('an NID from the card is shown as that NID', () async {
      final o = await searchScannedCard(
        members,
        const ScannedCard(nid: '5555555555'),
      );

      expect(o.members, isEmpty);
      expect(o.match, ScanMatch.nid);
      expect(o.nid, '5555555555');
    });

    test('an NID card barcode is shown as an NID', () async {
      final o = await searchScannedCard(
        members,
        const ScannedCard(
          code: 'NID: 5555555555\nName: RAHIMA BEGUM',
          nidBarcode: true,
        ),
      );

      expect(o.match, ScanMatch.nid);
      expect(o.nid, '5555555555');
    });

    test('a QR card holding an NID-like number is shown as a QR card',
        () async {
      final o = await searchScannedCard(
        members,
        const ScannedCard(code: 'LF-CARD 5555555555'),
      );

      expect(o.match, ScanMatch.qr);
      expect(o.nid, isNull);
    });

    test('a bare number is shown as a QR card', () async {
      final o = await searchScannedCard(
        members,
        const ScannedCard(code: '5555555555'),
      );

      expect(o.match, ScanMatch.qr);
      expect(o.nid, isNull);
    });

    test('a QR code is shown as a QR card', () async {
      final o =
          await searchScannedCard(members, const ScannedCard(code: 'QR-Z'));

      expect(o.match, ScanMatch.qr);
    });
  });

  group('search box text', () {
    test("an NID card's barcode shows its NID, not the barcode", () async {
      const card = ScannedCard(
        code: 'NID: 5555555555\nName: RAHIMA BEGUM',
        nidBarcode: true,
      );
      final o = await searchScannedCard(members, card);

      expect(scanSearchText(card, o), '5555555555');
    });

    test('a QR card shows its code', () async {
      const card = ScannedCard(code: ' QR-Z ');
      final o = await searchScannedCard(members, card);

      expect(scanSearchText(card, o), 'QR-Z');
    });
  });
}
