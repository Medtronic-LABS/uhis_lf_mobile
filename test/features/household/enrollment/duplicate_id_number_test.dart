import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_controller.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_id_number.dart';
import 'package:uhis_next/features/household/enrollment/models/household_enrollment_models.dart';

/// LEAP-297 — an NID or BRN another member already holds blocks the save
/// (Spice MemberRegistrationFragment.onFormSubmit, BRN added by QA).
void main() {
  group('EnrollmentIdNumber.isTaken', () {
    test('same NID saved as nid, NID or National ID is taken', () {
      for (final saved in ['nid', 'NID', 'National ID']) {
        expect(
          EnrollmentIdNumber.isTaken('National ID', '1234567890', [saved]),
          isTrue,
          reason: saved,
        );
      }
    });

    test('a BRN is taken by a saved BRN, not by an NID', () {
      expect(EnrollmentIdNumber.isTaken('BRN', 'B-1', ['brn']), isTrue);
      expect(EnrollmentIdNumber.isTaken('BRN', 'B-1', ['NID']), isFalse);
      expect(EnrollmentIdNumber.isTaken('NID', '123', ['BRN']), isFalse);
    });

    test('a saved row with no type still counts', () {
      expect(EnrollmentIdNumber.isTaken('NID', '123', [null]), isTrue);
    });

    test('nothing saved, no number or Not Available is never taken', () {
      expect(EnrollmentIdNumber.isTaken('NID', '123', const []), isFalse);
      expect(EnrollmentIdNumber.isTaken('NID', ' ', ['NID']), isFalse);
      expect(
        EnrollmentIdNumber.isTaken('Not Available', '123', ['NID']),
        isFalse,
      );
    });

    test('firstTaken picks the clashing member for View member', () {
      final saved = [('B-1', 'BRN'), ('N-1', 'NID')];
      expect(
        EnrollmentIdNumber.firstTaken('National ID', saved, (m) => m.$2),
        ('N-1', 'NID'),
      );
      expect(
        EnrollmentIdNumber.firstTaken('NID', [('B-1', 'BRN')], (m) => m.$2),
        isNull,
      );
      expect(
        EnrollmentIdNumber.firstTaken('Not Available', saved, (m) => m.$2),
        isNull,
      );
    });

    test('the message follows the ID type', () {
      expect(
        EnrollmentIdNumber.duplicateError('NID'),
        contains('National ID'),
      );
      expect(EnrollmentIdNumber.duplicateError('BRN'), contains('BRN'));
    });
  });

  group('MemberDao.idTypesForNumber', () {
    late Database raw;
    late MemberDao dao;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    setUp(() async {
      raw = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppDatabase.schemaVersion,
          onCreate: AppDatabase.createSchema,
          singleInstance: false,
        ),
      );
      dao = MemberDao(AppDatabase.forTesting(raw));
    });

    tearDown(() => raw.close());

    HouseholdMemberEntity member(String number, String type) =>
        HouseholdMemberEntity(
          id: '0',
          name: 'Rahima',
          gender: 'female',
          dob: '1995-03-02',
          villageId: '5',
          nationalId: number,
          idType: type,
          syncStatus: 'NotSynced',
        );

    test('returns the types saved with the number', () async {
      await dao.insertLocal(member('1234567890', 'NID'));
      expect(await dao.idTypesForNumber(' 1234567890 '), ['NID']);
      expect(await dao.idTypesForNumber('999'), isEmpty);
      expect(await dao.idTypesForNumber(''), isEmpty);
    });

    test('findByIdNumber returns the member to open', () async {
      final id = await dao.insertLocal(member('1234567890', 'NID'));
      final found = await dao.findByIdNumber('1234567890');
      expect(found.single.id, id);
      expect(found.single.idType, 'NID');
    });

    test("skips the edited member's own row", () async {
      final id = await dao.insertLocal(member('1234567890', 'NID'));
      expect(
        await dao.idTypesForNumber('1234567890', excludeMemberId: id),
        isEmpty,
      );
    });
  });

  group('EnrollmentController.idNumberInBatch', () {
    late EnrollmentController controller;

    setUp(() async {
      controller = EnrollmentController();
      await controller.initializeHousehold(healthWorkerId: '1', villageId: '5');
      controller.updateHead(
        name: 'Karim',
        age: 40,
        gender: 'Male',
        dateOfBirth: '1986-01-01',
        idType: 'NID',
        idNumber: '1234567890',
        maritalStatus: 'Married',
        disabilityStatus: 'No',
      );
    });

    HouseholdMember member(String type, String number) => HouseholdMember(
          name: 'Rahima',
          age: 30,
          gender: 'Female',
          dateOfBirth: '1996-01-01',
          idType: type,
          idNumber: number,
          maritalStatus: 'Married',
          disabilityStatus: 'No',
          relationshipToHead: 'Other',
        );

    test("a member can't reuse the head's NID", () {
      expect(controller.idNumberInBatch('NID', '1234567890'), isTrue);
      expect(controller.idNumberInBatch('National ID', '1234567890'), isTrue);
      expect(controller.idNumberInBatch('NID', '0987654321'), isFalse);
    });

    test("the head form does not clash with the head's own number", () {
      expect(
        controller.idNumberInBatch('NID', '1234567890', includeHead: false),
        isFalse,
      );
    });

    test('an added member holding a BRN blocks the same BRN', () {
      controller.addMember(member('BRN', 'B-77'));
      expect(controller.idNumberInBatch('BRN', 'B-77'), isTrue);
      expect(
        controller.idNumberInBatch('BRN', 'B-77', includeHead: false),
        isTrue,
      );
      expect(controller.idNumberInBatch('NID', 'B-77'), isFalse);
    });
  });
}
