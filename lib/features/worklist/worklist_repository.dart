import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/constants/app_strings.dart';
import '../../core/db/assessment_dao.dart';
import '../../core/db/follow_up_dao.dart';
import '../../core/db/immunisation_dao.dart';
import '../../core/db/local_assessment_dao.dart';
import '../../core/db/patient_dao.dart';
import '../../core/db/patient_programmes_dao.dart';
import '../../core/db/pregnancy_snapshot_dao.dart';
import '../../core/models/patient.dart';
import '../../core/models/programme.dart';
import '../../core/models/risk.dart';
import '../../core/models/worklist_entry.dart';
import '../../core/mission/latest_service_badge.dart';
import '../../core/mission/programme_reason.dart' as programme_reason;
import '../../core/risk/clinical_vitals_from_history.dart';
import '../../core/risk/risk_scoring_service.dart';
import '../../core/sync/latest_visit_follow_up.dart';
import '../../core/time/calendar_day.dart';

/// View-model layer above the worklist DAOs. UI consumes [load] /
/// [watchChanges] only — never touches DAOs or the risk engine directly.
class WorklistRepository {
  WorklistRepository({
    required PatientDao patients,
    required PatientProgrammesDao programmes,
    required FollowUpDao followUps,
    required ImmunisationDao immunisations,
    required RiskScoringService risk,
    required LocalAssessmentDao localAssessments,
    required AssessmentDao assessments,
    PregnancySnapshotDao? pregnancySnapshots,
  })  : _patients = patients,
        _programmes = programmes,
        _followUps = followUps,
        _immunisations = immunisations,
        _risk = risk,
        _localAssessments = localAssessments,
        _assessments = assessments,
        _pregnancySnapshots = pregnancySnapshots;

  final PatientDao _patients;
  final PatientProgrammesDao _programmes;
  final FollowUpDao _followUps;
  final ImmunisationDao _immunisations;
  final RiskScoringService _risk;
  final LocalAssessmentDao _localAssessments;
  final AssessmentDao _assessments;
  final PregnancySnapshotDao? _pregnancySnapshots;

  static const _poKinds = programme_reason.pregnancyOutcomeVisitKinds;
  static const _fpKinds = programme_reason.familyPlanningVisitKinds;

  /// Programme.wireTag-family kinds counted as completed ANC / PNC visits
  /// for the visit-count-aware dashboard label (spec v13) — shared with
  /// HouseholdListScreen via `programme_reason.dart` so both surfaces count
  /// visits identically.
  static const _ancKinds = programme_reason.ancVisitKinds;
  static const _pncKinds = programme_reason.pncVisitKinds;

  final _changes = ValueNotifier<int>(0);

  /// Fired after every successful recompute or sync — UI listens to refresh.
  Listenable get changes => _changes;

  Future<List<WorklistEntry>> load({
    Set<Programme> filter = const <Programme>{},
    int limit = 500,
    String? selectedVillageId,
  }) async {
    final rows = await _patients.queryWorklist(
      programmeFilter: filter,
      limit: limit,
    );
    if (rows.isEmpty) return const <WorklistEntry>[];
    final ids = rows
        .map((r) => r['id'] as String?)
        .whereType<String>()
        .toList(growable: false);
    final progMap = await _programmes.programmesForMany(ids);
    final ancSynced = await _assessments.visitCountsByPatients(ids, _ancKinds);
    final pncSynced = await _assessments.visitCountsByPatients(ids, _pncKinds);
    final ancLocal =
        await _localAssessments.visitCountsByPatients(ids, _ancKinds);
    final pncLocal = await _localAssessments.visitCountsByPatients(
      ids,
      programme_reason.pncLocalVisitKinds,
    );
    final poSynced =
        await _assessments.visitCountsByPatients(ids, _poKinds);
    final poLocal =
        await _localAssessments.visitCountsByPatients(ids, _poKinds);
    final fpSynced =
        await _assessments.visitCountsByPatients(ids, _fpKinds);
    final fpLocal =
        await _localAssessments.visitCountsByPatients(ids, _fpKinds);
    final pregnancySnapshots =
        await _pregnancySnapshots?.getAllRows() ?? const {};
    final latestSynced = await _assessments.latestAssessmentForMany(ids);
    final latestLocal =
        await _localAssessments.latestLocalServiceForMany(ids);
    final out = <WorklistEntry>[];
    for (final r in rows) {
      final p = Patient.fromDb(r);
      final snap = pregnancySnapshots[p.id];
      final synced = latestSynced[p.id];
      final local = latestLocal[p.id];
      out.add(_toEntry(
        p,
        programmesOrChildFallback(p, progMap[p.id]),
        ancVisitCount: (ancSynced[p.id] ?? 0) + (ancLocal[p.id] ?? 0),
        pncVisitCount: (pncSynced[p.id] ?? 0) + (pncLocal[p.id] ?? 0),
        deliveryDateMillis: snap?.deliveryDateMillis,
        pregnancyOutcomeCount: (poSynced[p.id] ?? 0) + (poLocal[p.id] ?? 0),
        familyPlanningVisitCount: (fpSynced[p.id] ?? 0) + (fpLocal[p.id] ?? 0),
        latestServiceKind: pickLatestServiceKind(
          syncedKind: synced?.kind,
          syncedAtMs: synced?.occurredAt,
          localKind: local?.type,
          localAtMs: local?.at,
        ),
      ));
    }
    _applySpecSort(out, selectedVillageId: selectedVillageId);
    return out;
  }

  /// The patient's stored programmes, or IMCI for an under-5 who has none
  /// yet (LEAP-298). Programmes are only written by sync, from the server's
  /// `age` or visit history, so a child enrolled on this phone would stay
  /// off Home until a round trip. Same rule as sync (under 5 years), here
  /// from the stored date of birth.
  @visibleForTesting
  static Set<Programme> programmesOrChildFallback(
    Patient p,
    Set<Programme>? stored,
  ) {
    if (stored != null && stored.isNotEmpty) return stored;
    final ageYears = CalendarDay.ageFromDob(p.dob) ?? p.age;
    if (ageYears != null && ageYears < 5) return const {Programme.imci};
    return stored ?? const <Programme>{};
  }

  WorklistEntry _toEntry(
    Patient p,
    Set<Programme> programmes, {
    int ancVisitCount = 0,
    int pncVisitCount = 0,
    int? deliveryDateMillis,
    int pregnancyOutcomeCount = 0,
    int familyPlanningVisitCount = 0,
    String? latestServiceKind,
  }) {
    final age = p.age ?? CalendarDay.ageFromDob(p.dob);
    return WorklistEntry(
      patientId: p.id,
      displayName: p.name ?? WorklistStrings.unnamedPatient,
      age: age,
      dob: p.dob,
      gender: p.gender,
      phoneNumber: p.phone,
      nid: p.nationalId,
      householdNo: p.householdId,
      householdName: null, // Could be populated from household cache
      villageId: p.villageId,
      villageName: p.villageName,
      programmes: programmes,
      band: p.riskBand ?? Band.band4,
      modifier: p.riskModifier ?? Modifier.none,
      reasons: p.riskReasons,
      nextDueAt: p.nextDueAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(p.nextDueAt!),
      lastVisitAt: p.lastVisitAt == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(p.lastVisitAt!),
      ancVisitCount: ancVisitCount,
      pncVisitCount: pncVisitCount,
      deliveryDateMillis: deliveryDateMillis,
      pregnancyOutcomeCount: pregnancyOutcomeCount,
      familyPlanningVisitCount: familyPlanningVisitCount,
      latestServiceKind: latestServiceKind,
    );
  }

  /// Apply sort order — PRD §2.8 priority algorithm:
  ///   1. Band: 1 → 2 → 3 → 4
  ///   2. Modifier: a → b → none
  ///   3. Pregnant > non-pregnant
  ///   4. Longer overdue ranks higher (esp. modifier b; applied whenever
  ///      overdue days > 0 so scheduled overdue is visible even if modifier
  ///      assignment missed a row)
  ///   5. Village match (when SK has selected a village)
  ///   6. Display name (stable tiebreaker)
  ///
  /// Date tier is *not* a primary key — overdue duration is a within-band
  /// tiebreaker only. Date urgency surfaces as modifier `b` + overdue days.
  static void _applySpecSort(
    List<WorklistEntry> entries, {
    String? selectedVillageId,
  }) {
    final now = DateTime.now();

    int bandRank(Band b) => switch (b) {
          Band.band1 => 1,
          Band.band2 => 2,
          Band.band3 => 3,
          Band.band4 => 4,
        };
    int modRank(Modifier m) => switch (m) {
          Modifier.a => 0,
          Modifier.b => 1,
          Modifier.none => 2,
        };
    int overdueDays(WorklistEntry e) {
      final due = e.nextDueAt;
      if (due == null) return 0;
      return CalendarDay.daysBetween(due, now).clamp(0, 999);
    }

    entries.sort((a, b) {
      final byBand = bandRank(a.band).compareTo(bandRank(b.band));
      if (byBand != 0) return byBand;
      final byMod = modRank(a.modifier).compareTo(modRank(b.modifier));
      if (byMod != 0) return byMod;
      final byPreg = (a.isPregnant ? 0 : 1).compareTo(b.isPregnant ? 0 : 1);
      if (byPreg != 0) return byPreg;
      final byOverdue = overdueDays(b).compareTo(overdueDays(a));
      if (byOverdue != 0) return byOverdue;
      if (selectedVillageId != null && selectedVillageId.isNotEmpty) {
        final byVillage = (a.villageId == selectedVillageId ? 0 : 1)
            .compareTo(b.villageId == selectedVillageId ? 0 : 1);
        if (byVillage != 0) return byVillage;
      }
      return a.displayName.compareTo(b.displayName);
    });
  }

  /// Iterate cached patients, derive [PatientFacts] from joined follow-ups +
  /// immunisations, run the risk engine, persist results. Cheap enough to run
  /// after every cold/warm sync (1k patients ≈ <1s on a mid-range Android).
  Future<int> recomputeAllAfterSync() async {
    final patients = await _patients.allForVillages(const <String>[]);
    if (patients.isEmpty) return 0;
    final ids = patients.map((p) => p.id).toList(growable: false);
    final progMap = await _programmes.programmesForMany(ids);
    final followMap = await _followUps.forMany(ids);
    final immMap = await _immunisations.forMany(ids);
    final draftDates = await _localAssessments.latestDraftCreatedAtForMany(ids);
    final localVisitFollowUps =
        await _localAssessments.latestVisitFollowUpForMany(ids);
    final localVitals = await _localAssessments.latestClinicalVitalsForMany(ids);
    final historyVitals = await _vitalsFromAssessmentHistory(ids);
    final now = DateTime.now();

    final clearHistFuPatientIds = <String>[];
    final riskUpdates = <PatientRiskUpdate>[];

    for (final p in patients) {
      final follows = followMap[p.id] ?? const <FollowUpRow>[];
      final imms = immMap[p.id] ?? const <ImmunisationRow>[];
      final localVisit = localVisitFollowUps[p.id];
      final localIsLatest = localVisit != null &&
          (p.lastVisitAt == null || localVisit.visitMs >= p.lastVisitAt!);
      final followsForSchedule = localIsLatest
          ? [
              for (final f in follows)
                if (_followUpStillOpenAfterLocalVisit(f, localVisit.visitMs)) f,
            ]
          : follows;
      final nextDueMs = _resolveNextDueMs(
        follows: follows,
        imms: imms,
        now: now,
        patientNextDueAt: p.nextDueAt,
        patientLastVisitAt: p.lastVisitAt,
        localVisit: localVisit,
      );
      final nextDue = nextDueMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(nextDueMs);
      final vitals = ClinicalVitalsFromHistory.merge(
        localVitals[p.id],
        historyVitals[p.id],
      );
      final facts = _factsFor(
        p,
        programmesOrChildFallback(p, progMap[p.id]),
        followsForSchedule,
        imms,
        vitals,
        now,
        nextDueAt: nextDue,
        latestDraftMs: draftDates[p.id],
      );
      final assessment = _risk.score(facts);
      final draftMs = draftDates[p.id];
      final lastVisit = [
        _lastCompletedMillis(followsForSchedule),
        p.lastVisitAt,
        draftMs,
      ]
          .whereType<int>()
          .fold<int?>(null, (best, v) => best == null || v > best ? v : best);
      final clearNextDue = localIsLatest && nextDueMs == null;
      if (localIsLatest) clearHistFuPatientIds.add(p.id);
      riskUpdates.add(PatientRiskUpdate(
        patientId: p.id,
        sortRank: assessment.sortRank,
        bandWireTag: assessment.band.wireTag,
        modifierWireTag: assessment.modifier.wireTag,
        reasonsJson: jsonEncode(assessment.reasons),
        nextDueAt: nextDueMs,
        lastVisitAt: lastVisit,
        missedVisitCount: facts.missedVisitsLast90d,
        redFlag: facts.redFlag,
        clearNextDueAt: clearNextDue,
      ));
    }

    await _patients.updateRiskMany(riskUpdates);

    if (clearHistFuPatientIds.isNotEmpty) {
      await _followUps.deleteHistorySeededForPatients(clearHistFuPatientIds);
    }

    // Do not advance sync_meta here — UHIS parity: lastSyncTime comes only
    // from the server sync response (OfflineSyncService), never from a local
    // risk recompute.
    _changes.value++;
    return patients.length;
  }

  /// Parse synced assessment-history rows into ClinicalVitals.
  /// Walks newest → oldest per patient and merges so Hb from the latest ANC
  /// visit can combine with gravida from an earlier PWPROFILE row.
  Future<Map<String, ClinicalVitals>> _vitalsFromAssessmentHistory(
    List<String> patientIds,
  ) async {
    final byPatient = await _assessments.forMany(patientIds);
    if (byPatient.isEmpty) return const <String, ClinicalVitals>{};
    final out = <String, ClinicalVitals>{};
    for (final entry in byPatient.entries) {
      ClinicalVitals? merged;
      for (final row in entry.value) {
        final parsed = ClinicalVitalsFromHistory.fromRawJson(
          row.rawJson,
          assessmentType: row.kind,
        );
        if (parsed == null) continue;
        // Rows are ordered occurred_at DESC — accumulate field gaps from older.
        merged = ClinicalVitalsFromHistory.merge(merged, parsed);
      }
      if (merged != null) out[entry.key] = merged;
    }
    return out;
  }

  PatientFacts _factsFor(
    Patient p,
    Set<Programme> programmes,
    List<FollowUpRow> follows,
    List<ImmunisationRow> imms,
    ClinicalVitals? vitals,
    DateTime now, {
    DateTime? nextDueAt,
    int? latestDraftMs,
  }) {
    final cutoff = now.subtract(const Duration(days: 90)).millisecondsSinceEpoch;
    int missed = 0;
    bool lost = false;
    for (final f in follows) {
      if (f.isLost) lost = true;
      final due = f.dueAt;
      if (due == null) continue;
      if (due < now.millisecondsSinceEpoch && due >= cutoff &&
          f.completedAt == null) {
        missed++;
      }
    }
    // Treat overdue immunisations the same way (EPI signal → IMCI band).
    for (final im in imms) {
      final due = im.dueAt;
      if (due == null) continue;
      if (due < now.millisecondsSinceEpoch && due >= cutoff &&
          im.givenAt == null) {
        missed++;
      }
    }

    final daysSinceLast = _daysSinceLastVisit(follows, now);

    // A local draft (offline-saved assessment) counts as a completed visit.
    // Derive effective last-visit days from whichever is more recent: the
    // synced follow-up or the draft timestamp.
    final draftDays = latestDraftMs == null
        ? null
        : now
            .difference(DateTime.fromMillisecondsSinceEpoch(latestDraftMs))
            .inDays;
    final effectiveDaysSince = [daysSinceLast, draftDays]
        .whereType<int>()
        .fold<int?>(null, (best, v) => best == null || v < best ? v : best);

    // When the draft is newer than the scheduled due date, the overdue signal
    // no longer applies — the SK already completed the visit offline.
    final effectiveNextDueAt =
        (latestDraftMs != null &&
                nextDueAt != null &&
                latestDraftMs >= nextDueAt.millisecondsSinceEpoch)
            ? null
            : nextDueAt;

    return PatientFacts(
      patientId: p.id,
      ageYears: p.age ?? CalendarDay.ageFromDob(p.dob),
      programmes: programmes,
      missedVisitsLast90d: missed,
      daysSinceLastVisit: effectiveDaysSince,
      nextDueAt: effectiveNextDueAt,
      lostToFollowUp: lost,
      redFlag: p.redFlag ?? false,
      serverRiskLevel: p.riskHintLevel,
      serverRiskColor: p.riskHintColor,
      vitals: vitals,
    );
  }

  /// Combines open follow-ups / immunisations with the latest **local**
  /// assessment visit when that local visit is at least as new as
  /// [patientLastVisitAt] (synced history). Then history-seeded `hist-fu-…`
  /// rows and follow-ups due at/before the local visit are ignored, and a
  /// null stamp on the local visit clears due instead of falling back.
  @visibleForTesting
  static int? resolveNextDueMs({
    required List<FollowUpRow> follows,
    required List<ImmunisationRow> imms,
    required DateTime now,
    int? patientNextDueAt,
    int? patientLastVisitAt,
    LatestVisitFollowUpDecision? localVisit,
  }) =>
      _resolveNextDueMs(
        follows: follows,
        imms: imms,
        now: now,
        patientNextDueAt: patientNextDueAt,
        patientLastVisitAt: patientLastVisitAt,
        localVisit: localVisit,
      );

  static int? _resolveNextDueMs({
    required List<FollowUpRow> follows,
    required List<ImmunisationRow> imms,
    required DateTime now,
    int? patientNextDueAt,
    int? patientLastVisitAt,
    LatestVisitFollowUpDecision? localVisit,
  }) {
    final localIsLatest = localVisit != null &&
        (patientLastVisitAt == null ||
            localVisit.visitMs >= patientLastVisitAt);
    if (!localIsLatest) {
      return _earliestDueMillis(follows, imms, now) ?? patientNextDueAt;
    }

    final openFollows = <FollowUpRow>[
      for (final f in follows)
        if (_followUpStillOpenAfterLocalVisit(f, localVisit.visitMs)) f,
    ];
    // Age-band childhood stamps can still be ≤ the visit day after a late
    // visit — that milestone is fulfilled; only a *future* stamp counts.
    final localStamp = localVisit.nextFollowUpMs;
    final usableLocalStamp =
        (localStamp != null && localStamp > localVisit.visitMs)
            ? localStamp
            : null;
    return _earliestDueMillis(openFollows, imms, now) ?? usableLocalStamp;
  }

  static bool _followUpStillOpenAfterLocalVisit(FollowUpRow f, int localVisitMs) {
    if (f.completedAt != null) return false;
    // Assessment-history synthesised rows are superseded by a newer local visit.
    if (f.id.startsWith('hist-fu-')) return false;
    final due = f.dueAt;
    if (due == null) return true;
    // Visit on/after the due date fulfils that open follow-up.
    return due > localVisitMs;
  }

  /// Find the next due date, prioritizing:
  /// 1. The earliest FUTURE due date if any exists
  /// 2. Otherwise, the most recent (least overdue) PAST due date
  /// This ensures overdue items are correctly classified into overdue/dueToday tiers.
  static int? _earliestDueMillis(
    List<FollowUpRow> follows,
    List<ImmunisationRow> imms,
    DateTime now,
  ) {
    final nowMs = now.millisecondsSinceEpoch;
    int? earliestFuture;
    int? mostRecentPast;
    
    for (final f in follows) {
      if (f.completedAt != null) continue;
      final due = f.dueAt;
      if (due == null) continue;
      if (due >= nowMs) {
        // Future or today
        if (earliestFuture == null || due < earliestFuture) {
          earliestFuture = due;
        }
      } else {
        // Past (overdue)
        if (mostRecentPast == null || due > mostRecentPast) {
          mostRecentPast = due;
        }
      }
    }
    for (final im in imms) {
      // Already administered — must not keep the patient overdue.
      if (im.givenAt != null) continue;
      final due = im.dueAt;
      if (due == null) continue;
      if (due >= nowMs) {
        if (earliestFuture == null || due < earliestFuture) {
          earliestFuture = due;
        }
      } else {
        if (mostRecentPast == null || due > mostRecentPast) {
          mostRecentPast = due;
        }
      }
    }
    
    // Prefer future dates, fall back to most recent past date
    return earliestFuture ?? mostRecentPast;
  }

  static int? _lastCompletedMillis(List<FollowUpRow> follows) {
    int? best;
    for (final f in follows) {
      final at = f.completedAt;
      if (at == null) continue;
      if (best == null || at > best) best = at;
    }
    return best;
  }

  static int? _daysSinceLastVisit(List<FollowUpRow> follows, DateTime now) {
    final last = _lastCompletedMillis(follows);
    if (last == null) return null;
    return now.difference(DateTime.fromMillisecondsSinceEpoch(last)).inDays;
  }

}
