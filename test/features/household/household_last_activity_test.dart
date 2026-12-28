import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/household_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/features/household/household_last_activity.dart';

/// LEAP-304 — a new household's "Last Visit" is the day it was registered,
/// not "Never visited" (Spice `last_activity_at`).
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  final created = DateTime(2026, 12, 23, 9, 30);
  final createdMs = created.millisecondsSinceEpoch;

  group('householdLastActivity', () {
    test('a new household with no visit shows its registration', () {
      expect(householdLastActivity(recordCreatedMs: createdMs), created);
    });

    test('a later visit wins', () {
      final visit = DateTime(2026, 12, 24, 11, 0);
      expect(
        householdLastActivity(lastVisit: visit, recordCreatedMs: createdMs),
        visit,
      );
    });

    test('a member added after the last visit wins', () {
      final visit = DateTime(2026, 12, 20, 11, 0);
      expect(
        householdLastActivity(lastVisit: visit, recordCreatedMs: createdMs),
        created,
      );
    });

    test('nothing known stays null ("Never visited")', () {
      expect(householdLastActivity(), isNull);
      expect(householdLastActivity(recordCreatedMs: 0), isNull);
    });
  });

  group('HouseholdDao.lastRecordCreatedMs', () {
    late Database raw;
    late HouseholdDao households;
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
      final db = AppDatabase.forTesting(raw);
      households = HouseholdDao(db);
      members = MemberDao(db);
    });

    tearDown(() => raw.close());

    Future<String> household({String? fhirId}) => households.insertLocal(
          HouseholdEntity(
            id: '0',
            fhirId: fhirId,
            householdNo: 'HH1',
            villageId: '5',
            createdAt: createdMs,
            updatedAt: createdMs,
          ),
        );

    Future<String> member(
      String hhId,
      DateTime at, {
      String? householdFhirId,
    }) =>
        members.insertLocal(
          HouseholdMemberEntity(
            id: '0',
            name: 'M',
            householdId: hhId,
            householdFhirId: householdFhirId,
            villageId: '5',
            createdAt: at.millisecondsSinceEpoch,
            updatedAt: at.millisecondsSinceEpoch,
          ),
        );

    test('is the household registration when it has no later member',
        () async {
      final hhId = await household();
      await member(hhId, created);
      expect(await households.lastRecordCreatedMs(hhId), createdMs);
    });

    test('a member added later moves it on', () async {
      final hhId = await household();
      await member(hhId, created);
      final added = DateTime(2026, 12, 26, 10, 0);
      await member(hhId, added);
      expect(
        await households.lastRecordCreatedMs(hhId),
        added.millisecondsSinceEpoch,
      );
    });

    test('a sync status change does not move it', () async {
      final hhId = await household();
      final memberId = await member(hhId, created);
      // Both stamp updated_at = now; created_at must stay.
      await households.updateSyncStatus([hhId], 'InProgress');
      await members.updateSyncStatus([memberId], 'NetworkError');
      expect(await households.lastRecordCreatedMs(hhId), createdMs);
    });

    test('resolves a server household id, household and members', () async {
      final hhId = await household(fhirId: 'hh-fhir-9');
      // Later than the household, so the member lookup by server id is what
      // gives the result: the test fails if that lookup finds nothing.
      final added = DateTime(2026, 12, 26, 10, 0);
      await member(hhId, added, householdFhirId: 'hh-fhir-9');
      expect(
        await households.lastRecordCreatedMs('hh-fhir-9'),
        added.millisecondsSinceEpoch,
      );
    });

    // Review on #831: a pull merges the server row over a stamped one, and
    // the server row has no createdAt.
    test('a pull after push keeps the household registration time', () async {
      final hhId = await household();
      await households.updateFhirId(
          localId: hhId, fhirId: 'hh-fhir-1', syncStatus: 'Success');
      await households.insertOrUpdateFromBE(const HouseholdEntity(
        id: '0',
        fhirId: 'hh-fhir-1',
        householdNo: 'HH1',
        villageId: '5',
        syncStatus: 'Success',
      ));
      expect(await households.lastRecordCreatedMs(hhId), createdMs);
    });

    test('a pull after push keeps a member\'s added time', () async {
      final hhId = await household(fhirId: 'hh-fhir-2');
      final added = DateTime(2026, 12, 26, 10, 0);
      final memberId = await member(hhId, added, householdFhirId: 'hh-fhir-2');
      await members.updateFhirId(
          localId: memberId, fhirId: 'm-fhir-2', syncStatus: 'Success');
      await members.insertOrUpdateFromBE(const HouseholdMemberEntity(
        id: '0',
        fhirId: 'm-fhir-2',
        name: 'M',
        householdFhirId: 'hh-fhir-2',
        villageId: '5',
        syncStatus: 'Success',
      ));
      expect(
        await households.lastRecordCreatedMs(hhId),
        added.millisecondsSinceEpoch,
      );
    });

    test('is null for an unknown household', () async {
      expect(await households.lastRecordCreatedMs('999'), isNull);
    });
  });
}
