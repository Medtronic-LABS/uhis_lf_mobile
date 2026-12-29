import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/household_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/core/db/service_member_dao.dart';
import 'package:uhis_next/features/household/enrollment/link_member_route_extra.dart';
import 'package:uhis_next/features/household/enrollment/nid_ocr_service.dart';
import 'package:uhis_next/features/household/enrollment/household_location.dart';
import 'package:uhis_next/features/household/household_list_screen.dart';
import 'package:uhis_next/features/household/service_static_filter.dart';

/// LEAP-307 — an external member is a member with no household: it is sent
/// with the standalone members and shown on the External member list.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database raw;
  late MemberDao members;
  late ServiceMemberDao service;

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
    members = MemberDao(db);
    service = ServiceMemberDao(db);
  });

  tearDown(() => raw.close());

  Future<String> saveExternal() => members.insertLocal(
        const HouseholdMemberEntity(
          id: '0',
          name: 'Karim',
          gender: 'male',
          dob: '1990-01-01',
          villageId: '5',
          subVillageId: '51',
          isActive: true,
          syncStatus: 'NotSynced',
        ),
      );

  test('is sent with the standalone members', () async {
    final id = await saveExternal();

    final pending = await members.getOtherUnsyncedMembers();

    expect(pending.map((m) => m.id), [id]);
    expect(pending.single.householdId, isNull);
  });

  test('is on the External member list, not All members', () async {
    final id = await saveExternal();

    final external = await service.getMembers(
      filter: ServiceStaticFilter.externalMembers,
    );
    final all = await service.getMembers(
      filter: ServiceStaticFilter.allMembers,
    );

    expect(external.map((r) => r.member.id), [id]);
    expect(all, isEmpty);
  });

  test('a member with only a household reference is not on it', () async {
    await members.insertLocal(
      const HouseholdMemberEntity(
        id: '0',
        name: 'Rahim',
        householdReferenceId: 'hh-ref',
        isActive: true,
        syncStatus: 'NotSynced',
      ),
    );
    final id = await saveExternal();

    final external = await service.getMembers(
      filter: ServiceStaticFilter.externalMembers,
    );

    expect(external.map((r) => r.member.id), [id]);
  });

  group('form fields from the scanner', () {
    test('a read card fills the form', () {
      final extra = scanRouteExtra(
        const NidScanResult(
          NidScanStatus.success,
          NidCardData(
            nidNumber: '1234567890',
            name: 'KARIM',
            dateOfBirth: '1990-01-01',
            gender: NidGender.male,
          ),
        ),
      );

      expect(extra, {
        'fromNidScan': true,
        'nidNumber': '1234567890',
        'name': 'KARIM',
        'dateOfBirth': '1990-01-01',
        'gender': 'Male',
      });
    });

    test('Register manually opens a blank form', () {
      expect(
        scanRouteExtra(const NidScanResult(NidScanStatus.skipped)),
        isEmpty,
      );
    });
  });

  group('household cards', () {
    const household = HouseholdEntity(id: '112', fhirId: 'hh-fhir-112');
    HouseholdMemberEntity loose(String id, {String? hhFhir}) =>
        HouseholdMemberEntity(
          id: id,
          name: 'M$id',
          householdFhirId: hhFhir,
          isActive: true,
        );

    test("an external member isn't put on another household's card", () {
      final grouped = regroupMembersWithoutHousehold(
        {
          '': [loose('1', hhFhir: 'hh-fhir-112'), loose('2')],
        },
        [household],
      );

      expect(grouped.keys, ['112']);
      expect(grouped['112']!.map((m) => m.id), ['1']);
    });

    test('a member that names its household joins its card', () {
      final grouped = regroupMembersWithoutHousehold(
        {
          '112': [
            const HouseholdMemberEntity(
              id: '3',
              householdId: '112',
              isActive: true,
            ),
          ],
          '': [loose('1', hhFhir: 'hh-fhir-112')],
        },
        [household],
      );

      expect(grouped['112']!.map((m) => m.id), ['3', '1']);
    });
  });

  test('a member with only a household reference is not external', () {
    const external = HouseholdMemberEntity(id: '1', isActive: true);
    const byRef = HouseholdMemberEntity(
      id: '2',
      householdReferenceId: 'hh-ref',
      isActive: true,
    );
    const byFhir = HouseholdMemberEntity(
      id: '3',
      householdFhirId: 'hh-fhir',
      isActive: true,
    );

    expect(isExternalMember(external), isTrue);
    expect(isExternalMember(byRef), isFalse);
    expect(isExternalMember(byFhir), isFalse);
  });
}
