import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/household_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/core/db/member_edit.dart';

/// Member edit: saving an edit, keeping it through a pull, and the household
/// head's side effects (Spice HouseholdMemberRepository.registerMember).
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

  HouseholdMemberEntity member({
    String? fhirId,
    String? householdId,
    String name = 'Rahima',
    String? phone = '01711111111',
    String? phoneCategory = 'personal',
    String? qrCode,
    bool isHead = false,
    bool isActive = true,
    String syncStatus = 'Success',
  }) =>
      HouseholdMemberEntity(
        id: '0',
        fhirId: fhirId,
        householdId: householdId,
        name: name,
        gender: 'female',
        dob: '1995-03-02',
        phone: phone,
        phoneNumberCategory: phoneCategory,
        idType: 'nid',
        nationalId: '1234567890',
        maritalStatus: 'married',
        disability: 'absent',
        qrCode: qrCode,
        villageId: '5',
        isHouseholdHead: isHead,
        isActive: isActive,
        syncStatus: syncStatus,
      );

  MemberEdit editOf(
    HouseholdMemberEntity m, {
    String? name,
    String? phone,
    String? qrCode,
    bool clearQr = false,
    String? guardianId,
    String? guardianFhirId,
  }) =>
      MemberEdit(
        name: name ?? m.name,
        phone: phone ?? m.phone,
        phoneNumberCategory: m.phoneNumberCategory,
        idType: m.idType,
        nationalId: m.nationalId,
        maritalStatus: m.maritalStatus,
        disability: m.disability,
        guardianId: guardianId ?? m.guardianId,
        guardianFhirId: guardianFhirId ?? m.guardianFhirId,
        qrCode: clearQr ? null : (qrCode ?? m.qrCode),
      );

  group('MemberEdit.changesFrom', () {
    test('the same values change nothing; blank equals null', () {
      final m = member(qrCode: null);
      final edit = MemberEdit(
        name: ' Rahima ',
        phone: m.phone,
        phoneNumberCategory: m.phoneNumberCategory,
        idType: m.idType,
        nationalId: m.nationalId,
        maritalStatus: m.maritalStatus,
        disability: m.disability,
        guardianId: '',
        guardianFhirId: null,
        qrCode: '  ',
      );
      expect(edit.changesFrom(m), isEmpty);
    });

    test('removing the QR code clears it', () {
      final m = member(qrCode: 'QR-1');
      expect(editOf(m, clearQr: true).changesFrom(m), {'qr_code': null});
    });

    test("a new guardian brings the guardian's server id", () {
      final m = member();
      expect(
        editOf(m, guardianId: '7', guardianFhirId: 'g-7').changesFrom(m),
        {'guardian_id': '7', 'guardian_fhir_id': 'g-7'},
      );
    });

    test("no location leaves an external member's saved one alone", () {
      final m = member().copyWith(
        shasthyaShebikaId: 'ss-1',
        subVillageId: 'sv-1',
      );
      expect(editOf(m).changesFrom(m), isEmpty);
    });

    test("an external member's empty location can be filled", () {
      final m = member();
      final base = editOf(m);
      final edit = MemberEdit(
        name: base.name,
        phone: base.phone,
        phoneNumberCategory: base.phoneNumberCategory,
        idType: base.idType,
        nationalId: base.nationalId,
        maritalStatus: base.maritalStatus,
        disability: base.disability,
        guardianId: base.guardianId,
        guardianFhirId: base.guardianFhirId,
        qrCode: base.qrCode,
        shasthyaShebikaId: 'ss-1',
        villageId: 'v-1',
        villageName: 'Union',
        subVillageId: 'sv-1',
        subVillageName: 'Khengti-01',
      );
      expect(edit.changesFrom(m), {
        'shasthya_shebika_id': 'ss-1',
        'village_id': 'v-1',
        'village_name': 'Union',
        'sub_village_id': 'sv-1',
        'sub_village_name': 'Khengti-01',
      });
    });
  });

  group('with the app schema', () {
    late Database raw;
    late MemberDao members;
    late HouseholdDao households;

    setUp(() async {
      raw = await openFresh();
      final db = AppDatabase.forTesting(raw);
      members = MemberDao(db);
      households = HouseholdDao(db);
    });

    tearDown(() => raw.close());

    Future<String?> txnId(String id) async => (await raw.query(
          AppDatabase.tableMembers,
          columns: ['txn_id'],
          where: 'id = ?',
          whereArgs: [int.parse(id)],
        ))
            .first['txn_id'] as String?;

    test('an edit is saved, queued, and gets a new txnId', () async {
      final id = await members.insertLocal(member(fhirId: 'm-1'));
      final before = await members.getById(id);
      final oldTxn = await txnId(id);

      final saved = await members.updateFromEdit(
        id,
        editOf(before!, name: 'Rahima Begum'),
      );

      final after = await members.getById(id);
      expect(saved, isTrue);
      expect(after!.name, 'Rahima Begum');
      expect(after.syncStatus, 'NotSynced');
      expect(after.fhirId, 'm-1');
      expect(await txnId(id), isNot(oldTxn));
    });

    test('a QR-only edit gets a new txnId (v67 trigger)', () async {
      final id = await members.insertLocal(member(fhirId: 'm-1'));
      final before = await members.getById(id);
      final oldTxn = await txnId(id);

      await members.updateFromEdit(id, editOf(before!, qrCode: 'QR-9'));

      expect((await members.getById(id))!.qrCode, 'QR-9');
      expect(await txnId(id), isNot(oldTxn));
    });

    test('no change saves nothing and keeps the status', () async {
      final id = await members.insertLocal(member(fhirId: 'm-1'));
      final before = await members.getById(id);
      final oldTxn = await txnId(id);

      final saved = await members.updateFromEdit(id, editOf(before!));

      expect(saved, isFalse);
      expect((await members.getById(id))!.syncStatus, 'Success');
      expect(await txnId(id), oldTxn);
    });

    test('a pull keeps an edit that has not been pushed', () async {
      final id = await members.insertLocal(member(fhirId: 'm-1'));
      await members.updateFromEdit(
        id,
        editOf((await members.getById(id))!, name: 'Edited'),
      );

      await members.insertOrUpdateFromBE(member(fhirId: 'm-1', name: 'Old'));

      final row = await members.getById(id);
      expect(row!.name, 'Edited');
      expect(row.syncStatus, 'NotSynced');
    });

    test('a pull still updates a synced member', () async {
      final id = await members.insertLocal(member(fhirId: 'm-1'));

      await members.insertOrUpdateFromBE(
        member(fhirId: 'm-1', name: 'From server'),
      );

      expect((await members.getById(id))!.name, 'From server');
    });

    test('an edit made while its push is in flight is pushed again',
        () async {
      final id = await members.insertLocal(member(fhirId: 'm-1'));
      final sent = await txnId(id);
      await members.updateSyncStatus([id], 'InProgress');

      // The SK fixes a typo before the push's status poll answers.
      await members.updateFromEdit(
        id,
        editOf((await members.getById(id))!, name: 'Rahima Begum'),
      );
      await members.updateFhirId(
        localId: id,
        fhirId: 'm-1',
        syncStatus: 'Success',
        sentTxnId: sent,
      );

      final row = await members.getById(id);
      expect(row!.name, 'Rahima Begum');
      expect(row.syncStatus, 'NotSynced');
      expect(row.fhirId, 'm-1');
    });

    test('an edit made while the push is being sent is not marked sent',
        () async {
      final id = await members.insertLocal(member(fhirId: 'm-1'));
      final untouched = await members.insertLocal(member(fhirId: 'm-2'));
      final sent = {id: await txnId(id), untouched: await txnId(untouched)};

      // Edited after the payload was built, before the server accepted it.
      await members.updateFromEdit(
        id,
        editOf((await members.getById(id))!, name: 'Rahima Begum'),
      );
      await members.markInProgressIfUnchanged(sent);

      expect((await members.getById(id))!.syncStatus, 'NotSynced');
      expect((await members.getById(untouched))!.syncStatus, 'InProgress');
    });

    test('a new member edited mid-send is still marked InProgress',
        () async {
      // No fhir_id yet: sending it again early would be a second create.
      final id = await members.insertLocal(member(syncStatus: 'NotSynced'));
      final sent = {id: await txnId(id)};

      await members.updateFromEdit(
        id,
        editOf((await members.getById(id))!, name: 'Rahima Begum'),
      );
      await members.markInProgressIfUnchanged(sent);
      expect((await members.getById(id))!.syncStatus, 'InProgress');

      // The create lands: the fhir_id is stamped and the edit stays queued.
      await members.updateFhirId(
        localId: id,
        fhirId: 'm-1',
        syncStatus: 'Success',
        sentTxnId: sent[id],
      );
      final row = await members.getById(id);
      expect(row!.fhirId, 'm-1');
      expect(row.syncStatus, 'NotSynced');
    });

    test("the push's result still lands when nothing changed since",
        () async {
      final id = await members.insertLocal(member(syncStatus: 'NotSynced'));
      final sent = await txnId(id);
      await members.updateSyncStatus([id], 'InProgress');

      await members.updateFhirId(
        localId: id,
        fhirId: 'm-1',
        syncStatus: 'Success',
        sentTxnId: sent,
      );

      final row = await members.getById(id);
      expect(row!.syncStatus, 'Success');
      expect(row.fhirId, 'm-1');
    });

    test('a pull brings back the server copy of a failed change', () async {
      final id = await members.insertLocal(
        member(fhirId: 'm-1', name: 'Rejected', syncStatus: 'Failed'),
      );

      await members.insertOrUpdateFromBE(
        member(fhirId: 'm-1', name: 'From server'),
      );

      expect((await members.getById(id))!.name, 'From server');
    });

    test("the head's new phone reaches members on the head's number",
        () async {
      final head = await members.insertLocal(
        member(householdId: '1', isHead: true),
      );
      final onHead = await members.insertLocal(
        member(householdId: '1', phoneCategory: 'household_head'),
      );
      final ownPhone = await members.insertLocal(member(householdId: '1'));
      final deceased = await members.insertLocal(
        member(
          householdId: '1',
          phoneCategory: 'household_head',
          isActive: false,
        ),
      );
      final otherHousehold = await members.insertLocal(
        member(householdId: '2', phoneCategory: 'household_head'),
      );

      // Patient rows share the member's local PK.
      for (final id in [onHead, ownPhone]) {
        await raw.insert(AppDatabase.tablePatients, {
          'id': id,
          'name': 'Rahima',
          'phone': '01711111111',
        });
      }

      final changed = await members.copyHeadPhoneToMembers(
        householdId: '1',
        headMemberId: head,
        phone: '01799999999',
      );

      expect(changed, 1);
      Future<String?> patientPhone(String id) async => (await raw.query(
            AppDatabase.tablePatients,
            columns: ['phone'],
            where: 'id = ?',
            whereArgs: [id],
          ))
              .first['phone'] as String?;
      expect(await patientPhone(onHead), '01799999999');
      expect(await patientPhone(ownPhone), '01711111111');
      final updated = await members.getById(onHead);
      expect(updated!.phone, '01799999999');
      expect(updated.syncStatus, 'NotSynced');
      for (final id in [head, ownPhone, deceased, otherHousehold]) {
        expect((await members.getById(id))!.phone, '01711111111');
      }
    });

    group('applyHeadEdit', () {
      Future<String> household({
        String? fhirId,
        bool registeredOnDevice = false,
      }) =>
          households.insertLocal(HouseholdEntity(
            id: '0',
            fhirId: fhirId,
            name: 'Rahima',
            headPhoneNumber: '01711111111',
            registeredOnDevice: registeredOnDevice,
            syncStatus: 'Success',
          ));

      test('renames a household registered here and queues it', () async {
        final id = await household(fhirId: 'h-1', registeredOnDevice: true);

        final changed = await households.applyHeadEdit(
          householdId: id,
          headName: 'Rahima Begum',
          headPhone: '01799999999',
        );

        final hh = await households.getById(id);
        expect(changed, isTrue);
        expect(hh!.name, 'Rahima Begum');
        expect(hh.headPhoneNumber, '01799999999');
        expect(hh.syncStatus, 'NotSynced');
      });

      test('renames a pulled household here only', () async {
        final id = await household(fhirId: 'h-1');

        await households.applyHeadEdit(
          householdId: id,
          headName: 'Rahima Begum',
          headPhone: '01711111111',
        );

        final hh = await households.getById(id);
        expect(hh!.name, 'Rahima Begum');
        expect(hh.syncStatus, 'Success');
      });

      test('a rename during its push is pushed again', () async {
        final id = await household(fhirId: 'h-1', registeredOnDevice: true);
        final sent = (await households.getById(id))!.txnId;
        await households.updateSyncStatus([id], 'InProgress');

        await households.applyHeadEdit(
          householdId: id,
          headName: 'Rahima Begum',
          headPhone: '01711111111',
        );
        expect((await households.getById(id))!.syncStatus, 'NotSynced');

        await households.updateFhirId(
          localId: id,
          fhirId: 'h-1',
          syncStatus: 'Success',
          sentTxnId: sent,
        );

        final hh = await households.getById(id);
        expect(hh!.name, 'Rahima Begum');
        expect(hh.syncStatus, 'NotSynced');
      });

      test('nothing changed → false', () async {
        final id = await household(fhirId: 'h-1', registeredOnDevice: true);

        final changed = await households.applyHeadEdit(
          householdId: id,
          headName: 'Rahima',
          headPhone: '01711111111',
        );

        expect(changed, isFalse);
        expect((await households.getById(id))!.syncStatus, 'Success');
      });
    });
  });

  test('v67 builds the txnId trigger only from columns that exist', () async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);
    // A members table without qr_code, and no households table.
    await db.execute('''
      CREATE TABLE ${AppDatabase.tableMembers} (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT,
        txn_id TEXT
      )''');

    await AppDatabase.onUpgrade(db, 66, 67);

    await db.insert(AppDatabase.tableMembers, {'name': 'a'});
    final first = (await db.query(AppDatabase.tableMembers)).first;
    await db.update(AppDatabase.tableMembers, {'name': 'b'});
    final second = (await db.query(AppDatabase.tableMembers)).first;
    expect(first['txn_id'], isNotNull);
    expect(second['txn_id'], isNot(first['txn_id']));
  });
}
