import 'package:flutter/foundation.dart';

import '../../../core/db/member_dao.dart';
import '../../../core/db/patient_dao.dart';
import '../../../core/models/patient.dart';
import '../../household/enrollment/household_wire_builder.dart';
import 'canonical_visit_data.dart';

/// Post-submit side effects for pregnancy outcome — mirrors Android
/// `AssessmentViewModel.savePregnancyOutcomeDetails`:
/// 1. Register live babies as household members
/// 2. Mark mother inactive when maternal death is recorded
class PregnancyOutcomeSideEffects {
  PregnancyOutcomeSideEffects({
    required MemberDao memberDao,
    required PatientDao patientDao,
  })  : _members = memberDao,
        _patients = patientDao;

  final MemberDao _members;
  final PatientDao _patients;

  /// Runs after a successful pregnancy-outcome assessment save.
  ///
  /// Returns wire-ready household-member maps for any newly created babies so
  /// the caller can attach them to the next `offline-sync/create` push.
  Future<List<Map<String, dynamic>>> apply({
    required CanonicalVisitData data,
    required String? motherMemberId,
    required String? motherPatientId,
    required String? householdId,
    // The SK recording the outcome — stored as the babies' registrar.
    int? skUserId,
    Map<String, dynamic>? provenance,
  }) async {
    final wireBabies = <Map<String, dynamic>>[];

    // Spice: deactivate mother when maternalDeath.timeOfDeath is present.
    final timeOfDeath = data.getValue('timeOfDeath')?.toString().trim();
    if (timeOfDeath != null &&
        timeOfDeath.isNotEmpty &&
        timeOfDeath.toLowerCase() != 'null') {
      await _markMotherInactive(
        motherMemberId: motherMemberId,
        motherPatientId: motherPatientId,
      );
    }

    // Spice registers babies whenever newbornDetails + dateOfDelivery exist
    // (including maternal death with delivery outcomes / liveBirthNumbers).
    final deliveryDate = data.getValue('dateOfDelivery')?.toString().trim();
    if (deliveryDate == null || deliveryDate.isEmpty) return wireBabies;

    final newborns = data.getValue('newbornDetails');
    if (newborns is! List || newborns.isEmpty) return wireBabies;

    final mother = await _resolveMother(
      memberId: motherMemberId,
      patientId: motherPatientId,
    );
    if (mother == null) {
      debugPrint(
          '[PregnancyOutcome] baby registration skipped — mother not found');
      return wireBabies;
    }

    final motherName = mother.name?.trim().isNotEmpty == true
        ? mother.name!.trim()
        : 'Mother';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final registrar =
        (skUserId != null && skUserId > 0) ? '$skUserId' : null;

    final localHouseholdId = householdId ?? mother.householdId;

    for (var index = 0; index < newborns.length; index++) {
      final raw = newborns[index];
      if (raw is! Map) continue;
      if (!_isBabyAlive(raw['isBabyAlive'])) continue;

      final sex = raw['sex']?.toString().trim().toLowerCase() ?? '';
      // Spice names by newbornDetails index (1-based), not live-only count.
      final babyName = 'Baby ${index + 1} of $motherName';
      final dobWire = _dateWire(deliveryDate);

      // UHIS / enrollment parity: insertLocal keeps sync_status NotSynced so
      // getUnsynced() picks the baby up on offline-sync/create. upsertMany()
      // routed through insertOrUpdateFromBE() and incorrectly stamped Success.
      final localId = await _members.insertLocal(
        HouseholdMemberEntity(
          id: '0',
          householdId: localHouseholdId,
          householdFhirId: mother.householdFhirId,
          householdReferenceId:
              mother.householdReferenceId ?? localHouseholdId,
          name: babyName,
          gender: sex,
          dob: dobWire,
          patientId: null,
          villageId: mother.villageId,
          villageName: mother.villageName,
          subVillageId: mother.subVillageId,
          subVillageName: mother.subVillageName,
          shasthyaShebikaId: mother.shasthyaShebikaId,
          shasthyaKormiId: registrar,
          createdBySpiceUserId: registrar,
          createdByRoleName:
              registrar == null ? null : HouseholdWireBuilder.skRole,
          isActive: true,
          isHouseholdHead: false,
          motherReferenceId: mother.referenceId ?? mother.id,
          motherPatientId: mother.patientId ?? motherPatientId,
          guardianId: mother.referenceId ?? mother.id,
          guardianFhirId: mother.fhirId ?? mother.id,
          latitude: mother.latitude,
          longitude: mother.longitude,
          createdAt: nowMs,
          updatedAt: nowMs,
          syncStatus: 'NotSynced',
        ),
      );
      await _members.setReferenceId(localId);

      // Read the row back rather than rebuilding it, so the wire carries
      // what SQLite stored — including the trigger-assigned txnId.
      final persisted = (await _members.getById(localId))!;

      // Bridge into patients so worklist / household UI can see the baby.
      final patient = Patient(
        id: localId,
        patientId: null,
        name: babyName,
        gender: sex,
        dob: dobWire,
        householdId: localHouseholdId,
        villageId: mother.subVillageId ?? mother.villageId,
        villageName: mother.subVillageName ?? mother.villageName,
        isActive: true,
        updatedAt: nowMs,
        rawJson: '{}',
        age: 0,
      );
      await _patients.upsertMany([patient]);

      wireBabies.add(
          toHouseholdMemberWire(entity: persisted, provenance: provenance));

      debugPrint(
          '[PregnancyOutcome] registered baby "$babyName" localId=$localId');
    }

    return wireBabies;
  }

  Future<void> _markMotherInactive({
    required String? motherMemberId,
    required String? motherPatientId,
  }) async {
    final mother = await _resolveMother(
      memberId: motherMemberId,
      patientId: motherPatientId,
    );
    if (mother == null) {
      debugPrint(
          '[PregnancyOutcome] maternal death — mother not found to deactivate');
      return;
    }
    // Spice: NotSynced so getOtherUnsyncedMembers pushes isActive=false.
    await _members.updateMemberDeceasedReason(
      mother.id,
      isActive: false,
    );
    final patientId = mother.patientId ?? motherPatientId;
    if (patientId != null && patientId.isNotEmpty) {
      final patient = await _patients.byId(patientId);
      if (patient != null) {
        await _patients.upsertMany([
          patient.copyWithActive(false),
        ]);
      }
    }
    debugPrint(
        '[PregnancyOutcome] mother marked inactive id=${mother.id}');
  }

  Future<HouseholdMemberEntity?> _resolveMother({
    required String? memberId,
    required String? patientId,
  }) async {
    if (memberId != null && memberId.isNotEmpty) {
      final byId = await _members.getById(memberId);
      if (byId != null) return byId;
    }
    if (patientId != null && patientId.isNotEmpty) {
      final byPatient = await _members.getByPatientId(patientId);
      if (byPatient != null) return byPatient;
      // patients.id is often the local member PK after sync bridge.
      return _members.getById(patientId);
    }
    return null;
  }

  /// Matches [_asYesNoWire] / Spice `"Yes"` option ids on newborn cards.
  static bool _isBabyAlive(Object? value) {
    if (value == null) return false;
    final s = value.toString().trim().toLowerCase();
    return s == 'yes' || s == 'true' || s == '1';
  }

  static String _dateWire(String raw) {
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    final m = parsed.month.toString().padLeft(2, '0');
    final d = parsed.day.toString().padLeft(2, '0');
    return '${parsed.year}-$m-${d}T00:00:00+00:00';
  }

  /// Wire DTO for offline-sync/create `householdMembers[]` (Spice shape).
  ///
  /// Delegates to [HouseholdWireBuilder] so babies, and any other pending
  /// member that rides an assessment push, serialise exactly like the
  /// enrollment and Offline Sync paths. The push itself passes a [builder]
  /// with the worker's village names (AssessmentRepository); without one the
  /// names stored on the row (copied from the mother) are used.
  static Map<String, dynamic> toHouseholdMemberWire({
    required HouseholdMemberEntity entity,
    Map<String, dynamic>? provenance,
    HouseholdWireBuilder? builder,
    int? skUserId,
  }) {
    return (builder ?? HouseholdWireBuilder.fromFormConfig()).member(
      entity,
      provenance: provenance,
      nestedUnderHousehold: false,
      skUserId: skUserId,
    );
  }
}
