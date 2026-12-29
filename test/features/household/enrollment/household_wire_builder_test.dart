import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:uhis_next/core/auth/user_hierarchy_service.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/household_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_option_ids.dart';
import 'package:uhis_next/features/household/enrollment/household_wire_builder.dart';
import 'package:uhis_next/features/visit/forms/pregnancy_outcome_side_effects.dart';
import 'package:uhis_next/features/visit/forms/form_config.dart';

/// Household / member create payload — single source of truth.
///
/// Expected values come from the UHIS QA fixture `01_household_member`
/// (SK_API_Payloads.md), i.e. what Spice sends for the same registration.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database raw;
  late HouseholdDao households;
  late MemberDao members;
  late EnrollmentOptionIds ids;
  late HouseholdWireBuilder builder;

  const provenance = {
    'modifiedDate': '2026-12-15T06:51:36.56Z',
    'organizationId': '63',
    'spiceUserId': 5,
    'userId': '64',
  };

  setUpAll(() async {
    final config = await FormConfig.load(rootBundle);
    ids = EnrollmentOptionIds(config.fields);
    builder = HouseholdWireBuilder(ids);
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
    final db = AppDatabase.forTesting(raw);
    households = HouseholdDao(db);
    members = MemberDao(db);
  });

  tearDown(() => raw.close());

  /// Saves fixture 01 the way EnrollmentController._persistLocally does:
  /// screen labels in, option ids stored.
  Future<({String hhId, List<String> memberIds})> saveFixture01() async {
    final hhId = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        householdNo: 'HH2679',
        name: 'SpiceFamilykwbV',
        village: 'WARD NO. 01',
        villageId: '5',
        subVillageId: '53',
        subVillageName: 'MADHYA SOHAGPUR',
        memberCount: 2,
        householdType: ids.householdType('BRAC VO'),
        householdHeadOccupation: ids.occupation('Garments worker'),
        disabilityPersonsCount: 0,
        shasthyaShebikaId: '1',
        latitude: 12.9767567,
        longitude: 77.6776262,
        createdAt: 1797317496568,
        updatedAt: 1797317496568,
        syncStatus: 'NotSynced',
      ),
    );
    await households.setReferenceId(hhId);

    Future<String> saveMember({
      required String name,
      required String dob,
      required String idType,
      String? nationalId,
      required bool head,
    }) async {
      final id = await members.insertLocal(
        HouseholdMemberEntity(
          id: '0',
          householdId: hhId,
          householdReferenceId: hhId,
          name: name,
          gender: ids.gender('Male'),
          dob: dob,
          phone: '01700000000',
          phoneNumberCategory: ids.phoneNumberCategory('Personal (Self)'),
          nationalId: nationalId,
          idType: ids.idType(idType),
          villageId: '5',
          villageName: 'WARD NO. 01',
          subVillageId: '53',
          subVillageName: 'MADHYA SOHAGPUR',
          shasthyaShebikaId: '1',
          maritalStatus: ids.maritalStatus('Single'),
          disability: ids.disability('No'),
          isHouseholdHead: head,
          isActive: true,
          latitude: 12.9767567,
          longitude: 77.6776262,
          createdAt: 1797317496568,
          updatedAt: 1797317496568,
          syncStatus: 'NotSynced',
        ),
      );
      await members.setReferenceId(id);
      return id;
    }

    final head = await saveMember(
      name: 'SpiceFamilyMemberPePI',
      dob: '2001-01-01',
      idType: 'National ID',
      nationalId: '12446565646867668',
      head: true,
    );
    final child = await saveMember(
      name: 'SpiceFamilyMemberIwCn',
      dob: '2019-06-15',
      idType: 'Not Available',
      head: false,
    );
    return (hhId: hhId, memberIds: [head, child]);
  }

  test('household matches UHIS fixture 01', () async {
    final saved = await saveFixture01();
    final hh = await builder.householdFromRows(
      householdDao: households,
      memberDao: members,
      hhLocalId: saved.hhId,
      memberLocalIds: saved.memberIds,
      provenance: provenance,
      skUserId: 5,
    );

    expect(hh['householdNo'], 'HH2679'); // String, not a number
    expect(hh['householdType'], 'BRACVO');
    expect(hh['householdHeadOccupation'], 'Garments worker');
    expect(hh['shasthyaShebikaId'], 1); // SS worker, not the SK user
    expect(hh['villageId'], 5);
    expect(hh['subVillageId'], 53);
    expect(hh['village'], 'WARD NO. 01');
    expect(hh['noOfPeople'], 2);
    expect(hh['disabilityPersonsCount'], 0);
    expect(hh.containsKey('subVillage'), isFalse);

    final memberMaps = hh['householdMembers'] as List;
    final head = memberMaps[0] as Map<String, dynamic>;
    expect(head['dateOfBirth'], '2001-01-01T00:00:00+00:00');
    expect(head['gender'], 'male');
    expect(head['idType'], 'nid');
    expect(head['nationalId'], '12446565646867668');
    expect(head['maritalStatus'], 'single');
    expect(head['disability'], 'absent');
    expect(head['phoneNumberCategory'], 'personal');
    expect(head['shasthyaShebikaId'], 1);
    expect(head['subVillage'], 'MADHYA SOHAGPUR');
    expect(head['subVillageId'], 53);
    expect(head['isHouseholdHead'], isTrue);
    expect(head['isChild'], isFalse);
    expect(head['householdReferenceId'], saved.hhId);
    expect(head.containsKey('householdId'), isFalse);

    final child = memberMaps[1] as Map<String, dynamic>;
    expect(child['idType'], 'na');
    // Spice's Gson drops null fields, so an empty NID is absent.
    expect(child.containsKey('nationalId'), isFalse);
    expect(child.containsKey('isPregnant'), isFalse);
    expect(child.containsKey('patientId'), isFalse);
    expect(child['isChild'], isTrue);
  });

  test(
    'first push and Offline Sync retry build the identical household',
    () async {
      final saved = await saveFixture01();

      // Online: EnrollmentRepository.buildEnrollmentPayload.
      final online = await builder.householdFromRows(
        householdDao: households,
        memberDao: members,
        hhLocalId: saved.hhId,
        memberLocalIds: saved.memberIds,
        provenance: provenance,
        skUserId: 5,
      );

      // Offline: OfflinePushService.pushAll queries.
      final pending = await households.getUnsynced(includeFailed: true);
      final nested = await members.getUnsyncedForHousehold(
        pending.single.id,
        excludeIds: const [],
        includeFailed: true,
      );
      final offline = builder.householdWithMembers(
        pending.single,
        nested,
        provenance: provenance,
        skUserId: 5,
      );

      expect(offline, online);
    },
  );

  test('pre-v62 rows still send option ids, not screen labels', () async {
    final legacy = HouseholdMemberEntity(
      id: '7',
      referenceId: '7',
      name: 'Rahima',
      gender: 'Female',
      dob: '1995-03-02',
      phoneNumberCategory: 'Head of Household',
      maritalStatus: 'Married',
      idType: 'National ID',
      disability: 'no',
      villageId: '5',
      isActive: true,
    );
    final wire = builder.member(
      legacy,
      provenance: provenance,
      nestedUnderHousehold: false,
    );
    expect(wire['gender'], 'female');
    expect(wire['phoneNumberCategory'], 'household_head');
    expect(wire['maritalStatus'], 'married');
    expect(wire['idType'], 'nid');
    expect(wire['disability'], 'absent');
  });

  test('pregnancy-outcome baby omits identity / marital / disability', () {
    final baby = HouseholdMemberEntity(
      id: '9',
      referenceId: '9',
      name: 'Baby of Rahima',
      gender: 'female',
      dob: '2026-12-01T00:00:00+00:00',
      motherReferenceId: '7',
      villageId: '5',
      isActive: true,
    );
    final wire = builder.member(
      baby,
      provenance: null,
      nestedUnderHousehold: false,
    );
    expect(wire['idType'], '');
    expect(wire['isChild'], isTrue);
    expect(wire.containsKey('maritalStatus'), isFalse);
    expect(wire.containsKey('disability'), isFalse);
    expect(wire['motherReferenceId'], '7');
    expect(wire.containsKey('guardianId'), isFalse);
    expect(wire.containsKey('provenance'), isFalse);
  });

  group('member QR code (LEAP-306)', () {
    HouseholdMemberEntity memberWithQr(String? qr) => HouseholdMemberEntity(
          id: '11',
          referenceId: '11',
          name: 'Rahima',
          gender: 'female',
          dob: '1995-03-02',
          villageId: '5',
          isActive: true,
          qrCode: qr,
        );

    test('sends qrCode when the member has one', () {
      final wire = builder.member(
        memberWithQr(' QR-123 '),
        provenance: provenance,
        nestedUnderHousehold: false,
      );
      expect(wire['qrCode'], 'QR-123');
    });

    test('leaves qrCode out when none is linked', () {
      for (final qr in [null, '', '  ']) {
        final wire = builder.member(
          memberWithQr(qr),
          provenance: provenance,
          nestedUnderHousehold: false,
        );
        expect(wire.containsKey('qrCode'), isFalse, reason: 'qr=$qr');
      }
    });
  });

  test('an external member (LEAP-307) sends no householdId, its own village',
      () {
    final wire = builder.member(
      const HouseholdMemberEntity(
        id: '12',
        referenceId: '12',
        name: 'Karim',
        gender: 'male',
        dob: '1990-01-01',
        villageId: '5',
        subVillageId: '51',
        isActive: true,
      ),
      provenance: provenance,
      nestedUnderHousehold: false,
    );

    expect(wire.containsKey('householdId'), isFalse);
    expect(wire['villageId'], 5);
    expect(wire['subVillageId'], isNotNull);
  });

  test('legacy household with village == sub-village sends village only', () {
    final hh = HouseholdEntity(
      id: '3',
      referenceId: '3',
      householdNo: 'HH3',
      villageId: '5',
      subVillageId: '5',
    );
    final wire = builder.household(
      hh,
      members: const [],
      provenance: provenance,
    );
    expect(wire['villageId'], 5);
    expect(wire.containsKey('subVillageId'), isFalse);
  });

  test('existing member re-send carries patientId + version (UHIS 09)', () {
    final mother = HouseholdMemberEntity(
      id: '7',
      referenceId: '7',
      fhirId: '3301',
      patientId: '3302',
      version: '1',
      name: 'Rahima',
      gender: 'female',
      dob: '1998-01-01T00:00:00+00:00',
      villageId: '5',
      isActive: true,
      isPregnant: true,
    );
    final wire = builder.member(
      mother,
      provenance: null,
      nestedUnderHousehold: false,
    );
    expect(wire['id'], '3301');
    expect(wire['patientId'], '3302');
    expect(wire['version'], '1');
    // Spice's HouseHoldMember has no isPregnant; pregnancy travels in the
    // assessment, not the member.
    expect(wire.containsKey('isPregnant'), isFalse);
  });

  test('pulled household + FO-registered member keep server identity and '
      'original registrar after a DB round trip', () async {
    // Shape of a fetch-synced-data row: registered by an FO (user 77), now
    // edited and re-pushed by SK user 5.
    final hhId = await households.insertOrUpdateFromBE(
      HouseholdEntity.fromApiJson({
        'id': '9001',
        'referenceId': 'hh-9001',
        'householdNo': 'HH9',
        'villageId': 5,
        'version': '3',
        'lastUpdated': '2026-11-01T10:00:00Z',
        'createdBySpiceUserId': 77,
      }),
    );
    final memberId = await members.insertOrUpdateFromBE(
      HouseholdMemberEntity.fromApiJson({
        'id': '9101',
        'referenceId': 'm-9101',
        'householdId': '9001',
        'name': 'Ayesha',
        'gender': 'female',
        'dateOfBirth': '1995-03-01',
        'villageId': 5,
        'version': '2',
        'lastUpdated': '2026-11-01T10:00:00Z',
        'createdBySpiceUserId': 77,
        'createdByRoleName': 'FIELD_OFFICER',
        'shasthyaKormiId': 41,
      }),
    );

    final hhRow = (await households.getById(hhId))!;
    final memberRow = (await members.getById(memberId))!;
    final wire = builder.householdWithMembers(
      hhRow,
      [memberRow],
      provenance: provenance,
      skUserId: 5,
    );

    expect(wire['id'], '9001');
    expect(wire['version'], '3');
    expect(wire['lastUpdated'], '2026-11-01T10:00:00Z');
    expect(wire['createdBySpiceUserId'], 77);

    final m = (wire['householdMembers'] as List).single as Map;
    expect(m['id'], '9101');
    expect(m['version'], '2');
    expect(m['lastUpdated'], '2026-11-01T10:00:00Z');
    expect(m['createdBySpiceUserId'], 77);
    expect(m['createdByRoleName'], 'FIELD_OFFICER');
    expect(m['shasthyaKormiId'], 41);
  });

  test('new household on this device: SK is the registrar, no server id', () {
    final wire = builder.householdWithMembers(
      HouseholdEntity(
        id: '4',
        referenceId: '4',
        householdNo: 'HH4',
        villageId: '5',
      ),
      [
        HouseholdMemberEntity(
          id: '8',
          referenceId: '8',
          name: 'Rina',
          gender: 'female',
          villageId: '5',
          isActive: true,
        ),
      ],
      provenance: provenance,
      skUserId: 5,
    );
    expect(wire.containsKey('id'), isFalse);
    expect(wire.containsKey('version'), isFalse);
    expect(wire['createdBySpiceUserId'], 5);
    final m = (wire['householdMembers'] as List).single as Map;
    expect(m['createdBySpiceUserId'], 5);
    expect(m['createdByRoleName'], HouseholdWireBuilder.skRole);
    expect(m['shasthyaKormiId'], 5);
  });

  test('pulled rows without a registrar never claim the current SK', () {
    // PR #806 review: SK 5 edits (e.g. marks deceased) a member another SK
    // registered, and the server's row carried no registrar identifiers. The
    // server overwrites member-shasthya-kormi-id whenever it is sent, so
    // falling back to SK 5 would hand the member to SK 5.
    final wire = builder.householdWithMembers(
      HouseholdEntity(
        id: '12',
        referenceId: 'hh-12',
        fhirId: '9002',
        householdNo: 'HH12',
        villageId: '5',
      ),
      [
        HouseholdMemberEntity(
          id: '13',
          referenceId: 'm-13',
          fhirId: '9102',
          name: 'Karim',
          gender: 'male',
          villageId: '5',
          isActive: false,
        ),
      ],
      provenance: provenance,
      skUserId: 5,
    );
    expect(wire['id'], '9002');
    expect(wire.containsKey('createdBySpiceUserId'), isFalse);
    final m = (wire['householdMembers'] as List).single as Map;
    expect(m.containsKey('shasthyaKormiId'), isFalse);
    expect(m.containsKey('createdBySpiceUserId'), isFalse);
    expect(m.containsKey('createdByRoleName'), isFalse);
  });

  test('a pulled household without an SS is not given the SK as its SS', () {
    // PR #806 review: the undercount sweep re-sends pulled households;
    // sending SK 5 as the SS would move the household on the server. Spice
    // only ever sends the stored / chosen SS.
    final pulled = builder.householdWithMembers(
      HouseholdEntity(
        id: '12',
        fhirId: '9002',
        householdNo: 'HH12',
        villageId: '5',
      ),
      const [],
      provenance: provenance,
      skUserId: 5,
    );
    expect(pulled.containsKey('shasthyaShebikaId'), isFalse);

    // A household enrolled on this phone before v62 (no SS stored) still
    // falls back to the SK, as the old retry path did.
    final legacyLocal = builder.householdWithMembers(
      HouseholdEntity(id: '14', householdNo: 'HH14', villageId: '5'),
      const [],
      provenance: provenance,
      skUserId: 5,
    );
    expect(legacyLocal['shasthyaShebikaId'], 5);

    // Registered on this build with no SS chosen: the choice stands, nothing
    // is sent (Spice parity), even before the first push.
    final registered = builder.householdWithMembers(
      HouseholdEntity(
        id: '15',
        householdNo: 'HH15',
        villageId: '5',
        registeredOnDevice: true,
      ),
      const [],
      provenance: provenance,
      skUserId: 5,
    );
    expect(registered.containsKey('shasthyaShebikaId'), isFalse);
  });

  test('a row registered on this phone keeps its SK after its first push',
      () {
    // PR #806 review A: once the first push stamps a fhirId, the "no server
    // id → this SK" fallback no longer applies; the registrar stored at
    // creation must still go out.
    final member = HouseholdMemberEntity(
      id: '21',
      referenceId: '21',
      fhirId: '9201',
      name: 'Rina',
      gender: 'female',
      villageId: '5',
      isActive: true,
      shasthyaKormiId: '5',
      createdBySpiceUserId: '5',
      createdByRoleName: HouseholdWireBuilder.skRole,
    );
    final wire = builder.member(
      member,
      provenance: null,
      nestedUnderHousehold: false,
      skUserId: 5,
    );
    expect(wire['shasthyaKormiId'], 5);
    expect(wire['createdBySpiceUserId'], 5);
    expect(wire['createdByRoleName'], HouseholdWireBuilder.skRole);
  });

  test('a baby pushed with an assessment carries the SK (review B)', () {
    final baby = HouseholdMemberEntity(
      id: '22',
      referenceId: '22',
      name: 'Baby of Rina',
      gender: 'female',
      villageId: '5',
      isActive: true,
      motherReferenceId: '21',
    );
    final wire = PregnancyOutcomeSideEffects.toHouseholdMemberWire(
      entity: baby,
      builder: builder,
      skUserId: 5,
    );
    expect(wire['shasthyaKormiId'], 5);
    expect(wire['createdBySpiceUserId'], 5);
  });

  test('village names are a snapshot: built once per save or push', () {
    _CountingVillage.reads = 0;
    final hierarchy = _FakeHierarchy([_CountingVillage('5', 'SREERAMPUR')]);
    final names = VillageNames.fromHierarchy(hierarchy);

    for (var i = 0; i < 50; i++) {
      expect(names.village('5'), 'SREERAMPUR');
    }
    expect(_CountingVillage.reads, 1, reason: 'map built once, not per lookup');

    // A hierarchy refresh is picked up by the next save / push's snapshot.
    hierarchy.villageList = [_CountingVillage('5', 'SREERAMPUR NEW')];
    expect(VillageNames.fromHierarchy(hierarchy).village('5'),
        'SREERAMPUR NEW');
  });

  test('new registration sends the income range only, never a made-up '
      'monthlyIncome', () {
    final wire = builder.household(
      HouseholdEntity(
        id: '5',
        referenceId: '5',
        householdNo: 'HH5',
        villageId: '5',
        monthlyIncomeRange: '5001–10000',
      ),
      members: const [],
      provenance: provenance,
    );
    expect(wire['monthlyIncomeRange'], '5001–10000');
    expect(wire.containsKey('monthlyIncome'), isFalse);
  });

  test(
    'legacy household from the server keeps its exact monthlyIncome',
    () async {
      final hhId = await households.insertOrUpdateFromBE(
        HouseholdEntity.fromApiJson({
          'id': '9002',
          'referenceId': 'hh-9002',
          'householdNo': 'HH10',
          'villageId': 5,
          'monthlyIncome': 1500.0,
        }),
      );
      final wire = builder.household(
        (await households.getById(hhId))!,
        members: const [],
        provenance: provenance,
      );
      expect(wire['monthlyIncome'], 1500.0);
      expect(wire.containsKey('monthlyIncomeRange'), isFalse);
    },
  );

  group('village names survive a pull (household 173 on DEV)', () {
    /// Household + member registered on this phone and already synced.
    Future<({String hhId, String memberId})> registeredAndSynced() async {
      final hhId = await households.insertLocal(
        HouseholdEntity(
          id: '0',
          fhirId: '959768',
          referenceId: '173',
          householdNo: 'HH173',
          village: 'SREERAMPUR',
          villageId: '34',
          subVillageId: '204',
          subVillageName: 'KHENGTI-02',
          createdBySpiceUserId: '77',
          syncStatus: 'Success',
        ),
      );
      final memberId = await members.insertLocal(
        HouseholdMemberEntity(
          id: '0',
          fhirId: '959762',
          referenceId: '542',
          householdId: hhId,
          name: 'Prasad m',
          villageId: '34',
          villageName: 'SREERAMPUR',
          subVillageId: '204',
          subVillageName: 'KHENGTI-02',
          isActive: true,
          syncStatus: 'Success',
        ),
      );
      return (hhId: hhId, memberId: memberId);
    }

    test(
      'the pull reads the server\'s subVillage and keeps the rest',
      () async {
        final ids = await registeredAndSynced();

        // What offline-service returns: no village name, no registrar, and
        // the sub-village name under `subVillage`.
        await households.insertOrUpdateFromBE(
          HouseholdEntity.fromApiJson({
            'id': '959768',
            'referenceId': '173',
            'householdNo': 'HH173',
            'villageId': 34,
            'subVillageId': 204,
            'subVillage': 'KHENGTI-02',
            'noOfPeople': 3,
            'version': '2',
          }),
        );
        await members.insertOrUpdateFromBE(
          HouseholdMemberEntity.fromApiJson({
            'id': '959762',
            'referenceId': '542',
            'householdId': '959768',
            'name': 'Prasad m',
            'villageId': 34,
            'subVillageId': 204,
          }),
        );

        final hh = (await households.getById(ids.hhId))!;
        final m = (await members.getById(ids.memberId))!;
        expect(hh.subVillageName, 'KHENGTI-02');
        expect(hh.village, 'SREERAMPUR', reason: 'server never sends it');
        expect(hh.createdBySpiceUserId, '77', reason: 'server never sends it');
        expect(hh.memberCount, 3, reason: 'server values still win');
        expect(m.villageName, 'SREERAMPUR');
        expect(m.subVillageName, 'KHENGTI-02');

        final wire = builder.householdWithMembers(
          hh,
          [m],
          provenance: provenance,
          skUserId: 5,
        );
        expect(wire['village'], 'SREERAMPUR');
        final wm = (wire['householdMembers'] as List).single as Map;
        expect(wm['village'], 'SREERAMPUR');
        expect(wm['subVillage'], 'KHENGTI-02');
        expect(wire['createdBySpiceUserId'], 77);
      },
    );

    test('a row with no names gets them from the worker\'s village list', () {
      final withNames = HouseholdWireBuilder(
        ids,
        names: VillageNames.of(
          villages: {'34': 'SREERAMPUR'},
          subVillages: {'204': 'KHENGTI-02'},
        ),
      );
      // Registered on another device: this phone never had the names.
      final hh = HouseholdEntity(
        id: '9',
        referenceId: '9',
        householdNo: 'HH9',
        villageId: '34',
        subVillageId: '204',
      );
      final m = HouseholdMemberEntity(
        id: '10',
        referenceId: '10',
        name: 'Rina',
        villageId: '34',
        subVillageId: '204',
        isActive: true,
      );

      final wire = withNames.householdWithMembers(
        hh,
        [m],
        provenance: provenance,
        skUserId: 5,
      );

      expect(wire['village'], 'SREERAMPUR');
      final wm = (wire['householdMembers'] as List).single as Map;
      expect(wm['village'], 'SREERAMPUR');
      expect(wm['subVillage'], 'KHENGTI-02');
    });

    test('without a village list the stored names are used', () {
      final wire = builder.member(
        HouseholdMemberEntity(
          id: '11',
          referenceId: '11',
          villageId: '34',
          villageName: 'SREERAMPUR',
          subVillageId: '204',
          subVillageName: 'KHENGTI-02',
          isActive: true,
        ),
        provenance: null,
        nestedUnderHousehold: false,
      );
      expect(wire['village'], 'SREERAMPUR');
      expect(wire['subVillage'], 'KHENGTI-02');
    });
  });

  test('a baby riding a visit push gets the village names', () {
    final wire = PregnancyOutcomeSideEffects.toHouseholdMemberWire(
      entity: HouseholdMemberEntity(
        id: '12',
        referenceId: '12',
        name: 'Baby',
        villageId: '34',
        subVillageId: '204',
        isActive: true,
      ),
      builder: HouseholdWireBuilder(
        ids,
        names: VillageNames.of(
          villages: {'34': 'SREERAMPUR'},
          subVillages: {'204': 'KHENGTI-02'},
        ),
      ),
    );
    expect(wire['village'], 'SREERAMPUR');
    expect(wire['subVillage'], 'KHENGTI-02');
  });

  // LEAP-288 follow-up: Spice sends no spiceRole; the offline-service
  // fills it from the signed-in user.
  test('provenance carries no spiceRole', () {
    final p = HouseholdWireBuilder.provenance(
      userId: 402,
      userFhirId: 'fhir-402',
      organizationId: '981',
      now: DateTime.utc(2026, 12, 18),
    );
    expect(p.containsKey('spiceRole'), isFalse);
    expect(p['spiceUserId'], 402);
    expect(p['userId'], 'fhir-402');
  });
}

/// Counts how often a village's name is read, i.e. how often the id → name
/// map is rebuilt.
class _CountingVillage extends VillageRef {
  _CountingVillage(String id, this._name) : super(id: id, name: _name);

  static int reads = 0;
  final String _name;

  @override
  String get name {
    reads++;
    return _name;
  }
}

class _FakeHierarchy extends ChangeNotifier implements UserHierarchyService {
  _FakeHierarchy(this.villageList);

  List<VillageRef> villageList;

  @override
  List<VillageRef>? get villages => villageList;

  @override
  List<SubVillageRef>? get subVillages => null;

  @override
  List<SsWorker>? get ssWorkers => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}
