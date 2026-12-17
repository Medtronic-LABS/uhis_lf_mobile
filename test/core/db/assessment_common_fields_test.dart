import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/auth/user_hierarchy_service.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';

/// LEAP-288 — fields Spice puts on every assessment
/// (OfflineSyncRepository.convertEntityToRequest): `txnId`,
/// `shasthyaShebikaId` and `peerSupervisorId`.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  final uuidV4 = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  late Database raw;
  late LocalAssessmentDao assessments;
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
    assessments = LocalAssessmentDao(db);
    members = MemberDao(db);
  });

  tearDown(() => raw.close());

  /// A member already registered server-side, so its assessments are ready.
  /// [ss] is the SS stored on the member row; [subVillage] its sub-village.
  Future<int> syncedMember({String? ss, String? subVillage}) async {
    final id = await members.insertLocal(
      const HouseholdMemberEntity(
        id: '0',
        name: 'Rina',
        gender: 'female',
        villageId: '5',
        isActive: true,
        syncStatus: 'Success',
      ),
    );
    await raw.update(
      AppDatabase.tableMembers,
      {
        'fhir_id': 'M-$id',
        'shasthya_shebika_id': ss,
        'sub_village_id': subVillage,
      },
      where: 'id = ?',
      whereArgs: [int.parse(id)],
    );
    return int.parse(id);
  }

  Future<void> link(String ss, String subVillage) => raw.insert(
        AppDatabase.tableSsLinkedVillages,
        {'shasthya_shebika_id': ss, 'sub_village_id': subVillage},
      );

  Future<Object?> pushedSs() async => (await assessments.getUnsyncedForPush())
      .ready
      .single
      .toApiRequest(provenance: null)['shasthyaShebikaId'];

  LocalAssessmentEntity anc(String id, int memberLocalId) =>
      LocalAssessmentEntity(
        id: id,
        householdMemberLocalId: memberLocalId,
        assessmentType: 'ANC',
        assessmentDetails: jsonEncode({'anc': {}}),
        createdAt: DateTime.utc(2026, 12, 1),
      );

  group('txnId', () {
    test('each saved assessment gets its own UUID v4', () async {
      final m = await syncedMember();
      await assessments.insert(anc('a1', m));
      await assessments.insert(anc('a2', m));

      final a1 = (await assessments.getById('a1'))!.txnId;
      final a2 = (await assessments.getById('a2'))!.txnId;
      expect(a1, matches(uuidV4));
      expect(a2, matches(uuidV4));
      expect(a1, isNot(a2));
    });

    test('a retry keeps the id: status changes and re-saves', () async {
      final m = await syncedMember();
      await assessments.insert(anc('a1', m));
      final first = (await assessments.getById('a1'))!;

      await assessments.updateSyncStatus(
        ['a1'],
        AssessmentSyncStatus.networkError,
      );
      await assessments.update(first.copyWith(referralStatus: 'Referred'));
      // insert() replaces the row; a loaded entity carries its id across.
      await assessments.insert(first);

      expect((await assessments.getById('a1'))!.txnId, first.txnId);
    });

    test('the payload sends exactly the stored txnId', () async {
      final m = await syncedMember();
      await assessments.insert(anc('a1', m));

      final ready = (await assessments.getUnsyncedForPush()).ready.single;
      final wire = ready.toApiRequest(provenance: null);

      expect(wire['txnId'], (await assessments.getById('a1'))!.txnId);
    });

    test('v64 upgrade gives queued rows an id, not synced ones', () async {
      await raw.execute(
        'DROP TRIGGER IF EXISTS '
        'trg_${AppDatabase.tableLocalAssessments}_txn_insert',
      );
      final m = await syncedMember();
      await assessments.insert(anc('queued', m));
      await assessments.insert(anc('synced', m));
      await assessments.updateSyncStatus(
        ['synced'],
        AssessmentSyncStatus.success,
      );
      expect((await assessments.getById('queued'))!.txnId, isNull);

      await AppDatabase.onUpgrade(raw, 63, 64);

      expect((await assessments.getById('queued'))!.txnId, matches(uuidV4));
      expect((await assessments.getById('synced'))!.txnId, isNull);
      await assessments.insert(anc('later', m));
      expect((await assessments.getById('later'))!.txnId, matches(uuidV4));
    });
  });

  group('shasthyaShebikaId (Spice getAssessmentMemberDetails)', () {
    test("is the SS linked to the member's sub-village", () async {
      await link('673', '21');
      // The SS stored on the member row is stale (reassigned) and ignored.
      final m = await syncedMember(ss: '500', subVillage: '21');
      await assessments.insert(anc('a1', m));

      expect(await pushedSs(), '673');
    });

    test("prefers the household's sub-village to the member's", () async {
      await link('673', '21');
      await link('700', '22');
      final m = await syncedMember(subVillage: '22');
      final hh = await raw.insert(AppDatabase.tableHouseholds, {
        'household_no': 'HH1',
        'village_id': '5',
        'sub_village_id': '21',
        'fhir_id': 'H-1',
        'sync_status': 'Success',
      });
      await raw.update(
        AppDatabase.tableMembers,
        {'household_id': '$hh'},
        where: 'id = ?',
        whereArgs: [m],
      );
      await assessments.insert(anc('a1', m));

      expect(await pushedSs(), '673');
    });

    test('a sub-village linked to two SS still pushes one assessment',
        () async {
      await link('673', '21');
      await link('674', '21');
      final m = await syncedMember(subVillage: '21');
      await assessments.insert(anc('a1', m));

      expect(await pushedSs(), '673');
    });

    test('is left out when no SS is linked, even if a row stores one',
        () async {
      final m = await syncedMember(ss: '500', subVillage: '21');
      await assessments.insert(anc('a1', m));

      final wire = (await assessments.getUnsyncedForPush())
          .ready
          .single
          .toApiRequest(provenance: null);
      expect(wire.containsKey('shasthyaShebikaId'), isFalse);
    });
  });

  group('peerSupervisorId', () {
    final entity = anc('a1', 1);

    test('sends the supervisor id it is given', () {
      expect(
        entity.toApiRequest(provenance: null, peerSupervisorId: 31)
            ['peerSupervisorId'],
        31,
      );
    });

    test('sends 0 when the SK has no supervisor, as Spice does', () {
      expect(entity.toApiRequest(provenance: null)['peerSupervisorId'], 0);
    });

    test('is read from userProfile.supervisor.id', () {
      final profile = SkProfile.fromJson({
        'id': 402,
        'firstName': 'SK',
        'supervisor': {'id': 31, 'firstName': 'Peer'},
      });
      expect(profile.supervisorId, 31);
      expect(SkProfile.fromJson({'id': 402}).supervisorId, isNull);
    });

    test('survives the profile cache round trip', () {
      final cached = SkProfile.fromJson(
        SkProfile.fromJson({
          'id': 402,
          'supervisor': {'id': 31},
        }).toJson(),
      );
      expect(cached.supervisorId, 31);
    });
  });
}
