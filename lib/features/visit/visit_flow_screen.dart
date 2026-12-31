/// Unified 3-step visit flow — spec §3.1 (`Apon Sushashthya V1`).
///
/// One [VisitFlowScreen] owns step state; the SK never leaves this route
/// while the visit is in progress. Hosted via the route
/// `/patients/visit/:visitId/flow`.
///
/// Steps (driven by [_VisitFlowState._step]):
///   0 → Step 1: symptom check (AI Scribe) — wraps [SymptomPickerScreen]
///   1 → Step 2: vitals + full form — wraps [VisitFormScreen]. Programme
///       resolution happens here too, but only via the rule-based
///       PathwayEngine result from Step 1 — the AI-confirmation screen
///       (`ProgrammeSelectionScreen`) is built but intentionally disabled;
///       see [_Step2ProgrammesThenFormState.build].
///   2 → Step 3: AI recommendation — folded into [_Step3AiReco] here
///
/// Engineering Design Standards:
///   - Single-responsibility step widgets, composed by the wrapper.
///   - No business logic inside the wrapper widget — it owns nav state only.
///   - All copy from [VisitFlowStrings] / [VisitCompleteStrings].
library;

import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/locale_provider.dart';
import '../../core/api/scribe_api_service.dart';
import '../../core/auth/user_hierarchy_service.dart';
import '../../core/db/app_database.dart';
import '../../core/db/audio_sample_dao.dart';
import '../../core/db/encounter_dao.dart';
import '../../core/clinical/assessment_thresholds.dart';
import '../../core/clinical/other_services_referral.dart';
import '../../core/clinical/referral_evaluator.dart';
import '../../core/config/app_config.dart';
import '../../core/constants/app_strings.dart';
import '../../core/sync/sync_connectivity_service.dart';
import '../../core/telemetry/share_telemetry.dart';
import '../../core/telemetry/telemetry_service.dart';
import '../../core/telemetry/telemetry_event.dart';
import '../../core/telemetry/visit_content_dao.dart';
import '../../core/telemetry/visit_content_entry.dart';
import '../../core/telemetry/visit_content_service.dart';
import '../../core/i18n/app_locale.dart';
import '../../core/preferences/ai_feature_toggles_notifier.dart';
import '../../core/preferences/scribe_audio_settings_notifier.dart';
import 'models/anc_assessment.dart';
import '../../core/db/health_facility_dao.dart';
import '../../core/db/local_assessment_dao.dart';
import 'assessment_repository.dart';
import '../../core/db/member_dao.dart';
import '../../core/db/patient_dao.dart';
import '../../core/db/patient_programmes_dao.dart';
import '../../core/db/pregnancy_snapshot_dao.dart';
import '../../core/models/programme.dart';
import '../../core/risk/ncd_status.dart';
import '../../core/theme/app_theme.dart';
import 'naba/naba_models.dart';
import 'naba/prior_visit_mapper.dart';
import 'naba/rule_based/rule_based_naba_builder.dart';
import 'naba/rule_based/rule_based_naba_input.dart';
import 'naba/naba_repository.dart';
import 'naba/guideline_visual_selector.dart';
import 'naba/naba_analytics.dart';
import 'naba/naba_effective.dart';
import 'naba/naba_plan_source.dart';
import 'naba/offline/offline_banner_suffix.dart';
import 'naba/widgets/guideline_visual_strip.dart';
import 'pathway/pathway_engine.dart';
import 'rating/counselling_rating_block.dart';
import 'rating/counselling_rating_gate.dart';
import 'rating/counselling_vote.dart';
import '../dashboard/mission_dashboard_repository.dart';
import '../patient/followup_call_service.dart';
import '../patient/referral_narrative.dart';
import '../scribe/scribe_controller.dart';
import '../teleconsult/teleconsult_consent_screen.dart' show TeleconsultConsentDecision;
import '../scribe/scribe_permission_service.dart';
import '../worklist/worklist_repository.dart';
import 'forms/childhood_visit.dart';
import 'forms/visit_summary_details.dart';
import 'forms/rmnch_referral_facility.dart';
import 'forms/vitals_trend.dart';
import 'immunisation/epi_visit_summary.dart';
import 'immunisation/immunisation_timeline_screen.dart';
import 'triage/symptom_picker_screen.dart';
import 'visit_flow_header.dart';
import 'visit_form_screen.dart';
import '../../core/analytics/analytics.dart';
import '../../core/analytics/analytics_events.dart';
import '../../core/analytics/visit_analytics.dart';

/// Single-route 3-step visit flow wrapper.
class VisitFlowScreen extends StatefulWidget {
  const VisitFlowScreen({
    super.key,
    required this.visitId,
    required this.patientId,
    this.memberId,
    this.householdId,
    this.villageId,
    this.householdMemberLocalId,
    this.patientAge,
    this.patientName,
    this.patientGender,
    this.gestationalWeeks,
    this.isPostpartum = false,
    this.postpartumWeeks,
    this.origin,
    this.debugInitialStep,
    this.debugConfirmedProgrammes,
    this.debugNabaReferralAssessments,
  });

  final String visitId;
  final String patientId;
  final String? memberId;
  final String? householdId;
  final String? villageId;
  final int? householdMemberLocalId;
  final int? patientAge;
  final String? patientName;
  final String? patientGender;
  final int? gestationalWeeks;
  final bool isPostpartum;
  final int? postpartumWeeks;
  final String? origin;

  /// Test-only hook: starts the wrapper at the given step so widget tests
  /// can exercise the progress header / Step 3 body without building Steps
  /// 1 and 2 (which require the full Provider chain of DAOs).
  @visibleForTesting
  final int? debugInitialStep;

  /// Test-only hook: the programmes Steps 1-2 would have confirmed, so a
  /// widget test that starts at Step 3 builds its NABA request for them.
  @visibleForTesting
  final Set<Programme>? debugConfirmedProgrammes;

  /// Test-only hook: the per-assessment NABA inputs Step 2 would have built
  /// (for example a PW profile's LMP), for a test that starts at Step 3.
  @visibleForTesting
  final List<NabaReferralAssessment>? debugNabaReferralAssessments;

  @override
  State<VisitFlowScreen> createState() => _VisitFlowState();
}

class _VisitFlowState extends State<VisitFlowScreen> {
  /// Total number of steps in the flow. Single source of truth for the
  /// progress header + clamps + bounds checks. Step 2 is a composite host
  /// — it renders the AI programme recommendation first, then the screening
  /// form — so the SK still sees three top-level progress dots.
  static const int _totalSteps = 3;

  /// Resolved householdMemberLocalId — caller-supplied wins; falls back to
  /// parsing memberId as int (works when server issues numeric member IDs
  /// like "823260"). Android uses this numeric ID as `referenceId` in the
  /// offline-sync payload.
  int get _householdMemberLocalId =>
      widget.householdMemberLocalId ??
      int.tryParse(widget.memberId ?? '') ??
      0;

  /// Current step index — 0..2.
  late int _step = widget.debugInitialStep?.clamp(0, _totalSteps - 1) ?? 0;

  /// Patient name resolved from constructor or, as a fallback, looked up
  /// from the local DB via [PatientDao]. The constructor value wins —
  /// the lookup only fires when the caller did not supply a name.
  late String? _patientName = widget.patientName;
  late int? _patientAge = widget.patientAge;
  String? _patientDob;

  /// Same "constructor wins, DB fills the gap" pattern as [_patientDob] --
  /// required by Shukhee's `find_or_create_shukhee_patient` (alongside name
  /// and DOB) to auto-create a patient record for a contact number it
  /// hasn't seen before. Without this fallback, a caller that didn't pass a
  /// gender silently breaks that patient's first teleconsult booking.
  late String? _patientGender = widget.patientGender;

  /// Postpartum status — seeded from constructor; DB lookup can upgrade
  /// false → true (see [_loadPostpartumFromDb]).
  late bool _isPostpartum = widget.isPostpartum;

  /// Gestational weeks resolved from the pregnancy snapshot when the caller
  /// did not supply it via the constructor.  The snapshot lookup always runs
  /// in [initState] so that Step 3's gestational-age card always has data.
  int? _resolvedGestationalWeeks;

  /// Raw LMP epoch-ms from the snapshot — used by [_GestationalAgeCard] so it
  /// can display the actual recorded date rather than a back-calculated one.
  int? _resolvedLmpMs;

  /// Raw EDD epoch-ms from the snapshot.
  int? _resolvedEddMs;

  /// Returns the best available gestational week count: constructor value
  /// first, then snapshot-resolved value.
  int? get _effectiveGestationalWeeks =>
      widget.gestationalWeeks ?? _resolvedGestationalWeeks;

  /// ANC or PNC visit number for the header badge (1-based). Null until loaded.
  int? _visitNumber;

  /// Live Step 2 signal from [UnifiedFormScreen] — LMP under 6 weeks hides
  /// ANC sections and the header's ANC visit badge until eligible.
  bool _step2AncSuppressed = false;

  /// Programmes Step 2 did not save (LMP under 6 weeks). Step 3 summarises,
  /// recommends and schedules only what was saved.
  Set<Programme> _withheldProgrammes = const {};

  Set<Programme> get _savedProgrammes =>
      _confirmedProgrammes.difference(_withheldProgrammes);

  /// After immunization on a combined Child Health + Vaccination visit, show
  /// the childhood visit form next (immunization timeline itself is unchanged).
  final bool _childhoodFormAfterVaccination = false;

  /// Vaccination step finished on a visit that also has Communicable
  /// Diseases: its form opens next, before Step 3.
  bool _vaccinationDoneForOtherServices = false;

  /// Local `patients.id` for [widget.patientId]. Household routes often pass
  /// `members.patient_id` (server id); pregnancy snapshot + programmes are
  /// keyed by the member PK. Cached after the first [PatientDao.byAnyId].
  String? _canonicalPatientId;

  /// Resolves the route id onto the local patient PK used by snapshot /
  /// programmes tables.
  Future<String> _localPatientId() async {
    if (_canonicalPatientId != null) return _canonicalPatientId!;
    try {
      final p =
          await context.read<PatientDao>().byAnyId(widget.patientId);
      _canonicalPatientId = p?.id ?? widget.patientId;
    } catch (e) {
      debugPrint('[VisitFlow] local patient id resolve failed: $e');
      _canonicalPatientId = widget.patientId;
    }
    return _canonicalPatientId!;
  }

  /// Header name → member details. Opens the member by its local id with
  /// its stored patient id, as the Members list does, so the page knows it
  /// is this member and offers Edit (LEAP-325). Home starts a visit with the
  /// local id; the bare route id alone would hide Edit for a member that has
  /// a patient id. Falls back to the route id when the member isn't found.
  Future<void> _openPatientDetails() async {
    // The patients row is keyed by the member's local id, or by its server
    // patient id when it has one: try the unambiguous patient id first.
    final patientKey = await _localPatientId();
    if (!mounted) return;
    final members = context.read<MemberDao>();
    HouseholdMemberEntity? member;
    try {
      member = await members.getByPatientId(patientKey) ??
          await members.getById(patientKey);
    } catch (e) {
      debugPrint('[VisitFlow] member lookup for details failed: $e');
    }
    if (!mounted) return;
    if (member == null) {
      await context.push('/patients/${widget.patientId}');
    } else {
      await context.push('/patients/${member.id}', extra: {
        'id': member.id,
        'patientId': member.patientId,
      });
    }
    // The SK may have edited the member there (LEAP-305): show what's saved.
    await _reloadPatientHeader();
  }

  /// Replaces the header's name, age, DOB and gender with the saved patient.
  /// [_loadPatientNameFromDb] only fills in what the route didn't pass, so
  /// on its own it would keep a name the SK has since edited.
  Future<void> _reloadPatientHeader() async {
    try {
      final p = await context.read<PatientDao>().byAnyId(widget.patientId);
      if (!mounted || p == null) return;
      setState(() {
        _patientName = p.name ?? _patientName;
        _patientAge = p.age ?? _patientAge;
        _patientDob = p.dob ?? _patientDob;
        _patientGender = p.gender ?? _patientGender;
      });
    } catch (e) {
      debugPrint('[VisitFlow] patient header reload failed: $e');
    }
  }

  /// Writes a still-[SyncStatus.pending] draft row into `encounters` keyed by
  /// [widget.visitId] -- the same client-minted UUID Shukhee is given as
  /// `encounter_id` at teleconsult booking time, and that
  /// `TeleconsultPrescriptionDao` keys its own row by (see
  /// `TeleconsultScreen._savePrescriptionToVisit`).
  ///
  /// Without this row, `EncounterDao.findPendingDraftId` (used by
  /// `OfflineSyncService`'s assessment-history sync to reconcile a
  /// server-assigned encounter id back onto the original client id) has
  /// nothing to match against. The first sync then writes `encounters.id` as
  /// the server's own encounter id instead, and any join keyed on the
  /// original visit id -- `TeleconsultHistorySection`'s
  /// `EncounterDao.idsForPatient` -> `CallLogHistoryDao.getForEncounters` --
  /// silently stops matching from that point on: a Shukhee call/prescription
  /// shows fine right after the call, then disappears from the patient
  /// timeline the next time the visit's assessment syncs (e.g. on the next
  /// login), because `EncounterDao.upsertMany`'s only other caller
  /// (`OfflineSyncService`) never had a pending row to reconcile onto.
  ///
  /// Fired once the programme is confirmed (Step 1 -> Step 2 advance) since
  /// that's the earliest point the real [Programme] is known -- matches the
  /// value `OfflineSyncService.findPendingDraftId` compares against.
  Future<void> _recordPendingEncounter(Programme programme) async {
    if (widget.patientId.isEmpty) return;
    try {
      await context.read<EncounterDao>().upsert(EncounterRow(
            id: widget.visitId,
            patientId: widget.patientId,
            programme: programme.name,
            startedAt: DateTime.now().millisecondsSinceEpoch,
            status: EncounterStatus.draft,
            syncStatus: SyncStatus.pending,
          ));
    } catch (e) {
      debugPrint('[VisitFlow] pending encounter write failed: $e');
    }
  }

  // ── Mandatory counselling rating (LEAP-242) ─────────────────────────────
  final _ratingBlock = CounsellingRatingBlock();

  /// Read when the flow opens, before this visit saves anything.
  late final Future<bool?> _hadVisitToday;

  /// Whether a way out may go on: no rating is owed, or the SK gave one in
  /// the sheet this opens.
  Future<bool> _passRating() async {
    final target = _ratingBlock.target;
    if (!_ratingBlock.blocked || target == null) return true;
    return castCounsellingVote(
      context,
      block: _ratingBlock,
      target: target,
      required: true,
    );
  }

  @override
  void initState() {
    super.initState();
    debugPrint('[_VisitFlowState] initState');
    _hadVisitToday = context.read<CounsellingRatingGate>().hadVisitToday(
      widget.patientId,
    );
    _startGaVisit();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Mint the per-visit telemetry correlator once so visit-content (Step 3),
      // value-audit and visit_completed all share the same visitUuid.
      context.read<TelemetryService>().ensureVisitUuid(widget.visitId);
      // Always load — even when patientName is supplied we still need DOB + age
      // for the smart age label (months for infants). ??-guards inside prevent
      // overwriting values already provided by the caller.
      if (widget.patientId.isNotEmpty) {
        _loadPatientNameFromDb();
      }
      if (!_isPostpartum && widget.patientId.isNotEmpty) {
        _loadPostpartumFromDb();
      }
      // Always load snapshot regardless of whether gestationalWeeks was
      // passed via navigation — ensures the card shows on all entry paths.
      if (widget.patientId.isNotEmpty) {
        _loadPregnancySnapshotFromDb();
      }
      if (widget.patientId.isNotEmpty) {
        _loadVisitNumber();
      }
    });
  }

  Future<void> _loadVisitNumber({Set<Programme>? programmes}) async {
    final progs = programmes ?? const <Programme>{};
    final isAnc = progs.contains(Programme.anc);
    final isPnc = progs.contains(Programme.pnc);
    final isChildhood = progs.contains(Programme.imci);
    if (!isAnc && !isPnc && !isChildhood) return;
    try {
      // Resolved before the first await so the async gaps below never touch
      // a BuildContext.
      final assessments = context.read<AssessmentRepository>();
      final snapshots = context.read<PregnancySnapshotDao>();
      final localId = await _localPatientId();
      final int next;
      if (isChildhood && !isAnc && !isPnc) {
        next =
            await assessments.priorChildhoodVisitCount(widget.patientId) + 1;
      } else if (isAnc) {
        // Spice: next = pregnancyDetail.ancVisitNo + 1 (null/0 → 1).
        next = await snapshots.nextAncVisitNo(
          localId,
          memberId: widget.memberId,
        );
      } else {
        // Spice: next = pregnancyDetail.pncVisitNo + 1 (null/0 → 1).
        next = await snapshots.nextPncVisitNo(
          localId,
          memberId: widget.memberId,
        );
      }
      if (mounted) setState(() => _visitNumber = next);
    } catch (e) {
      debugPrint('[VisitFlow] visit number load failed: $e');
    }
  }

  @override
  void dispose() {
    _gaLifecycle?.dispose();
    // Any way out other than Step 3 Done (leave dialog, back, navigating
    // away) ends the GA visit as abandoned; a no-op after Done.
    _gaVisit?.abandon();
    _step1Scribe?.dispose();
    _ratingBlock.dispose();
    super.dispose();
  }

  // ── GA visit (LEAP-152) — separate from the in-house telemetry ──────────
  GaVisit? _gaVisit;
  AppLifecycleListener? _gaLifecycle;

  void _startGaVisit() {
    // LEAP-155: GA's visit_id is the telemetry visitUuid, the id the AI calls
    // carry as visitUuid, so reports can join the two per visit.
    String? visitUuid;
    try {
      visitUuid =
          context.read<TelemetryService>().ensureVisitUuid(widget.visitId);
    } on ProviderNotFoundException {
      // No telemetry above this screen: GA still tracks the visit under a
      // random id, which simply joins to nothing.
    }
    final visit = _gaVisit = GaVisit.start(widget.visitId, visitId: visitUuid);
    _gaLifecycle = AppLifecycleListener(
      onHide: () => visit.pause(GaVisitPause.background),
      onShow: () => visit.resume(GaVisitPause.background),
    );
    unawaited(() async {
      var online = false;
      try {
        final results = await Connectivity().checkConnectivity();
        online = results.any((r) => r != ConnectivityResult.none);
      } on Object catch (e) {
        debugPrint('[Analytics] visit_started: connectivity check failed: $e');
      }
      visit.announceStart(online: online);
    }());
  }

  /// Keeps the GA visit's step in line with [_step]; called from build, a
  /// no-op when the step has not changed.
  void _syncGaVisitStep() {
    final visit = _gaVisit;
    if (visit == null) return;
    if (_confirmedProgrammes.isNotEmpty) {
      visit.setProgrammes(_confirmedProgrammes.map((p) => p.name));
    }
    visit.enterStep(_step + 1);
  }

  Future<void> _loadPatientNameFromDb() async {
    debugPrint('[_VisitFlowState] _loadPatientNameFromDb');
    try {
      final dao = context.read<PatientDao>();
      final p = await dao.byAnyId(widget.patientId);
      if (!mounted || p == null) return;
      _canonicalPatientId ??= p.id;
      setState(() {
        _patientName = _patientName ?? p.name;
        _patientAge = _patientAge ?? p.age;
        _patientDob = _patientDob ?? p.dob;
        _patientGender = _patientGender ?? p.gender;
      });
    } catch (e) {
      debugPrint('[VisitFlow] patient lookup failed: $e');
    }
  }

  Future<void> _loadPostpartumFromDb() async {
    debugPrint('[_VisitFlowState] _loadPostpartumFromDb');
    try {
      final dao = context.read<PregnancySnapshotDao>();
      final localId = await _localPatientId();
      final all = await dao.getAll();
      final facts = all[localId] ?? all[widget.patientId];
      if (!mounted || facts == null) return;
      if (facts.isPostpartumWindow) {
        setState(() {
          _isPostpartum = true;
        });
      }
    } catch (e) {
      debugPrint('[VisitFlow] postpartum lookup failed: $e');
    }
  }

  Future<void> _loadPregnancySnapshotFromDb() async {
    debugPrint('[_VisitFlowState] _loadPregnancySnapshotFromDb');
    try {
      final dao = context.read<PregnancySnapshotDao>();
      final localId = await _localPatientId();
      // Prefer the local member PK (snapshot rows live there); keep the
      // memberId fallback for older sync keys.
      var snap = await dao.byPatientOrMember(
        localId,
        memberId: widget.memberId,
      );
      if (!mounted || snap == null) return;

      DateTime? lmp;
      DateTime? edd;
      if (snap.lmpDate != null) {
        lmp = DateTime.fromMillisecondsSinceEpoch(snap.lmpDate!);
      }
      if (snap.eddDate != null) {
        edd = DateTime.fromMillisecondsSinceEpoch(snap.eddDate!);
        // Derive LMP from EDD if not directly stored.
        lmp ??= edd.subtract(const Duration(days: 280));
      } else if (lmp != null) {
        edd = lmp.add(const Duration(days: 280));
      }

      final weeks =
          lmp != null ? DateTime.now().difference(lmp).inDays ~/ 7 : null;

      // Always set LMP/EDD when present — even if weeks compute to 0
      // (very early pregnancy); the Step 2 GA card needs the dates.
      setState(() {
        _resolvedGestationalWeeks = weeks != null && weeks >= 0 ? weeks : null;
        _resolvedLmpMs = lmp?.millisecondsSinceEpoch;
        _resolvedEddMs = edd?.millisecondsSinceEpoch;
      });
    } catch (e) {
      debugPrint('[VisitFlow] pregnancy snapshot lookup failed: $e');
    }
  }

  /// Pathways activated in Step 1 (rule engine), passed through to Step 3 if
  /// the SK accepts the AI's programme set verbatim. Kept for back-compat
  /// with the existing form composer.
  List<ActivatedPathway> _pathways = const <ActivatedPathway>[];

  /// Symptoms the SK confirmed in Step 1. Used to build the Step 2
  /// programme-recommendation request payload.
  Set<String> _confirmedSymptoms = const <String>{};

  /// Subset of [_confirmedSymptoms] that were pre-selected by the AI Scribe.
  Set<String> _aiPickedSymptoms = const <String>{};

  /// Sickness duration the SK picked in Step 1 ('1', '2-3', '4+').
  String? _sicknessDuration;

  /// Free-text "other symptoms" the SK typed in Step 1.
  String? _otherSymptoms;

  /// Programmes the SK confirmed in Step 2 — drives Step 3 form composition.
  late Set<Programme> _confirmedProgrammes =
      widget.debugConfirmedProgrammes ?? const <Programme>{};

  /// Programmes the patient is already enrolled in, resolved once from Step
  /// 1's `PatientContext` (see `SymptomPickerScreen.onEnrolledProgrammesResolved`)
  /// instead of a second DB read in Step 2 — used only for section ordering.
  Set<Programme> _enrolledProgrammes = const <Programme>{};

  /// True once Step 1's service grid reported an explicit selection (adult
  /// visits). Prevents the empty-set fallback from resurrecting pathway NCD
  /// after the SK deselected every programme.
  bool _programmesExplicitlyChosen = false;

  /// True once the vaccination sub-step has completed in a combined child
  /// visit (Vaccination + Child Health). While false, step 1 shows the
  /// immunisation timeline; once set, step 1 shows the IMCI assessment form.

  /// True when the SK confirmed a delivery visit in Step 1. Gates whether
  /// the pregnancyOutcome form sections are included in Step 2.
  bool _isDeliveryVisit = false;

  /// Live programmes from Step 1 service card selection — drives header badge
  /// before the SK advances. Updated on every card toggle via [onProgrammesLive].
  Set<Programme> _step1LiveProgrammes = {};

  /// Set when Step 3 completes — handed to Step 4 for the recommendation card.
  late Programme _primaryProgramme =
      widget.debugConfirmedProgrammes?.firstOrNull ?? Programme.unknown;
  bool _referralRecommended = false;
  List<String> _referredReasons = const [];
  List<String> _pwRiskFactors = const [];
  late List<NabaReferralAssessment> _nabaReferralAssessments =
      widget.debugNabaReferralAssessments ?? const [];
  String? _referralFacility;

  /// Vaccine-aware summary from Step 2's vaccination timeline, when this
  /// visit included one — feeds Step 3's EPI-specific recommendation content.
  EpiVisitSummary? _epiVisitSummary;

  /// AI Scribe controller for step 0 (symptom picker). Owned here so the
  /// controller — and any in-progress or completed transcript — survives
  /// step transitions instead of being discarded when the step-0 widget is
  /// replaced in the widget tree.
  ScribeController? _step1Scribe;

  /// Compact age for the visit header: `4m` under 24 months, else years.
  /// Falls back to DOB when age-in-years is null (common for infants).
  String? get _ageDisplay {
    final dob = _patientDob;
    if (dob != null && dob.isNotEmpty) {
      try {
        final birth = DateTime.parse(dob);
        final months = ChildhoodVisit.ageInMonths(birth);
        if (months < 24) {
          if (months < 1) {
            final days = DateTime.now()
                .difference(DateTime(birth.year, birth.month, birth.day))
                .inDays;
            if (days < 1) return '<1d';
            return '${days}d';
          }
          return '${months}m';
        }
        return '${months ~/ 12}';
      } catch (_) {}
    }
    final age = _patientAge;
    if (age == null) return null;
    if (age < 2) return '<2y';
    return '$age';
  }

  /// Whole months from DOB (Spice childhood visit age bands). Falls back to
  /// years×12 when DOB is missing.
  int? get _ageInMonths {
    final dob = _patientDob;
    if (dob != null && dob.isNotEmpty) {
      try {
        return ChildhoodVisit.ageInMonths(DateTime.parse(dob));
      } catch (_) {}
    }
    if (_patientAge != null) return _patientAge! * 12;
    return null;
  }

  /// True when the patient is a young child (RMNCH `childhoodVisit`, < 25
  /// months — see `PatientContext.isYoungChild`) or confirmed programmes
  /// contain EPI/IMCI. Age-based detection handles the no-symptoms case (no
  /// pathways activated → _confirmedProgrammes empty) so the vaccination
  /// path still fires for children who have no complaints on this visit.
  ///
  /// Communicable Diseases without Vaccination / Child Health uses the
  /// general form, as it does at every other age.
  bool get _isChildVisit {
    if (_confirmedProgrammes.any(
      (p) => p == Programme.epi || p == Programme.imci,
    )) {
      return true;
    }
    if (_confirmedProgrammes.contains(Programme.otherServices)) return false;
    // Calendar-aware months, not patientAge*12, so this stays precise at
    // the 25-month boundary even when only years-of-age is on record.
    return _ageInMonths != null && _ageInMonths! < 25;
  }

  /// Programme for the navy header — prefer SK-confirmed / form programmes
  /// over pathway ranking so Step 2 title matches the form (e.g. NCD vs ANC).
  Programme get _headerPrimaryProgramme {
    if (_primaryProgramme != Programme.unknown &&
        (_confirmedProgrammes.isEmpty ||
            _confirmedProgrammes.contains(_primaryProgramme))) {
      return _primaryProgramme;
    }
    if (_confirmedProgrammes.isNotEmpty) {
      return _confirmedProgrammes.first;
    }
    if (_pathways.isNotEmpty) return _pathways.first.programme;
    return _primaryProgramme;
  }

  List<String> _headerActiveFormTypes() {
    if (_step == 0) {
      return _step1LiveProgrammes.map((p) => p.name).toList();
    }
    // Step 3 shows only what Step 2 saved (no too-early PW / ANC).
    final programmes = _step >= 2 ? _savedProgrammes : _confirmedProgrammes;
    final tags = programmes.map((p) => p.name).toList();
    if (_step == 1 && _step2AncSuppressed) {
      return tags.where((t) => t != 'anc').toList();
    }
    return tags;
  }

  int? _headerVisitNumber() {
    if (_step == 1 && _step2AncSuppressed) return null;
    return _step3VisitNumber;
  }

  /// The ANC visit number is not shown for an ANC visit that was not saved.
  int? get _step3VisitNumber =>
      _withheldProgrammes.contains(Programme.anc) ? null : _visitNumber;

  void _onStep2AncSuppressedChanged(bool suppressed) {
    if (_step2AncSuppressed == suppressed) return;
    setState(() => _step2AncSuppressed = suppressed);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_step == 1) {
          setState(() => _step = 0);
        } else {
          await _exitFlow();
        }
      },
      child: Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
        body: AnnotatedRegion<SystemUiOverlayStyle>(
          value: VisitFlowHeader.statusBarStyle,
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                VisitFlowHeader(
                  step: _step,
                  showBackButton: _step < 2,
                  patientId: widget.patientId,
                  onPatientTap: () async {
                    if (!await _passRating() || !context.mounted) return;
                    await _openPatientDetails();
                  },
                  patientName: _patientName,
                  ageDisplay: _ageDisplay,
                  householdId: widget.householdId,
                  patientGender: _patientGender,
                  visitNumber: _headerVisitNumber(),
                  primaryProgramme: _headerPrimaryProgramme,
                  activeFormTypes: _headerActiveFormTypes(),
                  onBack: () {
                    if (_step == 1) {
                      setState(() => _step = 0);
                    } else {
                      _exitFlow();
                    }
                  },
                ),
                Expanded(child: _buildStepBody()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Shows the discard-confirmation dialog and, on confirm, navigates back
  /// to the home tab. Single home for context-after-await guards so the
  /// lint rule for `use_build_context_synchronously` lives in one place.
  Future<void> _exitFlow() async {
    if (!await _passRating() || !mounted) return;
    final ok = await _confirmExit();
    if (!mounted || ok != true) return;
    // The message can arrive while the dialog is open.
    if (!await _passRating() || !mounted) return;
    context.go('/home');
  }

  /// GA screen_view for the current visit step (LEAP-152). Safe to call on
  /// every build — [Analytics.screen] ignores back-to-back repeats.
  void _trackStepScreen() {
    final String name;
    switch (_step) {
      case 0:
        name = AnalyticsScreen.visitStep1;
      case 1:
        if (_isChildVisit) {
          name = AnalyticsScreen.visitStep2Form('child');
        } else if (_confirmedProgrammes.isEmpty) {
          name = AnalyticsScreen.visitStep2Programmes;
        } else {
          final programmes = _confirmedProgrammes.map((p) => p.name).toList()
            ..sort();
          name = AnalyticsScreen.visitStep2Form(programmes.join('_'));
        }
      default:
        name = AnalyticsScreen.visitStep3;
    }
    Analytics.screen(name);
  }

  /// Last step state the GA step tracking ran for (step + programmes).
  String? _gaTrackedStepKey;

  /// Runs the GA step tracking after this frame, and only when the step or
  /// its programmes changed, so no analytics side effect happens inside
  /// build().
  void _scheduleGaStepTracking() {
    final key = '$_step|$_isChildVisit|'
        '${(_confirmedProgrammes.map((p) => p.name).toList()..sort()).join(',')}';
    if (key == _gaTrackedStepKey) return;
    _gaTrackedStepKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _trackStepScreen();
      _syncGaVisitStep();
    });
  }

  Widget _buildStepBody() {
    _scheduleGaStepTracking();
    switch (_step) {
      case 0:
        if (_step1Scribe == null) {
          _step1Scribe = ScribeController(
            api: context.read<ScribeApiService>(),
            permissionService: ScribePermissionService(),
            audioSettings: context.read<ScribeAudioSettingsNotifier>(),
          );
          _step1Scribe!
              .setHierarchyService(context.read<UserHierarchyService>());
          _step1Scribe!
              .setSampleDao(AudioSampleDao(context.read<AppDatabase>()));
        }
        return _Step1Symptoms(
          key: ValueKey('flow-step1-${widget.visitId}'),
          encounterId: widget.visitId,
          patientId: widget.patientId,
          memberId: widget.memberId,
          householdId: widget.householdId,
          patientAge: widget.patientAge,
          patientName: widget.patientName,
          patientGender: _patientGender,
          origin: widget.origin,
          scribeController: _step1Scribe!,
          onSymptomsConfirmed: (symptoms, duration, other, aiPicked) {
            // Captured before onAdvance fires (see SymptomPickerScreen).
            _confirmedSymptoms = symptoms;
            _aiPickedSymptoms = aiPicked;
            _sicknessDuration = duration;
            _otherSymptoms = other;
          },
          // Inline service selector fires this before onAdvance — use it to
          // override the pathway-derived set with the SK's explicit selection.
          onProgrammesSelected: (programmes) {
            _confirmedProgrammes = programmes;
            _programmesExplicitlyChosen = true;
          },
          onEnrolledProgrammesResolved: (enrolled) {
            _enrolledProgrammes = enrolled;
          },
          onDeliverySelected: (isDelivery) {
            debugPrint('[DeliveryGate] onDeliverySelected: $isDelivery → _isDeliveryVisit=$isDelivery');
            _isDeliveryVisit = isDelivery;
          },
          onProgrammesLive: (programmes) {
            setState(() => _step1LiveProgrammes = programmes);
          },
          onAdvance: (pathways) {
            _pathways = pathways;
            // Fall back to pathway-derived set only when the service selector
            // was not shown (child visits — under-5 skips the grid).
            if (!_programmesExplicitlyChosen &&
                _confirmedProgrammes.isEmpty) {
              _confirmedProgrammes =
                  pathways.map((p) => p.programme).toSet();
            }
            if (_visitNumber == null) {
              _loadVisitNumber(programmes: _confirmedProgrammes);
            }
            setState(() {
              _step = 1;
              _vaccinationDoneForOtherServices = false;
              _step2AncSuppressed = false;
              _withheldProgrammes = const {};
            });
          },
        );
      case 1:
        // Under-5 / EPI / Child Health routing.
        // Immunization timeline is unchanged; Childhood Visit (pncChild form)
        // is separate from the prototype ChildAssessmentSection.
        if (_isChildVisit) {
          final hasImci = _confirmedProgrammes.contains(Programme.imci);
          final hasEpi = _confirmedProgrammes.contains(Programme.epi);
          final hasOtherServices =
              _confirmedProgrammes.contains(Programme.otherServices);

          Widget childhoodForm() {
            return _Step2VitalsForm(
              key: ValueKey('flow-step2-childhood-${widget.visitId}'),
              visitId: widget.visitId,
              patientId: widget.patientId,
              memberId: widget.memberId,
              householdId: widget.householdId,
              villageId: widget.villageId,
              householdMemberLocalId: _householdMemberLocalId,
              patientAge: widget.patientAge,
              ageInMonths: _ageInMonths,
              pathwayNames: [
                'imci',
                if (hasOtherServices) Programme.otherServices.name,
              ],
              confirmedSymptoms: _confirmedSymptoms.toList(),
              aiPickedSymptoms: _aiPickedSymptoms,
              enrolledProgrammes: const {},
              onAdvance: (prog, referred, reasons, facility, pwRisks,
                  nabaAssessments, _) {
                setState(() {
                  _primaryProgramme = Programme.imci;
                  _referralRecommended = referred || _referralRecommended;
                  // Keep EPI overdue reasons when childhood adds its own.
                  _referredReasons = {
                    ..._referredReasons,
                    ...reasons,
                  }.toList();
                  _referralFacility = facility;
                  _pwRiskFactors = pwRisks;
                  // Merge childhood assessments with any CHILD_IMMUNIZATION
                  // already stamped from the vaccination step.
                  final epiAssessments = _nabaReferralAssessments
                      .where((a) => a.assessmentType == 'CHILD_IMMUNIZATION')
                      .toList();
                  _nabaReferralAssessments = [
                    ...epiAssessments,
                    ...nabaAssessments.where(
                      (a) => a.assessmentType != 'CHILD_IMMUNIZATION',
                    ),
                  ];
                  _step = 2;
                });
              },
            );
          }

          // After vaccination: the Communicable Diseases form.
          if (hasEpi && hasOtherServices && _vaccinationDoneForOtherServices) {
            return _Step2VitalsForm(
              key: ValueKey('flow-step2-other-services-${widget.visitId}'),
              visitId: widget.visitId,
              patientId: widget.patientId,
              memberId: widget.memberId,
              householdId: widget.householdId,
              villageId: widget.villageId,
              householdMemberLocalId: _householdMemberLocalId,
              patientAge: widget.patientAge,
              ageInMonths: _ageInMonths,
              pathwayNames: [Programme.otherServices.name],
              confirmedSymptoms: _confirmedSymptoms.toList(),
              aiPickedSymptoms: _aiPickedSymptoms,
              enrolledProgrammes: const {},
              onAdvance: (prog, referred, reasons, facility, pwRisks,
                  nabaAssessments, _) {
                setState(() {
                  // Keep the vaccination result; add this form's.
                  _referralRecommended = referred || _referralRecommended;
                  _referredReasons = {
                    ..._referredReasons,
                    ...reasons,
                  }.toList();
                  _referralFacility = facility ?? _referralFacility;
                  _nabaReferralAssessments = [
                    ..._nabaReferralAssessments,
                    ...nabaAssessments.where(
                      (a) => a.assessmentType != 'CHILD_IMMUNIZATION',
                    ),
                  ];
                  _step = 2;
                });
              },
            );
          }

          // Child Health only → childhood visit form (skip immunization).
          if (hasImci && !hasEpi) {
            return childhoodForm();
          }

          // Combined visit: immunization first, then childhood form.
          if (hasImci && _childhoodFormAfterVaccination) {
            return childhoodForm();
          }

          return _Step2Vaccination(
            key: ValueKey('flow-step2-vacc-${widget.visitId}'),
            patientId: widget.patientId,
            patientName: widget.patientName,
            // Header already resolved DOB via byAnyId — seed so EPI schedule
            // still builds if Step 2's own lookup races or misses.
            seedDob: _patientDob,
            encounterId: widget.visitId,
            memberId: widget.memberId,
            householdMemberLocalId: _householdMemberLocalId,
            showChildAssessment: hasImci,
            onAdvance: (summary) {
              setState(() {
                _epiVisitSummary = summary;
                _primaryProgramme = hasImci ? Programme.imci : Programme.epi;
                // Vaccination-only clears confirmedProgrammes in Step 1; re-seed
                // EPI (and IMCI when selected) so naba/generate activeProgrammes
                // is not empty.
                _confirmedProgrammes = {
                  ..._confirmedProgrammes,
                  Programme.epi,
                  if (hasImci) Programme.imci,
                };
                _referralRecommended = summary.referralWarranted;
                _referredReasons = summary.referralWarranted
                    ? [
                        EpiVisitRecoStrings.referralReason(
                          EpiVisitRecoStrings.currentMilestone(summary),
                          EpiVisitRecoStrings.overdueNames(summary),
                        ),
                      ]
                    : const [];
                // Stamp CHILD_IMMUNIZATION for naba/generate (was missing —
                // vaccination advance never set _nabaReferralAssessments).
                _nabaReferralAssessments = [
                  ..._nabaReferralAssessments.where(
                    (a) => a.assessmentType != 'CHILD_IMMUNIZATION',
                  ),
                  NabaReferralAssessment(
                    assessmentType: 'CHILD_IMMUNIZATION',
                    referralInputs: summary.toNabaReferralInputs(),
                  ),
                ];
                // Communicable Diseases selected too: its form next.
                if (hasOtherServices) {
                  _vaccinationDoneForOtherServices = true;
                } else {
                  _step = 2;
                }
              });
            },
          );
        }
        // Step 2 is composite: AI programme recommendation → form. The
        // internal phase switch lives inside the host so the SK still sees a
        // 3-step progress header.
        return _Step2ProgrammesThenForm(
          key: ValueKey('flow-step2-${widget.visitId}'),
          visitId: widget.visitId,
          patientId: widget.patientId,
          memberId: widget.memberId,
          householdId: widget.householdId,
          villageId: widget.villageId,
          householdMemberLocalId: _householdMemberLocalId,
          patientAge: widget.patientAge,
          ageInMonths: _ageInMonths,
          patientName: widget.patientName,
          patientGender: _patientGender,
          gestationalWeeks: _effectiveGestationalWeeks,
          lmpMs: _resolvedLmpMs,
          eddMs: _resolvedEddMs,
          confirmedSymptoms: _confirmedSymptoms,
          aiPickedSymptoms: _aiPickedSymptoms,
          sicknessDuration: _sicknessDuration,
          otherSymptoms: _otherSymptoms,
          seedProgrammes: _confirmedProgrammes,
          enrolledProgrammes: _enrolledProgrammes,
          isDeliveryVisit: _isDeliveryVisit,
          origin: widget.origin,
          onAncSuppressedForEarlyLmpChanged: _onStep2AncSuppressedChanged,
          onAdvance: (programme, referral, reasons, facility, pwRisks,
              nabaAssessments, withheld) {
            debugPrint('[ReferralFacility] flow captured — facility=$facility referral=$referral');
            setState(() {
              _withheldProgrammes = withheld;
              _primaryProgramme = programme;
              _referralRecommended = referral;
              _referredReasons = reasons;
              _referralFacility = facility;
              _pwRiskFactors = pwRisks;
              // Keep EPI assessment stamped on the vaccination step when the
              // unified form rebuilds NABA inputs for other programmes.
              final epiAssessments = _nabaReferralAssessments
                  .where((a) => a.assessmentType == 'CHILD_IMMUNIZATION')
                  .toList();
              _nabaReferralAssessments = [
                ...epiAssessments,
                ...nabaAssessments.where(
                  (a) => a.assessmentType != 'CHILD_IMMUNIZATION',
                ),
              ];
              _step = 2;
            });
            _recordPendingEncounter(programme);
          },
        );
      case 2:
      default:
        return _Step3AiReco(
          key: ValueKey('flow-step3-${widget.visitId}'),
          visitId: widget.visitId,
          patientId: widget.patientId,
          // _patientName (not widget.patientName) -- it has the same value
          // as the constructor param, plus a PatientDao DB fallback (see its
          // declaration/resolution above) for callers that didn't pass a
          // name at all. This is what actually reaches Shukhee as the
          // patient's real full name (see TeleconsultScreen.patientLabel ->
          // start_consultation's patientName), so it must never silently
          // degrade to the raw patient id just because one caller forgot to
          // pass a name.
          patientLabel: _patientName ?? widget.patientId,
          patientAge: widget.patientAge,
          patientGender: _patientGender,
          patientDob: _patientDob,
          gestationalWeeks: _effectiveGestationalWeeks,
          visitNumber: _step3VisitNumber,
          lmpMs: _resolvedLmpMs,
          eddMs: _resolvedEddMs,
          confirmedSymptoms: _confirmedSymptoms,
          confirmedProgrammes: _savedProgrammes,
          // Every programme on the visit was withheld: nothing was saved,
          // so there is no visit to follow up (Spice saves nothing either).
          followUpAllowed: _withheldProgrammes.isEmpty ||
              _savedProgrammes.isNotEmpty,
          primaryProgramme: _primaryProgramme,
          referralRecommended: _referralRecommended,
          referredReasons: _referredReasons,
          pwRiskFactors: _pwRiskFactors,
          nabaReferralAssessments: _nabaReferralAssessments,
          referralFacility: _referralFacility,
          epiVisitSummary: _epiVisitSummary,
          memberId: widget.memberId,
          householdId: widget.householdId,
          origin: widget.origin ?? 'patients',
          ratingBlock: _ratingBlock,
          hadVisitToday: _hadVisitToday,
          passRating: _passRating,
        );
    }
  }

  Future<bool?> _confirmExit() {
    debugPrint('[_VisitFlowState] _confirmExit');
    return showLeaveVisitDialog(context);
  }
}

/// Shared leave-visit confirmation dialog.
/// Returns true if the user chose to leave, false/null to stay.
Future<bool?> showLeaveVisitDialog(BuildContext context) {
  return showDialog<bool>(
    context: context,
    barrierColor: Colors.black54,
    builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.h5xl, 22, AppSpacing.h5xl, AppSpacing.xxxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Danger icon disc — softens the warning while making it clear
              // this is a destructive action.
              Container(
                width: 52,
                height: 52,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.statusCritical.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.exit_to_app_rounded,
                  size: 28,
                  color: AppColors.statusCritical,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                VisitFlowStrings.discardConfirmTitle,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: AppColors.navy,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                VisitFlowStrings.discardConfirm,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 20),
              // Stack the CTAs vertically so the destructive action is
              // visually separated from the safer "Stay" path; Stay is
              // primary (filled navy) so a stray tap doesn't lose the visit.
              SizedBox(
                height: 48,
                child: FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.navy,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.field),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  child: Text(VisitFlowStrings.discardCancel),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 48,
                child: TextButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.statusCritical,
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.field),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: Text(VisitFlowStrings.discardConfirmCta),
                ),
              ),
            ],
          ),
        ),
      ),
    );
}

/// Visit flow header — single navy header that replaces every per-screen
/// AppBar inside the flow.
///
/// Layout (spec mockup):
///
///   ┌─────────────────────────────────────────────────┐
///   │ ←  Back to visits                               │
///   │                                                 │
///   │ [NB]  Nasrin Begum                              │
///   │       Age 24 · House #07                        │
///   │                                                 │
///   │ ●1. How are you?   2. {programme} form   3. Summary │
///   └─────────────────────────────────────────────────┘
///
/// Step label 2 takes the activated programme name (or "Visit" fallback)
/// so the SK sees what they are about to enter.

/// Step 1 — symptom check.
///
/// Thin host for [SymptomPickerScreen] with a parent-supplied `onAdvance`
/// callback so the picker advances the wrapper's step counter instead of
/// pushing the `/triage-result` route. Behaviour identical to the legacy
/// standalone screen otherwise.
class _Step1Symptoms extends StatelessWidget {
  const _Step1Symptoms({
    super.key,
    required this.encounterId,
    required this.patientId,
    required this.onAdvance,
    required this.onSymptomsConfirmed,
    required this.scribeController,
    this.memberId,
    this.householdId,
    this.patientAge,
    this.patientName,
    this.patientGender,
    this.origin,
    this.onProgrammesSelected,
    this.onEnrolledProgrammesResolved,
    this.onProgrammesLive,
    this.onDeliverySelected,
  });

  final String encounterId;
  final String patientId;
  final String? memberId;
  final String? householdId;
  final int? patientAge;
  final String? patientName;
  final String? patientGender;
  final String? origin;
  final ValueChanged<List<ActivatedPathway>> onAdvance;
  final void Function(
    Set<String> symptoms,
    String? sicknessDuration,
    String? otherSymptoms,
    Set<String> aiPickedSymptoms,
  ) onSymptomsConfirmed;

  /// Controller owned by [_VisitFlowState] so the AI Scribe session and
  /// transcript survive step transitions (e.g. step 0 → 1 → back to 0).
  final ScribeController scribeController;

  /// Fired just before [onAdvance] with the SK-confirmed programme set from
  /// the inline eligible-services grid. Absent for child visits (under-5).
  final ValueChanged<Set<Programme>>? onProgrammesSelected;

  /// Fired alongside [onProgrammesSelected] with the patient's enrolled
  /// programmes from Step 1's `PatientContext` — lets Step 2 order sections
  /// enrolled-first without a second DB read.
  final ValueChanged<Set<Programme>>? onEnrolledProgrammesResolved;

  /// Fired on every service card toggle — drives the Step 1 header badge live.
  final ValueChanged<Set<Programme>>? onProgrammesLive;

  /// Fired just before [onAdvance] with whether the SK confirmed a delivery visit.
  final ValueChanged<bool>? onDeliverySelected;

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<ScribeController>.value(
      value: scribeController,
      child: SymptomPickerScreen(
        encounterId: encounterId,
        patientId: patientId,
        memberId: memberId,
        householdId: householdId,
        patientAge: patientAge,
        patientName: patientName,
        patientGender: patientGender,
        origin: origin,
        onAdvance: onAdvance,
        onSymptomsConfirmed: onSymptomsConfirmed,
        onProgrammesSelected: onProgrammesSelected,
        onEnrolledProgrammesResolved: onEnrolledProgrammesResolved,
        onProgrammesLive: onProgrammesLive,
        onDeliverySelected: onDeliverySelected,
      ),
    );
  }
}

/// Step 2 — vitals + full sectioned form (single AI Scribe).
///
/// Thin host for [VisitFormScreen] in the same pattern as Step 1.
class _Step2VitalsForm extends StatelessWidget {
  const _Step2VitalsForm({
    super.key,
    required this.visitId,
    required this.patientId,
    required this.onAdvance,
    this.memberId,
    this.householdId,
    this.villageId,
    this.householdMemberLocalId,
    this.patientAge,
    this.ageInMonths,
    this.gestationalWeeks,
    this.lmpMs,
    this.eddMs,
    this.pathwayNames,
    this.triageNotes,
    this.origin,
    this.enrolledProgrammes = const {},
    this.confirmedSymptoms = const [],
    this.aiPickedSymptoms = const {},
    this.isDeliveryVisit = false,
    this.onAncSuppressedForEarlyLmpChanged,
  });

  final String visitId;
  final String patientId;
  final String? memberId;
  final String? householdId;
  final String? villageId;
  final int? householdMemberLocalId;
  final int? patientAge;
  final int? ageInMonths;
  final int? gestationalWeeks;
  final int? lmpMs;
  final int? eddMs;
  final List<String>? pathwayNames;
  final String? triageNotes;
  final String? origin;
  final bool isDeliveryVisit;
  /// Enrolled programmes from the patient record — used to order sections.
  final Set<Programme> enrolledProgrammes;
  /// Symptom codes selected in Step 1.
  final List<String> confirmedSymptoms;
  /// Subset of [confirmedSymptoms] pre-selected by AI Scribe.
  final Set<String> aiPickedSymptoms;
  final ValueChanged<bool>? onAncSuppressedForEarlyLmpChanged;
  final void Function(
    Programme primaryProgramme,
    bool referralRecommended,
    List<String> referredReasons,
    String? referralFacility,
    List<String> pwRiskFactors,
    List<NabaReferralAssessment> nabaReferralAssessments,
    Set<Programme> withheldProgrammes,
  ) onAdvance;

  @override
  Widget build(BuildContext context) {
    return VisitFormScreen(
      visitId: visitId,
      patientId: patientId,
      memberId: memberId,
      householdId: householdId,
      villageId: villageId,
      householdMemberLocalId: householdMemberLocalId,
      patientAge: patientAge,
      ageInMonths: ageInMonths,
      gestationalWeeks: gestationalWeeks,
      lmpMs: lmpMs,
      eddMs: eddMs,
      activatedPathways: pathwayNames,
      isDeliveryVisit: isDeliveryVisit,
      triageNotes: triageNotes,
      origin: origin,
      enrolledProgrammes: enrolledProgrammes,
      confirmedSymptoms: confirmedSymptoms,
      aiPickedSymptoms: aiPickedSymptoms,
      onAncSuppressedForEarlyLmpChanged: onAncSuppressedForEarlyLmpChanged,
      onAdvance: onAdvance,
    );
  }
}

/// Step 2 — vaccination step for child visits (EPI / IMCI).
///
/// Embeds [ImmunisationTimelineScreen] within the 3-step flow. When the SK
/// taps "Done → Continue Visit", [onAdvance] fires and the host advances to
/// Step 3 (AI recommendation + household followup). Standalone access to the
/// immunisation timeline (from the patient record) is unaffected.
class _Step2Vaccination extends StatefulWidget {
  const _Step2Vaccination({
    super.key,
    required this.patientId,
    required this.onAdvance,
    this.patientName,
    this.seedDob,
    this.encounterId,
    this.memberId,
    this.householdMemberLocalId,
    this.showChildAssessment = false,
  });

  final String patientId;
  final String? patientName;

  /// DOB already loaded by the visit-flow host (via [PatientDao.byAnyId]).
  final String? seedDob;
  final void Function(EpiVisitSummary summary) onAdvance;

  /// The visit encounter ID — forwarded to [ImmunisationTimelineScreen] so
  /// vaccine updates can be pushed to the backend via [ImmunisationRepository].
  final String? encounterId;
  final String? memberId;
  final int? householdMemberLocalId;

  /// Forwarded to [ImmunisationTimelineScreen] — false for vaccination-only
  /// visits so the Child Assessment section is hidden.
  final bool showChildAssessment;

  @override
  State<_Step2Vaccination> createState() => _Step2VaccinationState();
}

class _Step2VaccinationState extends State<_Step2Vaccination> {
  String? _dob;
  bool _dobLoaded = false;

  @override
  void initState() {
    super.initState();
    debugPrint('[_Step2VaccinationState] initState');
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadDob());
  }

  Future<void> _loadDob() async {
    debugPrint('[_Step2VaccinationState] _loadDob');
    try {
      final dao = context.read<PatientDao>();
      // Same resolver as the visit header — byId misses server patient_id /
      // members.id and leaves infants without a schedule.
      final patient = await dao.byAnyId(widget.patientId);
      if (!mounted) return;
      setState(() {
        _dob = patient?.dob ?? widget.seedDob;
        _dobLoaded = true;
      });
    } catch (e) {
      debugPrint('[Step2Vaccination] DOB lookup failed: $e');
      if (!mounted) return;
      setState(() {
        _dob = widget.seedDob;
        _dobLoaded = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_dobLoaded) {
      return const Center(child: CircularProgressIndicator());
    }
    return ImmunisationTimelineScreen(
      patientId: widget.patientId,
      patientName: widget.patientName,
      dob: _dob ?? widget.seedDob,
      onVisitComplete: widget.onAdvance,
      encounterId: widget.encounterId,
      memberId: widget.memberId,
      householdMemberLocalId: widget.householdMemberLocalId,
      showChildAssessment: widget.showChildAssessment,
    );
  }
}

/// Step 2 — pure renderer for the programme set Step 1 already finalized
/// via [ServiceSelectionResolver]. All business-rule gating (PW-once-only,
/// ANC-blocked-postpartum/revisit, PW-auto-add) now runs in Step 1
/// (`SymptomPickerScreen._doAdvance`) before the SK ever reaches this
/// widget — it just resolves formTypes and renders [VisitFormScreen].
/// `ProgrammeSelectionScreen` (an AI-confirmation step) exists but is not
/// wired into this flow.
class _Step2ProgrammesThenForm extends StatelessWidget {
  const _Step2ProgrammesThenForm({
    super.key,
    required this.visitId,
    required this.patientId,
    required this.confirmedSymptoms,
    required this.aiPickedSymptoms,
    required this.sicknessDuration,
    required this.otherSymptoms,
    required this.seedProgrammes,
    required this.enrolledProgrammes,
    required this.onAdvance,
    this.memberId,
    this.householdId,
    this.villageId,
    this.householdMemberLocalId,
    this.patientAge,
    this.ageInMonths,
    this.patientName,
    this.patientGender,
    this.gestationalWeeks,
    this.lmpMs,
    this.eddMs,
    this.isDeliveryVisit = false,
    this.origin,
    this.onAncSuppressedForEarlyLmpChanged,
  });

  final String visitId;
  final String patientId;
  final String? memberId;
  final String? householdId;
  final String? villageId;
  final int? householdMemberLocalId;
  final int? patientAge;
  final int? ageInMonths;
  final String? patientName;
  final String? patientGender;
  final int? gestationalWeeks;
  final int? lmpMs;
  final int? eddMs;
  final bool isDeliveryVisit;
  final Set<String> confirmedSymptoms;
  /// Subset of [confirmedSymptoms] pre-selected by the AI Scribe.
  final Set<String> aiPickedSymptoms;
  final String? sicknessDuration;
  final String? otherSymptoms;
  final ValueChanged<bool>? onAncSuppressedForEarlyLmpChanged;

  /// Final, already-vetted programme set from
  /// `SymptomPickerScreen._doAdvance` — Step 1's `ServiceSelectionResolver`
  /// output. Rendered as-is; this widget does not re-derive or re-gate it.
  final Set<Programme> seedProgrammes;

  /// Programmes the patient is already enrolled in, from Step 1's
  /// `PatientContext` — used only for section ordering (enrolled vs
  /// recommended), never to alter which programmes are active.
  final Set<Programme> enrolledProgrammes;

  final String? origin;
  final void Function(
    Programme primaryProgramme,
    bool referralRecommended,
    List<String> referredReasons,
    String? referralFacility,
    List<String> pwRiskFactors,
    List<NabaReferralAssessment> nabaReferralAssessments,
    Set<Programme> withheldProgrammes,
  ) onAdvance;

  @override
  Widget build(BuildContext context) {
    // AI programme-recommendation confirmation (ProgrammeSelectionScreen) is
    // disabled — the rule-based PathwayEngine result from Step 1 is applied
    // directly, without a separate SK confirmation screen.
    return _Step2VitalsForm(
      visitId: visitId,
      patientId: patientId,
      memberId: memberId,
      householdId: householdId,
      villageId: villageId,
      householdMemberLocalId: householdMemberLocalId,
      patientAge: patientAge,
      ageInMonths:
          ageInMonths ?? (patientAge != null ? patientAge! * 12 : null),
      gestationalWeeks: gestationalWeeks,
      lmpMs: lmpMs,
      eddMs: eddMs,
      pathwayNames: seedProgrammes
          .where((p) => p != Programme.unknown)
          .map((p) => p.name)
          .toList(),
      isDeliveryVisit: isDeliveryVisit,
      triageNotes: otherSymptoms,
      origin: origin,
      enrolledProgrammes: enrolledProgrammes,
      confirmedSymptoms: confirmedSymptoms.toList(),
      aiPickedSymptoms: aiPickedSymptoms,
      onAncSuppressedForEarlyLmpChanged: onAncSuppressedForEarlyLmpChanged,
      onAdvance: onAdvance,
    );
  }
}

/// Step 3 — AI Next Best Action care plan proposal.
///
/// Calls [NabaRepository.generate] with the visit context assembled from
/// prior steps, then renders the structured care plan (visit summary, danger
/// signs, clinical findings, next actions, counselling, referral, WhatsApp).
///
/// The response is a *proposal* — FHIR resources are written only after the
/// SK accepts (architecture.md §5.2). The Accept button triggers [_onAccepted],
/// which logs the rationale snapshot and navigates the SK home.
class _Step3AiReco extends StatefulWidget {
  const _Step3AiReco({
    super.key,
    required this.visitId,
    required this.patientId,
    required this.primaryProgramme,
    required this.referralRecommended,
    required this.referredReasons,
    required this.origin,
    required this.confirmedSymptoms,
    required this.confirmedProgrammes,
    required this.ratingBlock,
    required this.hadVisitToday,
    required this.passRating,
    this.pwRiskFactors = const [],
    this.nabaReferralAssessments = const [],
    this.followUpAllowed = true,
    this.patientLabel,
    this.patientAge,
    this.patientGender,
    this.patientDob,
    this.gestationalWeeks,
    this.visitNumber,
    this.lmpMs,
    this.eddMs,
    this.memberId,
    this.householdId,
    this.referralFacility,
    this.epiVisitSummary,
  });

  final String visitId;
  final String patientId;
  final CounsellingRatingBlock ratingBlock;
  final Future<bool?> hadVisitToday;
  final Future<bool> Function() passRating;
  final String? patientLabel;
  final int? patientAge;
  final String? patientGender;

  /// See `_TeleconsultButton.patientDob`'s doc comment -- threaded through
  /// unchanged to the teleconsult booking call.
  final String? patientDob;
  final int? gestationalWeeks;
  /// ANC/PNC visit number (1-based) — threaded through to the teleconsult
  /// screen's "ANC Visit N" header label. Null for non-ANC/PNC visits.
  final int? visitNumber;
  /// LMP epoch-ms from the snapshot — overrides back-calculation in the card.
  final int? lmpMs;
  /// EDD epoch-ms from the snapshot — overrides back-calculation in the card.
  final int? eddMs;
  final Set<String> confirmedSymptoms;
  final Set<Programme> confirmedProgrammes;
  final Programme primaryProgramme;
  final bool referralRecommended;
  final List<String> referredReasons;
  /// PWPROFILE risk labels from Step 2 (`PwRiskFactors.compute`).
  final List<String> pwRiskFactors;
  /// Per-assessment referral inputs for `naba/generate`.
  final List<NabaReferralAssessment> nabaReferralAssessments;

  /// False when Step 2 saved nothing — no follow-up is scheduled then.
  final bool followUpAllowed;
  final String? memberId;
  final String? householdId;
  final String origin;
  final String? referralFacility;

  /// Vaccine-aware summary from Step 2's vaccination timeline — null unless
  /// this visit included one. Feeds the EPI branch of the rule-based
  /// recommendation fallback (see [_Step3AiRecoState._ruleBasedNaba]).
  final EpiVisitSummary? epiVisitSummary;

  @override
  State<_Step3AiReco> createState() => _Step3AiRecoState();
}

class _Step3AiRecoState extends State<_Step3AiReco>
    with SingleTickerProviderStateMixin {
  late Future<NabaResponse> _future;
  late AnimationController _shimmer;
  bool _accepted = false;
  String? _patientPhone;
  List<_HouseholdMember>? _householdMembers;
  NabaVitalSnapshot? _loadedVitals;
  List<NabaLabResult> _loadedLabs = [];
  DateTime? _selectedFollowUpDate;

  /// Short real-data summary of a rising BP/weight/urine-protein trend across
  /// this pregnancy's visits (ANC only) — set by [_loadVitalsAndLabs]. Null
  /// when not an ANC visit or when [VitalsTrendAnalyzer] doesn't find a
  /// qualifying trend (needs 2 prior visits + today). This exact string is
  /// what gets appended to the teleconsult booking `reason` AND shown in the
  /// "record shared with Sukhee" banner — never two separately-computed
  /// copies (see `_TeleconsultButton`/`teleconsult_screen.dart`).
  String? _clinicalContextSummary;

  /// Spice ANC/PNC summary facility spinner selection (option id).
  String? _selectedRmnchFacilityId;

  /// Communicable Diseases facility the SK picked (an English facility key,
  /// as Spice); null until picked. Required on Accept when referred.
  String? _selectedOsFacility;
  bool _osFacilityError = false;

  /// NCD Community Clinic PHU sites from offline `health_facilities`.
  List<HealthFacilityRow> _ncdFacilities = const [];
  String? _selectedNcdSiteId;

  // Save & Go Home / Skip — go to home always land on the home tab,
  // regardless of which screen launched the visit.
  String get _returnPath => '/home';

  @override
  void initState() {
    super.initState();
    debugPrint('[_Step3AiRecoState] initState');
    _future = _fetchNaba();
    // On its own: the plan, Save and the exits never wait for it.
    unawaited(_resolveRatingDue());
    _shimmer = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
    _loadPatientPhone();
    _loadHouseholdMembers();
    _loadNcdFacilities();
    // NOT started here. This runs in the same breath as _fetchNaba() above,
    // so the clock used to include the whole AI round-trip — the SK was
    // watching a shimmer, not reading a recommendation, and the reported
    // reading time ran several seconds long on every visit. It starts when
    // the recommendation is actually on screen; see _buildResult.
  }

  Future<void> _resolveRatingDue() async {
    final gate = context.read<CounsellingRatingGate>();
    final hadVisitToday = await widget.hadVisitToday;
    final due = await gate.isDue(
      widget.visitId,
      patientId: widget.patientId,
      hadVisitToday: hadVisitToday,
    );
    if (!mounted) return;
    widget.ratingBlock.setDue(due);
  }

  /// Whether the CDSS view clock has been started for this screen.
  ///
  /// One start per visit: the recommendation is rendered by a FutureBuilder
  /// that rebuilds on any parent rebuild, and re-recording would keep pushing
  /// the start time forward until the measured reading time collapsed.
  bool _summaryStartRecorded = false;

  Future<void> _recordSummaryStarted() async {
    if (!AppConfig.visitContentTelemetryEnabled || !mounted) return;
    try {
      await context.read<VisitContentService>().recordSummaryStarted(
            visitUuid: context
                .read<TelemetryService>()
                .ensureVisitUuid(widget.visitId),
            patientId: widget.patientId,
          );
    } on Object catch (e) {
      debugPrint('[VisitContent] summary start not recorded: $e');
    }
  }

  Future<void> _loadNcdFacilities() async {
    try {
      final rows = await context.read<HealthFacilityDao>().nearestFacilities();
      if (!mounted) return;
      HealthFacilityRow? pick;
      for (final r in rows) {
        if (r.isDefault && (r.fhirId?.isNotEmpty ?? false)) {
          pick = r;
          break;
        }
      }
      pick ??= rows.cast<HealthFacilityRow?>().firstWhere(
            (r) => r!.fhirId?.isNotEmpty ?? false,
            orElse: () => null,
          );
      setState(() {
        _ncdFacilities = rows;
        _selectedNcdSiteId = pick?.fhirId ?? _selectedNcdSiteId;
      });
    } on Object catch (e) {
      debugPrint('[_Step3AiRecoState] load NCD facilities failed: $e');
    }
  }

  Future<void> _loadPatientPhone() async {
    debugPrint('[_Step3AiRecoState] _loadPatientPhone');
    // widget.patientId isn't reliably one single kind of id -- "Start Visit"/
    // household chips pass whichever id they have on hand (members.id,
    // members.patient_id, members.fhir_id), the exact same ambiguity
    // PatientDao.byAnyId already exists to resolve for name/dob/gender.
    // getByPatientId alone (a single exact `patient_id` match) silently
    // returns null, and thus never fills the phone field, whenever
    // widget.patientId happens to be one of the other id kinds instead.
    final memberDao = context.read<MemberDao>();
    final member = await memberDao.getByPatientId(widget.patientId) ??
        await memberDao.getById(widget.patientId) ??
        await memberDao.getByFhirId(widget.patientId);
    final phone = member?.phone;
    debugPrint(
      '[_Step3AiRecoState] _loadPatientPhone: patientId=${widget.patientId} '
      'memberFound=${member != null} phone=${phone ?? "(none)"}',
    );
    if (mounted && phone != null && phone.isNotEmpty) {
      setState(() => _patientPhone = phone);
    }
  }

  Future<void> _loadHouseholdMembers() async {
    debugPrint('[_Step3AiRecoState] _loadHouseholdMembers');
    String? hid = widget.householdId;

    // patients.household_id is sparsely populated; members.household_id is
    // always written by sync — try that first as fallback.
    if ((hid == null || hid.isEmpty) && mounted) {
      try {
        final patient =
            await context.read<PatientDao>().byAnyId(widget.patientId);
        hid = patient?.householdId;
      } on Object catch (_) {}
    }
    if ((hid == null || hid.isEmpty) && mounted) {
      try {
        final member =
            await context.read<MemberDao>().getByPatientId(widget.patientId);
        hid = member?.householdId;
      } on Object catch (_) {}
    }
    if (hid == null || hid.isEmpty || !mounted) return;

    final memberDao = context.read<MemberDao>();
    final progDao = context.read<PatientProgrammesDao>();

    // members table is the authoritative household membership source; querying
    // patients table for household_id misses members whose patient row wasn't
    // synced with household_id set.
    final entities = await memberDao.getByHouseholdId(hid);
    final active = entities.where((m) => m.isActive).toList();
    final ids = active
        .map((m) => m.patientId)
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toList();
    final progMap = await progDao.programmesForMany(ids);

    if (!mounted) return;
    final members = active.map((m) {
      final pid = m.patientId ?? '';
      if (pid.isEmpty) return null;
      final progs = progMap[pid] ?? {};
      final primary = progs.isNotEmpty ? progs.first : Programme.unknown;
      return _HouseholdMember(
        patientId: pid,
        name: m.name ?? '—',
        primaryProgramme: primary,
        isCurrentPatient: pid == widget.patientId,
      );
    }).whereType<_HouseholdMember>().toList()
      ..sort((a, b) {
        if (a.isCurrentPatient) return -1;
        if (b.isCurrentPatient) return 1;
        return 0;
      });

    setState(() => _householdMembers = members);
  }

  @override
  void dispose() {
    _shimmer.dispose();
    debugPrint('[_Step3AiRecoState] dispose');
    super.dispose();
  }

  /// GA `ai_summary_generated` around the recommendation fetch (LEAP-152).
  Future<NabaResponse> _fetchNaba() async {
    final visitId = GaVisit.idFor(widget.visitId);
    final started = DateTime.now().millisecondsSinceEpoch;
    try {
      final plan = await _resolveNabaPlan();
      final naba = _completedNaba(plan);
      Analytics.event(AnalyticsEvent.aiSummaryGenerated, {
        AnalyticsParam.visitId: visitId,
        AnalyticsParam.result: nabaSummaryResult(
          naba,
          offlineError: plan.offlineError,
        ),
        AnalyticsParam.generationMs:
            DateTime.now().millisecondsSinceEpoch - started,
        AnalyticsParam.packAgeDays: ?offlinePackAgeDays(naba, DateTime.now()),
      });
      return naba;
    } on Object catch (e) {
      Analytics.event(AnalyticsEvent.aiSummaryGenerated, {
        AnalyticsParam.visitId: visitId,
        AnalyticsParam.result: AnalyticsValue.failed,
        AnalyticsParam.failureReason: Analytics.failureReason(e),
        AnalyticsParam.generationMs:
            DateTime.now().millisecondsSinceEpoch - started,
      });
      rethrow;
    }
  }

  /// The visit's gestational weeks as the NABA request resolves them: the
  /// screen's own value, then the ANC assessment, the PW profile's LMP, and the
  /// snapshot LMP. The template and the offline plan use the same value.
  int? _nabaGestationalWeeks([List<NabaReferralAssessment>? assessments]) =>
      resolveNabaGestationalWeeks(
        visitGestationalWeeks: widget.gestationalWeeks,
        lmpMs: widget.lmpMs,
        assessments: assessments ?? widget.nabaReferralAssessments,
      );

  /// The request sent to the AI service, and the one the offline plan is
  /// composed from, so both sources see exactly the same visit.
  NabaRequest _buildNabaRequest(
    String visitUuid,
    List<NabaPriorVisit> priorVisits,
  ) {
    final programmes = <String>[
      for (final p in widget.confirmedProgrammes)
        if (p != Programme.unknown) p.wireTag,
    ];
    // Vaccination-only used to leave confirmedProgrammes empty; also cover
    // any path where primary/summary says EPI but the set was not re-seeded.
    if ((widget.primaryProgramme == Programme.epi ||
            widget.epiVisitSummary != null) &&
        !programmes.contains(Programme.epi.wireTag)) {
      programmes.add(Programme.epi.wireTag);
    }

    // Ensure CHILD_IMMUNIZATION assessment is present when we have an EPI
    // summary (e.g. Step 3 rebuilt without re-running vaccination advance).
    var assessments = widget.nabaReferralAssessments;
    final epi = widget.epiVisitSummary;
    if (epi != null &&
        !assessments.any((a) => a.assessmentType == 'CHILD_IMMUNIZATION')) {
      assessments = [
        ...assessments,
        NabaReferralAssessment(
          assessmentType: 'CHILD_IMMUNIZATION',
          referralInputs: epi.toNabaReferralInputs(),
        ),
      ];
    }

    final gestationalWeeks = _nabaGestationalWeeks(assessments);
    final isPregnant = resolveNabaIsPregnant(programmes);

    return NabaRequest(
      requestId: widget.visitId,
      patientId: widget.patientId,
      visitUuid: visitUuid,
      // Same contract as briefing (symptom_picker_screen) and the assistant:
      // drives the backend's output-language instruction.
      appLanguage: AppLocale.isBangla ? 'bn' : 'en',
      visitType: 'routine',
      ageYears: widget.patientAge,
      sex: widget.patientGender,
      activeProgrammes: programmes,
      gestationalWeeks: gestationalWeeks,
      isPregnant: isPregnant ? true : null,
      manuallySelectedSymptoms: widget.confirmedSymptoms.toList(),
      currentVitals: _loadedVitals,
      labResults: _loadedLabs,
      // Oldest-first: the backend slices the TAIL of this list, so a
      // newest-first list would deliver the three oldest visits instead.
      priorVisits: priorVisits,
      assessments: assessments,
      // Same clinical copy the Step 3 referral card shows offline / as fallback.
      isReferred: widget.referralRecommended,
      referredReasons: widget.referredReasons,
      referralReason: widget.referralRecommended
          ? _offlineReferralReasonText()
          : null,
    );
  }

  Future<NabaPlan> _resolveNabaPlan() async {
    debugPrint('[_Step3AiRecoState] _resolveNabaPlan');
    final planSource = context.read<NabaPlanSource>(); // read before any await
    final toggles =
        context.read<AiFeatureTogglesNotifier>().toggles; // ditto
    final visitUuid =
        context.read<TelemetryService>().ensureVisitUuid(widget.visitId);
    final assessmentRepo = context.read<AssessmentRepository>(); // ditto
    await _loadVitalsAndLabs();
    final priorVisits = await _loadPriorVisits(assessmentRepo);
    final req = _buildNabaRequest(visitUuid, priorVisits);
    // Every Step 3 AI surface off: no network call (saves the SK's data).
    final allToggleOff = !toggles.step3SummaryEnabled &&
        !toggles.step3ReferralAlertEnabled &&
        !toggles.step3WhatsAppEnabled;
    return planSource.resolve(
      req,
      allToggleOff: allToggleOff,
      ruleBased: _ruleBasedBuilder,
    );
  }

  /// The plan's response, backfilled where an online answer is sparse.
  NabaResponse _completedNaba(NabaPlan plan) {
    final ai = plan.response;
    // The offline and template plans arrive complete: nothing to backfill.
    if (plan.origin != NabaPlanOrigin.online) return ai;
    // Backfill empty fields from rule-based fallback so the UI always
    // has counselling and follow-up content even when AI data is sparse.
    if (ai.counselling.isEmpty || ai.followUp.isEmpty) {
      final fallback = _ruleBasedNaba();
      return NabaResponse(
        requestId: ai.requestId,
        modelVersion: ai.modelVersion,
        generatedAt: ai.generatedAt,
        rationale: ai.rationale,
        visitSummary: ai.visitSummary,
        clinicalFindings: ai.clinicalFindings,
        nextActions: ai.nextActions.isNotEmpty ? ai.nextActions : fallback.nextActions,
        dangerSigns: ai.dangerSigns.isNotEmpty ? ai.dangerSigns : fallback.dangerSigns,
        followUp: ai.followUp.isNotEmpty ? ai.followUp : fallback.followUp,
        counselling: ai.counselling.isNotEmpty ? ai.counselling : fallback.counselling,
        familyCounselling: ai.familyCounselling,
        medicationAdvice: ai.medicationAdvice,
        whatsappSummary: ai.whatsappSummary ?? fallback.whatsappSummary,
        doctorHandover: ai.doctorHandover,
        referralRecommendation: ai.referralRecommendation,
        contextTruncated: ai.contextTruncated,
        citations: ai.citations,
        visuals: ai.visuals,
        guidelinePacks: ai.guidelinePacks,
        trimesterChecklist: ai.trimesterChecklist,
        provisional: ai.provisional,
      );
    }
    if (ai.whatsappSummary != null) return ai;
    return NabaResponse(
      requestId: ai.requestId,
      modelVersion: ai.modelVersion,
      generatedAt: ai.generatedAt,
      rationale: ai.rationale,
      visitSummary: ai.visitSummary,
      clinicalFindings: ai.clinicalFindings,
      nextActions: ai.nextActions,
      dangerSigns: ai.dangerSigns,
      followUp: ai.followUp,
      counselling: ai.counselling,
      familyCounselling: ai.familyCounselling,
      medicationAdvice: ai.medicationAdvice,
      whatsappSummary: _ruleBasedWhatsAppMessage(),
      doctorHandover: ai.doctorHandover,
      referralRecommendation: ai.referralRecommendation,
      contextTruncated: ai.contextTruncated,
      citations: ai.citations,
      visuals: ai.visuals,
      guidelinePacks: ai.guidelinePacks,
      trimesterChecklist: ai.trimesterChecklist,
      provisional: ai.provisional,
    );
  }

  /// The patient's earlier encounters, oldest-first, at most three.
  ///
  /// Without these the backend's prompt reads the literal "No prior visit
  /// history" and the model reasons as though every patient were a first-ever
  /// contact, which makes any guideline pointer about trends, repeat readings
  /// or doses already given unsatisfiable.
  ///
  /// Three, because the server keeps `visits[-3:]`. Sending more sets
  /// `contextTruncated` on the response for no benefit, so the trimming
  /// happens here.
  ///
  /// Never throws: a visit must not fail to generate a recommendation because
  /// its history could not be read.
  Future<List<NabaPriorVisit>> _loadPriorVisits(
    AssessmentRepository assessmentRepo,
  ) async {
    try {
      final history = await assessmentRepo.visitHistory(
        widget.patientId,
        // Both ids: local rows are filed under the screen's patient id while
        // synced rows use the member key, so one alone hides half the history.
        alsoId: widget.memberId,
        // The visit in progress is already saved by the time Step 3 runs —
        // without this it arrives as the most recent "prior" visit, repeating
        // today's readings and flattening the trend.
        excludeEncounterId: widget.visitId,
        excludeVisitsOn: DateTime.now(),
      );
      final selected = history.length <= _kMaxPriorVisits
          ? history
          : history.sublist(history.length - _kMaxPriorVisits);
      // A lookup miss and a genuinely new patient both produce an empty list,
      // and both make the prompt assert the patient has no history — so say
      // which ids were tried.
      debugPrint(
        '[NABA] priorVisits: patientId ${widget.patientId}'
        '${widget.memberId != null ? ' (+member ${widget.memberId})' : ''}'
        ' → ${history.length} encounter(s), sending ${selected.length}',
      );
      return selected.map(PriorVisitMapper.from).toList(growable: false);
    } on Object catch (e) {
      debugPrint('[NABA] prior visit history unavailable: $e');
      return const [];
    }
  }

  /// Matches `_MAX_PRIOR_VISITS` in the NABA service.
  static const int _kMaxPriorVisits = 3;

  Future<void> _loadVitalsAndLabs() async {
    debugPrint('[_Step3AiRecoState] _loadVitalsAndLabs');
    try {
      // Read before the first await -- context is unsafe to read afterwards.
      final dao = context.read<LocalAssessmentDao>();
      final assessmentRepo = context.read<AssessmentRepository>();
      final assessments = await dao.getByPatientId(widget.patientId);
      if (assessments.isEmpty) return;

      final isPrimaryAnc = widget.primaryProgramme == Programme.anc ||
          widget.primaryProgramme == Programme.pnc;
      final targetType = isPrimaryAnc ? 'ANC' : 'NCD';

      LocalAssessmentEntity? target;
      for (final a in assessments.reversed) {
        if (a.assessmentType == targetType) {
          target = a;
          break;
        }
      }
      target ??= assessments.last;

      final data =
          jsonDecode(target.assessmentDetails) as Map<String, dynamic>;
      if (target.assessmentType == 'ANC') {
        _parseAncVitals(data);
        if (widget.gestationalWeeks != null) {
          await _loadClinicalContextSummary(assessmentRepo, target.assessmentDetails);
        }
      } else if (target.assessmentType == 'NCD') {
        _parseNcdVitals(data);
      }
    } catch (e) {
      debugPrint('[NABA] Assessment vitals load failed: $e');
    }
  }

  /// Populates [_clinicalContextSummary] from the same rising-trend rule
  /// engine already proven in Step 2's `_VitalsTrendCard` (2 prior ANC
  /// visits + today, `VitalsTrendAnalyzer`) — never a separately-invented
  /// summary. Requires a qualifying trend; otherwise stays null (no
  /// fabricated numbers shown).
  Future<void> _loadClinicalContextSummary(
    AssessmentRepository assessmentRepo,
    String todayAssessmentDetails,
  ) async {
    final priors = await assessmentRepo.ancVitalsHistory(widget.patientId);
    final today = AssessmentRepository.vitalsFromAncAssessmentJson(
      todayAssessmentDetails,
      date: DateTime.now(),
    );
    final result = VitalsTrendAnalyzer.analyze(priorVisits: priors, today: today);
    _clinicalContextSummary = _formatTrendSummary(result);
  }

  String? _formatTrendSummary(VitalsTrendResult result) {
    if (!result.show) return null;

    VitalMetricTrend? metric(VitalMetric m) {
      for (final row in result.metrics) {
        if (row.metric == m) return row;
      }
      return null;
    }

    String seq(List<num?> values) =>
        values.map((v) => v == null ? '-' : v.round().toString()).join('→');

    final parts = <String>[];
    final sys = metric(VitalMetric.systolic);
    final dia = metric(VitalMetric.diastolic);
    if (sys != null && dia != null) {
      final combined = [
        for (var i = 0; i < sys.values.length; i++)
          '${sys.values[i]?.round() ?? '-'}/${dia.values[i]?.round() ?? '-'}',
      ].join('→');
      parts.add('BP trend $combined');
    } else if (sys != null) {
      parts.add('Systolic BP trend ${seq(sys.values)}');
    } else if (dia != null) {
      parts.add('Diastolic BP trend ${seq(dia.values)}');
    }

    final weight = metric(VitalMetric.weight);
    if (weight != null) {
      final trail = weight.values.map((v) => v == null ? '-' : v.toStringAsFixed(1)).join('→');
      parts.add('weight trend $trail kg');
    }

    if (metric(VitalMetric.urineProtein) != null) {
      parts.add('urine protein present on a repeat check');
    }

    return parts.isEmpty ? null : parts.join(' · ');
  }

  void _parseAncVitals(Map<String, dynamic> data) {
    final phys = data['medicalHistoryPhysicalExamination']
            as Map<String, dynamic>? ??
        {};
    final poc =
        data['pointOfCareInvestigations'] as Map<String, dynamic>? ?? {};

    _loadedVitals = NabaVitalSnapshot(
      bloodPressureSystolic: phys['bloodPressureSystolic'] as int?,
      bloodPressureDiastolic: phys['bloodPressureDiastolic'] as int?,
      weight: (phys['weight'] as num?)?.toDouble(),
      bmi: (phys['bmi'] as num?)?.toDouble(),
    );

    final labs = <NabaLabResult>[];
    // 0 is "not tested" (mandatory field, no test kit): no lab result.
    final hb = measuredHemoglobin(poc['hemoglobin']);
    if (hb != null) {
      final v = hb;
      labs.add(NabaLabResult(
        name: 'Hemoglobin',
        value: v.toStringAsFixed(1),
        unit: 'g/dL',
        referenceRange: '≥11 g/dL',
        abnormal: v < 11,
      ));
    }
    final bsf = poc['bloodSugarFasting'];
    if (bsf != null) {
      final v = (bsf as num).toDouble();
      final unit = poc['bloodSugarFastingUnit'] as String? ?? 'mmol/L';
      final isMmol = unit == 'mmol/L';
      labs.add(NabaLabResult(
        name: 'Blood Glucose (Fasting)',
        value: v.toStringAsFixed(1),
        unit: unit,
        referenceRange: isMmol ? '<5.6 mmol/L' : '<100 mg/dL',
        abnormal: isMmol ? v >= 7.0 : v >= 126,
      ));
    }
    final bsr = poc['bloodSugarRandom'];
    if (bsr != null) {
      final v = (bsr as num).toDouble();
      final unit = poc['bloodSugarRandomUnit'] as String? ?? 'mmol/L';
      final isMmol = unit == 'mmol/L';
      labs.add(NabaLabResult(
        name: 'Blood Glucose (Random)',
        value: v.toStringAsFixed(1),
        unit: unit,
        referenceRange: isMmol ? '<7.8 mmol/L' : '<140 mg/dL',
        abnormal: isMmol ? v >= 11.1 : v >= 200,
      ));
    }
    _loadedLabs = labs;
  }

  void _parseNcdVitals(Map<String, dynamic> data) {
    final bp = data['bpLog'] as Map<String, dynamic>? ?? {};
    final glucose = data['glucoseLog'] as Map<String, dynamic>? ?? {};

    final avgSys = bp['avgSystolic'];
    final avgDia = bp['avgDiastolic'];

    _loadedVitals = NabaVitalSnapshot(
      bloodPressureSystolic:
          avgSys != null ? (avgSys as num).toInt() : null,
      bloodPressureDiastolic:
          avgDia != null ? (avgDia as num).toInt() : null,
      weight: (bp['weight'] as num?)?.toDouble(),
      temperature: (bp['temperature'] as num?)?.toDouble(),
      bmi: (bp['bmi'] as num?)?.toDouble(),
    );

    final labs = <NabaLabResult>[];
    final gv = glucose['glucoseValue'];
    if (gv != null) {
      final isFasting = glucose['glucoseType'] == 'fasting';
      final v = (gv as num).toDouble();
      final unit = glucose['glucoseUnit'] as String? ?? 'mmol/L';
      final isMmol = unit == 'mmol/L';
      labs.add(NabaLabResult(
        name: isFasting ? 'Blood Glucose (Fasting)' : 'Blood Glucose (Random)',
        value: v.toStringAsFixed(1),
        unit: unit,
        referenceRange: isFasting
            ? (isMmol ? '<5.6 mmol/L' : '<100 mg/dL')
            : (isMmol ? '<7.8 mmol/L' : '<140 mg/dL'),
        abnormal: isFasting
            ? (isMmol ? v >= 7.0 : v >= 126)
            : (isMmol ? v >= 11.1 : v >= 200),
      ));
    }
    final hba1cRaw = glucose['hba1c'];
    if (hba1cRaw != null) {
      final v = (hba1cRaw as num).toDouble();
      labs.add(NabaLabResult(
        name: 'HbA1c',
        value: v.toStringAsFixed(1),
        unit: '%',
        referenceRange: '<6.5%',
        abnormal: v >= 6.5,
      ));
    }
    _loadedLabs = labs;
  }

  RuleBasedNabaBuilder _ruleBasedBuilder() => RuleBasedNabaBuilder(
        RuleBasedNabaInput(
          visitId: widget.visitId,
          confirmedProgrammes: widget.confirmedProgrammes,
          primaryProgramme: widget.primaryProgramme,
          submittedAssessmentTypes: _submittedAssessmentTypes,
          gestationalWeeks: _nabaGestationalWeeks(),
          vitals: _loadedVitals,
          labs: _loadedLabs,
          epiVisitSummary: widget.epiVisitSummary,
          referralRecommended: widget.referralRecommended,
          referralReason: _offlineReferralReasonText(),
        ),
      );

  NabaResponse _ruleBasedNaba() => _ruleBasedBuilder().build();

  String _ruleBasedWhatsAppMessage() => _ruleBasedBuilder().whatsappMessage();

  /// Previously shown as a separate "HIGH RISK — Refer today" card.
  /// Removed: referral reasons are now surfaced in [_ReferralAlertCard] above.
  // ignore: unused_element
  Widget? _buildClinicalReferralCard() {
    final progs = widget.confirmedProgrammes;
    final v = _loadedVitals;

    if (progs.contains(Programme.ncd) && v != null) {
      final sys = v.bloodPressureSystolic?.toDouble();
      final dia = v.bloodPressureDiastolic?.toDouble();
      final gl = _loadedLabs.isNotEmpty ? _loadedLabs.first : null;
      final isFasting = gl?.name.contains('Fasting') ?? false;
      final glVal = double.tryParse(gl?.value ?? '');

      final hba1cLab = _loadedLabs.cast<NabaLabResult?>().firstWhere(
            (l) => l?.name == 'HbA1c',
            orElse: () => null,
          );
      final hba1cVal = hba1cLab != null ? double.tryParse(hba1cLab.value) : null;

      final result = NcdReferralEvaluator.evaluate(
        systolic: sys,
        diastolic: dia,
        fastingGlucoseMmol: isFasting ? glVal : null,
        randomGlucoseMmol: isFasting ? null : glVal,
        hba1cPercent: hba1cVal,
        symptoms: widget.confirmedSymptoms.toList(),
      );

      if (!result.isReferralRequired) return null;

      final color = Color(
        int.parse(result.hexColor.replaceFirst('#', '0xFF')),
      );
      final label = switch (result.band) {
        NcdRiskBand.red => 'HIGH RISK — Refer today',
        NcdRiskBand.orange => 'Elevated risk — Referral recommended',
        NcdRiskBand.yellowHigh => 'Moderate risk — Monitor closely',
        NcdRiskBand.yellowLow => 'Borderline — Review at next visit',
        NcdRiskBand.green => 'Controlled',
      };

      return Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          border: Border.all(color: color, width: 1.5),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Icon(Icons.circle, size: 14, color: color),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (progs.contains(Programme.anc)) {
      final sys = v?.bloodPressureSystolic;
      final dia = v?.bloodPressureDiastolic;
      final hb = _loadedLabs
          .where((l) => l.name == 'Hemoglobin')
          .map((l) => double.tryParse(l.value))
          .whereType<double>()
          .firstOrNull;

      final result = AncReferralEvaluator.evaluate(
        AncAssessment(
          gestationalWeeks: widget.gestationalWeeks,
          medicalHistoryPhysicalExamination: (sys != null || dia != null)
              ? MedicalHistoryPhysicalExamination(
                  bloodPressureSystolic: sys,
                  bloodPressureDiastolic: dia,
                )
              : null,
          pointOfCareInvestigations: hb != null
              ? PointOfCareInvestigations(hemoglobin: hb)
              : null,
        ),
      );
      if (!result.isReferralRequired) return null;

      final isEmergency = result.isEmergencyReferral;
      final conditions = isEmergency
          ? result.emergencyConditions
          : result.nonEmergencyConditions;
      final color = isEmergency ? const Color(0xFFDC2626) : const Color(0xFFF97316);

      return Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          border: Border.all(color: color, width: 1.5),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isEmergency ? 'Emergency conditions detected' : 'Referral conditions detected',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14,
                color: color,
              ),
            ),
            const SizedBox(height: 4),
            ...conditions.map((c) => Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '• $c',
                style: TextStyle(fontSize: 13, color: color),
              ),
            )),
          ],
        ),
      );
    }

    if (progs.contains(Programme.pnc) && v != null) {
      final sys = v.bloodPressureSystolic?.toDouble();
      final dia = v.bloodPressureDiastolic?.toDouble();
      final result = PncReferralEvaluator.evaluate(
        systolic: sys,
        diastolic: dia,
      );
      if (!result.isReferralRequired) return null;

      final isUrgent = result.isUrgentReferral;
      final conditions = isUrgent ? result.urgentConditions : result.nonUrgentConditions;
      final color = isUrgent ? const Color(0xFFDC2626) : const Color(0xFFF97316);

      return Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          border: Border.all(color: color, width: 1.5),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isUrgent ? 'Urgent PNC conditions' : 'PNC conditions requiring review',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14,
                color: color,
              ),
            ),
            const SizedBox(height: 4),
            ...conditions.map((c) => Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '• $c',
                style: TextStyle(fontSize: 13, color: color),
              ),
            )),
          ],
        ),
      );
    }

    return null;
  }

  void _retry() {
    final nextFuture = _fetchNaba();
    setState(() => _future = nextFuture);
  }

  /// Blends [fetched] (AI, or already rule-based if the AI call failed or
  /// was skipped) with a purely local [_ruleBasedNaba()] per Step 3 toggle,
  /// so a disabled sub-toggle substitutes local content for that specific
  /// card even when the AI response already contains a value for it. The
  /// offline guideline plan is kept as is (see [effectiveNaba]).
  NabaResponse _effectiveNaba(NabaResponse fetched) => effectiveNaba(
        fetched,
        context.read<AiFeatureTogglesNotifier>().toggles,
        _ruleBasedNaba,
      );

  Future<void> _onAccepted(NabaResponse naba) async {
    debugPrint('[_Step3AiRecoState] _onAccepted naba=$naba');
    if (_accepted) return;
    setState(() => _accepted = true);
    if (!mounted) return;
    // GA: Step 3 Done is the tap, before the slow saves below (LEAP-152).
    GaVisit.of(widget.visitId)?.complete(referred: _isUiReferred);

    unawaited(_recordSummaryCompleted(naba));

    // Prefer the SK-picked date, then the first timeline item's resolved date,
    // then a programme-aware Spice default. Null when this programme's summary
    // does not stamp nextVisitDate (e.g. childhood keeps its age-band stamp).
    // Soonest follow-up wins — same order as the Step 3 timeline UI — so the
    // stamped nextVisitDate matches the date shown next to "Follow-up".
    final isReferred = _isUiReferred;
    final followUps = _FollowUpTimeline.sortedBySoonest(
      VisitSummaryDetails.followUpItemsForSummary(
        naba.followUp,
        programmes: widget.confirmedProgrammes,
        primaryProgramme: widget.primaryProgramme,
        isReferred: isReferred,
        assessmentTypes: _submittedAssessmentTypes,
        ncdReferred: _ncdReferred,
        childNextVisit: _childNextVisit,
      ),
    );
    final followUpDate = VisitSummaryDetails.resolveStep3FollowUpDate(
      programmes: widget.confirmedProgrammes,
      primaryProgramme: widget.primaryProgramme,
      isReferred: isReferred,
      skSelected: _selectedFollowUpDate,
      firstTimelineDate: followUps.isNotEmpty
          ? _FollowUpDateRowState.resolveDate(followUps.first)
          : null,
      programmeDefault: _defaultSummaryFollowUpDate(
        widget.primaryProgramme,
        referred: isReferred,
      ),
      assessmentTypes: _submittedAssessmentTypes,
      ncdReferred: _ncdReferred,
      childNextVisit: _childNextVisit,
    );
    final scheduleFollowUp = widget.followUpAllowed &&
        VisitSummaryDetails.shouldScheduleStep3FollowUp(
      programmes: widget.confirmedProgrammes,
      primaryProgramme: widget.primaryProgramme,
      isReferred: isReferred,
      assessmentTypes: _submittedAssessmentTypes,
    );

    final assessmentRepo = context.read<AssessmentRepository>();
    final followUpSvc = context.read<FollowUpCallService>();
    final patientDao = context.read<PatientDao>();
    final worklistRepo = context.read<WorklistRepository>();
    final missionRepo = context.read<MissionDashboardRepository>();

    // Referral stamp: Step 2 clinical decision only (never NABA required).
    // Spice RMNCH summary: selected spinner option id → summary.referralFacilityType.
    // Other programmes keep the Step 2 / NCD auto type string.
    final referralFacilityType = RmnchReferralFacility.showOnStep3(
          programme: widget.primaryProgramme,
          isReferred: isReferred,
          visitProgrammes: widget.confirmedProgrammes,
        )
        ? (_selectedRmnchFacilityId ??
            RmnchReferralFacility.initialSelection(
              preferredId: widget.referralFacility,
            ))
        : widget.referralFacility;

    // Android BDNCDAssessmentSummaryFragment: Community Clinic → PHU site id.
    final referredSiteId = _showNcdFacilitySpinner(isReferred)
        ? _selectedNcdSiteId
        : null;

    // Spice updateOtherAssessmentDetails: stamp nextVisitDate /
    // referralFacilityType onto assessments[].summary before sync.
    try {
      await assessmentRepo.applyStep3Summary(
        encounterId: widget.visitId,
        nextVisitDate: followUpDate,
        isReferred: isReferred,
        referralFacilityType: referralFacilityType,
        referredSiteId: referredSiteId,
        otherServicesFacilityType: _selectedOsFacility,
      );
      // Now that summary is stamped, release the hold and push (Spice Done).
      unawaited(assessmentRepo.syncPendingAssessments().then(
        (n) => debugPrint('[Step3] syncPendingAssessments → synced $n'),
        onError: (e) => debugPrint('[Step3] syncPendingAssessments ✗ $e'),
      ));
    } catch (e) {
      debugPrint('[Step3] applyStep3Summary failed (non-blocking): $e');
    }

    // Local follow-up ticket (separate from assessment summary). Programmes
    // without a Spice summary follow-up date are excluded above.
    if (scheduleFollowUp &&
        (followUpDate != null || followUps.isNotEmpty)) {
      final scheduleDate =
          followUpDate ?? DateTime.now().add(const Duration(days: 14));
      try {
        await followUpSvc.scheduleLocal(
          patientId: widget.patientId,
          dueDate: scheduleDate,
          type: 'MEDICAL_REVIEW',
        );
        debugPrint('[Step3] follow-up scheduled: $scheduleDate');
      } catch (e) {
        debugPrint('[Step3] follow-up schedule failed (non-blocking): $e');
      }
    }

    // Summary follow-up date wins over the Step 2 fallback written at form
    // submit (kept when Step 3 is skipped). Stamp patients.next_due_at so Home
    // matches the date the SK saw on this screen.
    if (scheduleFollowUp &&
        followUpDate != null &&
        widget.patientId.isNotEmpty) {
      try {
        final local = await patientDao.byAnyId(widget.patientId);
        if (!mounted) return;
        final localId = local?.id ?? widget.patientId;
        final dueMs = DateTime(
          followUpDate.year,
          followUpDate.month,
          followUpDate.day,
        ).millisecondsSinceEpoch;
        await patientDao.patchVisitTiming(
          patientId: localId,
          // The patch writes last_visit_at too: keep it as this visit.
          lastVisitAt: DateTime.now().millisecondsSinceEpoch,
          nextDueAt: dueMs,
        );
        await worklistRepo.recomputeAllAfterSync();
        if (!mounted) return;
        missionRepo.clearCache();
        debugPrint('[Step3] next_due_at set from summary: $followUpDate');
      } catch (e) {
        debugPrint('[Step3] next_due_at update failed (non-blocking): $e');
      }
    } else if (_isChildOnlyVisit &&
        followUpDate == null &&
        widget.patientId.isNotEmpty) {
      // Past the last age band: no next visit, so Home must not keep an
      // older visit's due date (vaccination alone skips the form stamp).
      try {
        final local = await patientDao.byAnyId(widget.patientId);
        await patientDao.patchVisitTiming(
          patientId: local?.id ?? widget.patientId,
          lastVisitAt: DateTime.now().millisecondsSinceEpoch,
          clearNextDueAt: true,
        );
        await worklistRepo.recomputeAllAfterSync();
        missionRepo.clearCache();
      } catch (e) {
        debugPrint('[Step3] next_due_at clear failed (non-blocking): $e');
      }
    }

    if (!mounted) return;
    // Kick push + warm pull so PostSyncRefresher recomputes the mission queue
    // soon after landing on Home — assessment push alone does not flush it.
    context.read<SyncConnectivityService>().syncIfSessionReady();
    context.go(_returnPath);
  }

  /// Spice summary defaults when the SK never touched the date picker and the
  /// NABA response had no follow-up rows. Returns null when Spice does not
  /// stamp `nextVisitDate` for that programme on the summary screen.
  static DateTime? _defaultSummaryFollowUpDate(
    Programme programme, {
    required bool referred,
  }) {
    final days = switch (programme) {
      // AssessmentRMNCHSummaryFragment.bindAncSummary — today + 28.
      Programme.anc => 28,
      // PNC bands are days-since-delivery on the form; without that, a short
      // postpartum window matches Spice's earliest PNC follow-up band.
      Programme.pnc => 7,
      // BD NCD / Cataract summary — +5 days when referred.
      Programme.ncd || Programme.cataract when referred => 5,
      Programme.imci => 3,
      _ => null,
    };
    if (days == null) return null;
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day)
        .add(Duration(days: days));
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<NabaResponse>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return _buildLoading();
        }
        if (snap.hasError) {
          return _buildError(snap.error);
        }
        // The first frame carrying a real recommendation is when reading can
        // begin, so that is when the clock starts. Guarded because a
        // FutureBuilder rebuilds for reasons that have nothing to do with the
        // future — a parent rebuild would otherwise keep resetting the start.
        if (!_summaryStartRecorded) {
          _summaryStartRecorded = true;
          unawaited(_recordSummaryStarted());
        }
        return _buildResult(_effectiveNaba(snap.data!));
      },
    );
  }

  Widget _buildLoading() {
    return SingleChildScrollView(
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Household strip shown immediately — taps locked until AI loads.
          if (_householdMembers != null && _householdMembers!.length > 1) ...[
            _HouseholdMemberStrip(
              members: _householdMembers!,
              onTapMember: null,
            ),
            const SizedBox(height: 20),
          ],
          // AI loading indicator + skeleton cards.
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.h8xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedBuilder(
                    animation: _shimmer,
                    builder: (context, unused) => Container(
                      width: 80,
                      height: 80,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color.lerp(
                          AppColors.aiSurfaceStart,
                          AppColors.aiSurfaceEnd,
                          _shimmer.value,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.aiPurple.withValues(
                                alpha: 0.15 + 0.1 * _shimmer.value),
                            blurRadius: 20,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.auto_awesome_rounded,
                        size: 38,
                        color: AppColors.aiPurple,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    NabaStrings.loadingTitle,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: AppColors.textPrimary,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    NabaStrings.loadingSubtitle,
                    style: TextStyle(
                      fontSize: 13,
                      color: AppColors.textMuted,
                      height: 1.5,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 36),
                  AnimatedBuilder(
                    animation: _shimmer,
                    builder: (context, unused) {
                      final shimmerColor = Color.lerp(
                        AppColors.border,
                        AppColors.progressTrack,
                        _shimmer.value,
                      )!;
                      return Column(
                        children: [
                          _SkeletonCard(color: shimmerColor, height: 72),
                          const SizedBox(height: 10),
                          _SkeletonCard(color: shimmerColor, height: 56),
                          const SizedBox(height: 10),
                          _SkeletonCard(color: shimmerColor, height: 64),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(Object? error) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.h8xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: const BoxDecoration(
                color: AppColors.statusCriticalSurface,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.cloud_off_rounded,
                size: 36,
                color: AppColors.statusCritical,
              ),
            ),
            const SizedBox(height: 20),
            Text(
              NabaStrings.errorTitle,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 17,
                color: AppColors.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              NabaStrings.errorSubtitle,
              style: TextStyle(
                fontSize: 13,
                color: AppColors.textMuted,
                height: 1.5,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 28),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _retry,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(NabaStrings.retryButton),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.navy,
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: () => context.go(_returnPath),
              child: Text(NabaStrings.skipButton),
            ),
          ],
        ),
      ),
    );
  }

  /// Android BDNCD summary: show PHU spinner when referred to Community Clinic.
  bool _showNcdFacilitySpinner(bool isReferred) {
    if (!isReferred) return false;
    final isNcd = widget.primaryProgramme == Programme.ncd ||
        widget.confirmedProgrammes.contains(Programme.ncd);
    if (!isNcd) return false;
    return widget.referralFacility == NcdStatus.facilityCommunityClinic;
  }

  bool get _isPwVisit =>
      widget.primaryProgramme == Programme.pw ||
      widget.confirmedProgrammes.contains(Programme.pw);

  /// Referred is Step 2 UI only (`lastIsReferred`). NABA never turns the
  /// red card on — including PW, where online `required` used to override.
  bool get _isUiReferred => widget.referralRecommended;

  /// NCD's own referral, not the visit's (Spice NCD summary +5 days).
  bool get _ncdReferred => widget.nabaReferralAssessments
      .any((a) => a.assessmentType == 'NCD' && a.referred);

  /// Communicable Diseases result, re-run on the answers Step 2 passed on
  /// (null when the visit has no such service).
  OtherServicesReferralResult? get _otherServicesResult {
    final a = widget.nabaReferralAssessments
        .where((a) => a.assessmentType == 'OTHER_SERVICES')
        .firstOrNull;
    if (a == null) return null;
    return OtherServicesReferral.evaluate(
      a.referralInputs,
      notReferredLabel: OtherServicesStrings.notReferred,
    );
  }

  /// Banner reasons: Communicable Diseases' per-answer reasons give way to
  /// its referral message (Spice's summary banner); the visit and its
  /// history keep every answer.
  List<String> get _bannerReasons {
    final os = _otherServicesResult;
    if (os == null || !os.referred) return widget.referredReasons;
    final answers = os.reasons.toSet();
    return [
      ...widget.referredReasons.where((r) => !answers.contains(r)),
      if (os.message == OtherServicesMessage.referTb)
        OtherServicesStrings.referTb
      else
        OtherServicesStrings.referredFurther,
    ];
  }

  /// Spice blocks Done until a referred visit has a facility.
  bool get _osFacilityMissing =>
      (_otherServicesResult?.referred ?? false) &&
      (_selectedOsFacility == null || _selectedOsFacility!.isEmpty);

  List<String> get _submittedAssessmentTypes => widget.nabaReferralAssessments
      .map((a) => a.assessmentType)
      .toList(growable: false);

  bool get _isChildOnlyVisit => VisitSummaryDetails.isChildOnlyVisit(
        assessmentTypes: _submittedAssessmentTypes,
      );

  /// Spice's age-band next visit for a child health / vaccination visit.
  DateTime? get _childNextVisit {
    final dob = widget.patientDob;
    return VisitSummaryDetails.childNextVisitDate(
      dob == null ? null : DateTime.tryParse(dob),
    );
  }

  bool _isNabaOffline(NabaResponse naba) => naba.isOffline;

  /// Offline / missing NABA reason → Step 2 [PwRiskFactors] labels.
  String _mobilePwRiskBody() => widget.pwRiskFactors
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .map(MissionDashboardStrings.pwRiskFactorDisplay)
      .join(', ');

  /// PW card body: mobile reasons offline; `referral_recommendation.reason`
  /// online. Empty NABA reason falls back to the mobile list so the card
  /// never blanks.
  String _pwSummaryBody(NabaResponse naba) {
    final mobile = _mobilePwRiskBody();
    if (_isNabaOffline(naba)) return mobile;
    final nabaReason = naba.referralRecommendation?.reason?.trim();
    if (nabaReason != null && nabaReason.isNotEmpty) return nabaReason;
    return mobile;
  }

  bool _showPwSummaryFor(NabaResponse naba) =>
      _isPwVisit && _pwSummaryBody(naba).isNotEmpty;

  /// GA (LEAP-152) `referral_facility_changed`: which programme's picker and
  /// whether the SK kept the app's pre-selection. The facility is never sent.
  void _gaFacilityChanged({
    required Programme programme,
    required bool isDefault,
  }) {
    Analytics.event(AnalyticsEvent.referralFacilityChanged, {
      AnalyticsParam.visitId: GaVisit.currentId,
      AnalyticsParam.programme: programme.name,
      AnalyticsParam.isDefault: isDefault,
    });
  }

  Programme _rmnchReferralProgramme() {
    if (widget.confirmedProgrammes.contains(Programme.anc)) {
      return Programme.anc;
    }
    if (widget.confirmedProgrammes.contains(Programme.pnc)) {
      return Programme.pnc;
    }
    if (widget.primaryProgramme == Programme.anc ||
        widget.primaryProgramme == Programme.pnc) {
      return widget.primaryProgramme;
    }
    return Programme.anc;
  }

  /// Offline Step 3 referral-card body from Step 2 `referredReasons`.
  ///
  /// Per programme (when clinically referred):
  /// - ANC: `High risk pregnant woman` / `Gaps in ANC` (+ ` - ANC Visit N`)
  /// - PNC: `High risk mother` / `Gaps in PNC` (+ ` - PNC Visit N`)
  /// - NCD: `Symptoms`, `High BP`, `High BG` (any subset)
  /// - Childhood: `Childhood Visit Signs` (+ ` - Childhood Visit N`)
  /// - EPI manual refer: facility label; overdue: [EpiVisitRecoStrings.referralReason]
  /// - PW / TB / Eye / FP / Pregnancy outcome: no Step 2 referral card
  String _offlineReferralReasonText({EpiVisitSummary? epi}) {
    if (widget.referredReasons.isNotEmpty) {
      return widget.referredReasons.join('\n');
    }
    final summary = epi ?? widget.epiVisitSummary;
    if (summary != null && summary.overdueCount > 0) {
      return EpiVisitRecoStrings.referralReason(
        EpiVisitRecoStrings.currentMilestone(summary),
        EpiVisitRecoStrings.overdueNames(summary),
      );
    }
    return VisitFlowStrings.referralRecommendedFallback;
  }

  Future<void> _recordSummaryCompleted(NabaResponse naba) async {
    if (!AppConfig.visitContentTelemetryEnabled || !mounted) return;
    try {
      final effective = _effectiveNaba(naba);
      await context.read<VisitContentService>().recordSummaryCompleted(
            visitUuid: context
                .read<TelemetryService>()
                .ensureVisitUuid(widget.visitId),
            patientId: widget.patientId,
            whatsappSummary: effective.whatsappSummary,
            referralRecommendation: _referralCardReason(effective),
          );
    } on Object catch (e) {
      debugPrint('[VisitContent] summary complete not recorded: $e');
    }
  }

  /// Online → NABA `referral_recommendation.reason`; offline → Step 2 reasons.
  /// [compact] is the on-screen banner: Communicable Diseases' answers give
  /// way to its referral message there ([_bannerReasons]); telemetry keeps
  /// every reason.
  String _referralCardReason(NabaResponse naba, {bool compact = false}) {
    final clinical = widget.referredReasons.isNotEmpty
        ? (compact
            ? _bannerReasons.join('\n')
            : widget.referredReasons.join('\n'))
        : null;
    final isOffline = naba.isOffline;
    if (isOffline) {
      return clinical ??
          naba.referralRecommendation?.reason ??
          _offlineReferralReasonText();
    }
    final nabaReason = naba.referralRecommendation?.reason?.trim();
    if (nabaReason != null && nabaReason.isNotEmpty) return nabaReason;
    return clinical ?? VisitFlowStrings.referralRecommendedFallback;
  }

  Widget _buildResult(NabaResponse naba) {
    // Referral card + facility pickers: Step 2 clinical referral only.
    // Online NABA may rewrite the reason text; it does not flip Referred.
    final referral = _isUiReferred;
    final showRmnchFacility = RmnchReferralFacility.showOnStep3(
      programme: widget.primaryProgramme,
      isReferred: referral,
      visitProgrammes: widget.confirmedProgrammes,
    );
    final rmnchFacilityId = showRmnchFacility
        ? (_selectedRmnchFacilityId ??
            RmnchReferralFacility.initialSelection(
              preferredId: widget.referralFacility,
            ))
        : null;
    final showNcdFacility = _showNcdFacilitySpinner(referral);
    final ncdSites = _ncdFacilities
        .where((f) => f.fhirId != null && f.fhirId!.isNotEmpty)
        .toList();
    String? ncdSiteId;
    if (showNcdFacility) {
      ncdSiteId = _selectedNcdSiteId;
      if (ncdSiteId == null ||
          !ncdSites.any((f) => f.fhirId == ncdSiteId)) {
        final def = ncdSites.where((f) => f.isDefault).firstOrNull;
        ncdSiteId = def?.fhirId ?? ncdSites.firstOrNull?.fhirId;
      }
    }
    final showRmnchPicker = showRmnchFacility && rmnchFacilityId != null;
    final showNcdPicker =
        showNcdFacility && ncdSites.isNotEmpty && ncdSiteId != null;
    final disambiguateReferralLabels =
        (showRmnchPicker ? 1 : 0) + (showNcdPicker ? 1 : 0) > 1;
    return SingleChildScrollView(
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.only(bottom: 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 1. Referral banner — edge-to-edge, flush top ────────────
          // Shown only when Step 2 referred. Online copy from NABA reason;
          // offline copy from Step 2 referredReasons. PW uses Risk Factors.
          if (referral) ...[
            _ReferralAlertCard(
              reason: _referralCardReason(naba, compact: true),
              urgency: naba.referralRecommendation?.urgency ?? 'Today',
            ),
            Container(height: 1.5, color: const Color(0xFFFECACA)),
          ],

          // ── PW risk factors — heading always "Risk Factors Identified".
          // Offline body = mobile PwRiskFactors; online = NABA reason.
          if (_showPwSummaryFor(naba)) ...[
            _PwProfileSummaryBlock(body: _pwSummaryBody(naba)),
            Container(height: 1.5, color: const Color(0xFFFECACA)),
          ],

          // Inner content has horizontal padding
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
          // ── Offline notice — naba.modelVersion tags whether this is a real
          // ── AI response or a plan built on the device when the AI service
          // ── couldn't be used: the guideline plan, or the basic template.
          if (naba.isOffline) ...[
            _OfflineFallbackBanner(suffix: offlineBannerSuffix(naba)),
            const SizedBox(height: 12),
          ],
          // ── Household member strip ──────────────────────────────────
          if (_householdMembers != null && _householdMembers!.length > 1) ...[
            _HouseholdMemberStrip(
              members: _householdMembers!,
              onTapMember: (patientId) async {
                if (!await widget.passRating() || !mounted) return;
                // GA (LEAP-152): another household member opened from Step 3.
                final members = _householdMembers!;
                final i = members.indexWhere((m) => m.patientId == patientId);
                Analytics.event(AnalyticsEvent.patientTapped, {
                  AnalyticsParam.visitId: GaVisit.currentId,
                  AnalyticsParam.source: AnalyticsValue.visitStep3,
                  AnalyticsParam.position: i < 0 ? null : i + 1,
                  AnalyticsParam.programme:
                      i < 0 ? null : members[i].primaryProgramme.name,
                });
                context.push('/patients/$patientId');
              },
            ),
            const SizedBox(height: 12),
          ],

          // ── Guideline pictures (NABA `visuals`) — up to 3, captioned;
          // ── tap opens the picture full-size. Takes no space when none load.
          GuidelineVisualStrip(
            visuals: GuidelineVisualSelector.select(
              naba,
              bangla: AppLocale.isBangla,
              seed: widget.visitId,
            ),
          ),

          // ── 3. AI Counselling Guide (WhatsApp preview) ──────────────
          if (naba.whatsappSummary?.trim().isNotEmpty ?? false) ...[
            _AiCounsellingCard(
              key: widget.ratingBlock.messageKey,
              ratingBlock: widget.ratingBlock,
              programme: widget.primaryProgramme,
              text: naba.whatsappSummary!,
              patientLabel: widget.patientLabel,
              patientPhone: _patientPhone,
              patientId: widget.patientId,
              visitUuid: context
                  .read<TelemetryService>()
                  .ensureVisitUuid(widget.visitId),
            ),
            const SizedBox(height: 12),
          ],

          // ── 5. Follow-up timeline ──────────────────────────────────
          ...() {
            final followUpItems = VisitSummaryDetails.followUpItemsForSummary(
              naba.followUp,
              programmes: widget.confirmedProgrammes,
              primaryProgramme: widget.primaryProgramme,
              isReferred: _isUiReferred,
              assessmentTypes: _submittedAssessmentTypes,
              ncdReferred: _ncdReferred,
              childNextVisit: _childNextVisit,
            );
            if (followUpItems.isEmpty) return <Widget>[];
            return [
              _FollowUpTimeline(
                items: followUpItems,
                programme: widget.primaryProgramme,
                // Child visit: the age-band date is final, as in Spice.
                onDateChanged: _isChildOnlyVisit
                    ? null
                    : (d) => setState(() => _selectedFollowUpDate = d),
              ),
              const SizedBox(height: 16),
            ];
          }(),

          // Spice AssessmentRMNCHSummaryFragment: facility after follow-up date.
          if (showRmnchPicker) ...[
            _RmnchReferralFacilityPicker(
              label: VisitFlowStrings.referralFacilityLabelFor(
                programme: _rmnchReferralProgramme(),
                disambiguate: disambiguateReferralLabels,
              ),
              selectedId: rmnchFacilityId,
              onChanged: (id) {
                if (id == rmnchFacilityId) return; // same choice re-picked
                _gaFacilityChanged(
                  programme: _rmnchReferralProgramme(),
                  isDefault: id ==
                      RmnchReferralFacility.initialSelection(
                        preferredId: widget.referralFacility,
                      ),
                );
                setState(() => _selectedRmnchFacilityId = id);
              },
            ),
            const SizedBox(height: 16),
          ],

          // Android BDNCDAssessmentSummaryFragment PHU site spinner.
          if (showNcdPicker) ...[
            _NcdReferralFacilityPicker(
              label: VisitFlowStrings.referralFacilityLabelFor(
                programme: Programme.ncd,
                disambiguate: disambiguateReferralLabels,
              ),
              facilities: ncdSites,
              selectedFhirId: ncdSiteId,
              onChanged: (id) {
                if (id == ncdSiteId) return; // same choice re-picked
                final def = ncdSites.where((f) => f.isDefault).firstOrNull ??
                    ncdSites.firstOrNull;
                _gaFacilityChanged(
                  programme: Programme.ncd,
                  isDefault: id == def?.fhirId,
                );
                setState(() => _selectedNcdSiteId = id);
              },
            ),
            const SizedBox(height: 16),
          ],

          // Spice AssessmentOtherServicesSummaryFragment facility picker.
          // Referred only: the Step 3 header already shows the referral, as
          // for the other services, and a non-referred visit adds nothing.
          if (_otherServicesResult case final os?
              when os.referred && os.facilityOptions.isNotEmpty) ...[
            _OtherServicesSummary(
              result: os,
              selected: _selectedOsFacility,
              showError: _osFacilityError,
              onChanged: (key) => setState(() {
                _selectedOsFacility = key;
                _osFacilityError = false;
              }),
            ),
            const SizedBox(height: 16),
          ],
              ], // end inner Column children
            ),   // end inner Column
          ),     // end Padding

          // ── 6. CTA: accept + call/refer ─────────────────────────────
          _BottomCtaBar(
            accepted: _accepted,
            patientLabel: widget.patientLabel,
            patientId: widget.patientId,
            visitId: widget.visitId,
            patientPhone: _patientPhone,
            teleconsultReason: _deriveTeleconsultReason(
              naba,
              widget.patientLabel ?? '',
              clinicalContextSummary: _clinicalContextSummary,
            ),
            patientGender: widget.patientGender,
            patientDob: widget.patientDob,
            visitNumber: widget.visitNumber,
            gestationalWeeks: _nabaGestationalWeeks(),
            clinicalContextSummary: _clinicalContextSummary,
            whatsappMessage: naba.whatsappSummary,
            confirmedSymptoms: widget.confirmedSymptoms,
            referredReasons: widget.referredReasons,
            onAccepted: () async {
              if (_osFacilityMissing) {
                setState(() => _osFacilityError = true);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(OtherServicesStrings.selectFacilityError),
                  ),
                );
                return;
              }
              if (!await widget.passRating() || !mounted) return;
              await _onAccepted(naba);
            },
          ),
        ],
      ),
    );
  }
}

// ── Supporting widgets ────────────────────────────────────────────────────────

/// UHIS PW summary: heading is always Risk Factors Identified. [body] is
/// the mobile risk list offline, or NABA `reason` online.
class _PwProfileSummaryBlock extends StatelessWidget {
  const _PwProfileSummaryBlock({required this.body});

  final String body;

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFFFEE2E2);
    const accent = Color(0xFFDC2626);

    return Container(
      width: double.infinity,
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: const BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.warning_amber_rounded,
                    size: 18, color: Colors.white),
              ),
              Positioned(
                top: -2,
                right: -2,
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFBBF24),
                    shape: BoxShape.circle,
                    border: Border.all(color: bg, width: 1.5),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  MissionDashboardStrings.riskFactorsIdentified,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: accent,
                  ),
                ),
                if (body.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    body,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: accent.withValues(alpha: 0.85),
                      height: 1.4,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Android BDNCDAssessmentSummaryFragment nearest-facility spinner.
/// Selection fhirId → `summary.referredSiteId`.
class _NcdReferralFacilityPicker extends StatelessWidget {
  const _NcdReferralFacilityPicker({
    required this.label,
    required this.facilities,
    required this.selectedFhirId,
    required this.onChanged,
  });

  final String label;
  final List<HealthFacilityRow> facilities;
  final String selectedFhirId;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final validIds = facilities.map((f) => f.fhirId!).toSet();
    final value =
        validIds.contains(selectedFhirId) ? selectedFhirId : facilities.first.fhirId!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: ValueKey(value),
          isExpanded: true,
          initialValue: value,
          onChanged: (id) {
            if (id != null) onChanged(id);
          },
          decoration: InputDecoration(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: AppColors.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: AppColors.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: AppColors.navy, width: 1.5),
            ),
            filled: true,
            fillColor: AppColors.cardSurface,
          ),
          items: facilities
              .map(
                (f) => DropdownMenuItem<String>(
                  value: f.fhirId,
                  child: Text(
                    f.name,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              )
              .toList(),
        ),
      ],
    );
  }
}

/// Communicable Diseases "Referral Health Facility" picker (Spice
/// AssessmentOtherServicesSummaryFragment): this visit's facility options,
/// none picked at first, required on Accept. A TB referral adds Spice's
/// TB message under it.
class _OtherServicesSummary extends StatelessWidget {
  const _OtherServicesSummary({
    required this.result,
    required this.selected,
    required this.showError,
    required this.onChanged,
  });

  final OtherServicesReferralResult result;
  final String? selected;
  final bool showError;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    // Rebuild on language toggle so labels re-resolve.
    final locale = context.watch<LocaleProvider>();
    final theme = Theme.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(
        color: showError ? AppColors.statusCritical : AppColors.border,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${OtherServicesStrings.referralHealthFacility} '
          '(${ProgrammeLabels.of(Programme.otherServices)})',
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: ValueKey('os_${locale.language}_$selected'),
          isExpanded: true,
          initialValue: selected,
          hint: Text(OtherServicesStrings.selectPlaceholder),
          onChanged: (key) {
            if (key != null) onChanged(key);
          },
          decoration: InputDecoration(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            border: border,
            enabledBorder: border,
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: AppColors.navy, width: 1.5),
            ),
            filled: true,
            fillColor: AppColors.cardSurface,
            errorText:
                showError ? OtherServicesStrings.selectFacilityError : null,
            // Spice's SK message for a TB referral (rule L1).
            helperText: result.message == OtherServicesMessage.referTb
                ? OtherServicesStrings.referTb
                : null,
            helperMaxLines: 3,
            helperStyle: theme.textTheme.bodySmall?.copyWith(
              color: AppColors.statusCriticalText,
              fontWeight: FontWeight.w600,
            ),
          ),
          items: [
            for (final key in result.facilityOptions)
              DropdownMenuItem<String>(
                value: key,
                child: Text(
                  OtherServicesStrings.facility(key),
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Spice AssessmentRMNCHSummaryFragment facility spinner — shown after the
/// follow-up date when ANC/PNC is Referred. Selection id is stamped onto
/// `summary.referralFacilityType` on Accept (Spice Done remap).
class _RmnchReferralFacilityPicker extends StatelessWidget {
  const _RmnchReferralFacilityPicker({
    required this.label,
    required this.selectedId,
    required this.onChanged,
  });

  final String label;
  final String selectedId;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    // Rebuild when language toggles so facility rows re-resolve Bangla/English.
    final locale = context.watch<LocaleProvider>();
    final theme = Theme.of(context);
    final items = RmnchReferralFacility.options
        .map(
          (o) => DropdownMenuItem<String>(
            value: o.id,
            child: Text(
              RmnchReferralFacility.labelOf(o),
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium,
            ),
          ),
        )
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: ValueKey('${locale.language}_$selectedId'),
          isExpanded: true,
          initialValue: selectedId,
          onChanged: (id) {
            if (id != null) onChanged(id);
          },
          decoration: InputDecoration(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: AppColors.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: AppColors.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: AppColors.navy, width: 1.5),
            ),
            filled: true,
            fillColor: AppColors.cardSurface,
          ),
          selectedItemBuilder: (context) => RmnchReferralFacility.options
              .map(
                (o) => Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    RmnchReferralFacility.labelOf(o),
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              )
              .toList(),
          items: items,
        ),
      ],
    );
  }
}

/// Shown atop Step 3 when the plan was built on the device instead of coming
/// from the AI service: the offline guideline plan (with its pack version as
/// [suffix]) or the basic template. Makes that visible instead of letting it
/// pass as a full AI response.
class _OfflineFallbackBanner extends StatelessWidget {
  const _OfflineFallbackBanner({this.suffix});

  /// Appended to the banner text (the offline plan's pack version).
  final String? suffix;

  static const _amberBg = Color(0xFFFFFBEB);
  static const _amberBorder = Color(0xFFFDE68A);
  static const _amberText = Color(0xFF92400E);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: _amberBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _amberBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.wifi_off_rounded, size: 18, color: _amberText),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${ComposerStrings.offlineFallbackBannerText}${suffix ?? ''}',
              style: const TextStyle(
                fontSize: 13,
                color: _amberText,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReferralAlertCard extends StatelessWidget {
  const _ReferralAlertCard({
    required this.reason,
    required this.urgency,
  });
  final String reason;
  final String urgency;

  // Maps raw API referral keys → human-readable labels (fallback path).
  // Includes Spice ReferredReason / ANC LABEL_* strings and legacy camelCase keys.
  // Map keys are wire codes, never translated; only the mapped value is
  // user-facing, so it is resolved through VisitFlowStrings.
  static Map<String, String> get _reasonLabels => <String, String>{
    'High risk pregnant woman': VisitFlowStrings.reasonHighRiskPregnantWoman,
    'Gaps in ANC':            VisitFlowStrings.reasonGapsInAntenatalCare,
    'High risk mother':       VisitFlowStrings.reasonHighRiskMother,
    'Gaps in PNC':            VisitFlowStrings.reasonGapsInPnc,
    'Child illness referral': VisitFlowStrings.reasonChildIllnessReferral,
    'Childhood Visit Signs':  VisitFlowStrings.reasonChildhoodVisitSigns,
    'High BP':                VisitFlowStrings.reasonHighBloodPressure,
    'High BG':                VisitFlowStrings.reasonHighBloodGlucose,
    kAncRisingBpTrendCondition: ReferralStrings.shortReasonRisingBpTrend,
    'Symptoms':               VisitFlowStrings.reasonReportedSymptoms,
    'bloodPressure':          VisitFlowStrings.reasonHighBloodPressure,
    'bloodGlucose':           VisitFlowStrings.reasonHighBloodGlucose,
    'symptoms':               VisitFlowStrings.reasonReportedSymptoms,
    'hbLevel':                VisitFlowStrings.reasonLowHaemoglobin,
    'weight':                 VisitFlowStrings.reasonAbnormalWeight,
    'urineProtein':           VisitFlowStrings.reasonUrineProteinDetected,
    'dangerSigns':            VisitFlowStrings.reasonDangerSignsPresent,
    'bmi':                    VisitFlowStrings.reasonAbnormalBmi,
    'gestationalAge':         VisitFlowStrings.reasonGestationalAgeConcern,
  };

  @override
  Widget build(BuildContext context) {
    const bg     = Color(0xFFFEE2E2);
    const accent = Color(0xFFDC2626);

    // Two-line format: NABA reason uses 'context — finding' separator.
    // Single-line / bullet fallback: raw API keys mapped to labels.
    final hasSplit = reason.contains(' — ');
    final parts    = hasSplit ? reason.split(' — ') : <String>[];
    final title    = hasSplit ? VisitFlowStrings.referredTitleFor(parts.first.trim()) : VisitFlowStrings.referralBadge;
    final subtitle = hasSplit
        ? parts.skip(1).join(' — ').trim()
        : reason
            .split('\n')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .map(_displayReason)
            .join(', ');

    return Container(
      width: double.infinity,
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Icon with yellow badge dot
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: const BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.trending_up_rounded,
                    size: 18, color: Colors.white),
              ),
              Positioned(
                top: -2,
                right: -2,
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFBBF24),
                    shape: BoxShape.circle,
                    border: Border.all(color: bg, width: 1.5),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: accent,
                  ),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: accent.withValues(alpha: 0.85),
                      height: 1.4,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              VisitFlowStrings.referralBadge,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                letterSpacing: 0.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Maps Step 2 wire reasons (and `label - Visit N` suffixes) to UI copy.
  static String _displayReason(String raw) {
    final visitOnly = _displayVisitLabel(raw);
    if (visitOnly != null) return visitOnly;

    final exact = _reasonLabels[raw];
    if (exact != null) return exact;
    for (final e in _reasonLabels.entries) {
      final prefix = '${e.key} - ';
      if (raw.startsWith(prefix)) {
        final suffix = raw.substring(e.key.length); // starts with ' - …'
        final visit = suffix.startsWith(' - ')
            ? _displayVisitLabel(suffix.substring(3))
            : null;
        if (visit != null) return '${e.value} - $visit';
        return '${e.value}$suffix';
      }
    }
    return raw;
  }

  /// `ANC Visit 2` / `PNC Visit 1` / `Childhood Visit  3` → localised visit
  /// label (the timeline's rule, so the two cannot drift).
  static String? _displayVisitLabel(String raw) =>
      displayVisitLabelFromRaw(raw);
}

/// The Step 3 referral card's label for one reason, for tests.
@visibleForTesting
String step3ReferralReasonLabel(String raw) =>
    _ReferralAlertCard._displayReason(raw);

class _AiCounsellingCard extends StatefulWidget {
  const _AiCounsellingCard({
    super.key,
    required this.programme,
    required this.text,
    required this.patientId,
    required this.visitUuid,
    required this.ratingBlock,
    this.patientLabel,
    this.patientPhone,
  });
  final CounsellingRatingBlock ratingBlock;
  final Programme programme;
  final String text;
  final String patientId;
  final String visitUuid;
  final String? patientLabel;
  final String? patientPhone;

  @override
  State<_AiCounsellingCard> createState() => _AiCounsellingCardState();
}

class _AiCounsellingCardState extends State<_AiCounsellingCard> {
  bool _loadingVote = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreVote());
  }

  Future<void> _restoreVote() async {
    if (!AppConfig.visitContentTelemetryEnabled) {
      _showThumbs();
      return;
    }
    try {
      final row =
          await context.read<VisitContentDao>().byVisitUuid(widget.visitUuid);
      _showThumbs(row);
    } on Object {
      _showThumbs();
    }
  }

  /// Draws the thumbs, then reports them once they can be tapped.
  void _showThumbs([VisitContentEntry? stored]) {
    if (!mounted) return;
    setState(() => _loadingVote = false);
    final vote = stored?.helpfulnessVote;
    if (vote != null) {
      widget.ratingBlock.restoreVote(
        vote,
        reasons: stored?.helpfulnessReasons,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reportShown();
    });
  }

  CounsellingRatingTarget get _target => (
    message: widget.text,
    visitUuid: widget.visitUuid,
    patientId: widget.patientId,
  );

  void _reportShown() => widget.ratingBlock.setShown(_target);

  @override
  void didUpdateWidget(_AiCounsellingCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text && widget.ratingBlock.target != null) {
      _reportShown();
    }
  }

  @override
  void dispose() {
    widget.ratingBlock.setShown(null);
    super.dispose();
  }

  Color _outerBg() => widget.programme == Programme.ncd
      ? const Color(0xFFFFFBEB)
      : const Color(0xFFF0FDF4);

  /// Records a Step-3 share tap. Same helper the counselling screen uses —
  /// this surface was missed on the first pass, so a real SK tapping
  /// "Send SMS" at the end of a visit recorded nothing.
  void _recordShare(
    TelemetryService? telemetry,
    String channel, {
    required bool launched,
  }) {
    // GA (LEAP-152) — channel and whether the app opened; never the text.
    Analytics.event(AnalyticsEvent.messageShared, {
      AnalyticsParam.visitId: GaVisit.currentId,
      AnalyticsParam.source: AnalyticsValue.visitStep3,
      AnalyticsParam.channel: channel == TelemetryShareChannel.sms
          ? AnalyticsValue.sms
          : AnalyticsValue.whatsapp,
      AnalyticsParam.launched: launched,
    });
    recordShareTap(
        telemetry,
        channel: channel,
        surface: TelemetryShareSurface.visitFlow,
        hasMessage: true,
        launched: launched,
        visitUuid: widget.visitUuid,
      );
  }

  void _onVote(String vote) => unawaited(
    castCounsellingVote(
      context,
      block: widget.ratingBlock,
      target: _target,
      vote: vote,
      required: widget.ratingBlock.blocked,
    ),
  );

  Widget _helpfulnessRow() {
    if (_loadingVote) {
      return const SizedBox(
        height: 36,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    final block = widget.ratingBlock;
    final up = block.vote == VisitContentHelpfulnessVote.up;
    final down = block.vote == VisitContentHelpfulnessVote.down;
    return Row(
      children: [
        Expanded(
          child: Text(
            NabaStrings.messageHelpfulPrompt,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: Color(0xFF374151),
            ),
          ),
        ),
        _voteIcon(
          icon: Icons.thumb_up_alt_outlined,
          selected: up,
          selectedColor: const Color(0xFF16A34A),
          onTap: block.savingVote
              ? null
              : () => _onVote(VisitContentHelpfulnessVote.up),
        ),
        const SizedBox(width: 8),
        _voteIcon(
          icon: Icons.thumb_down_alt_outlined,
          selected: down,
          selectedColor: const Color(0xFFDC2626),
          onTap: block.savingVote
              ? null
              : () => _onVote(VisitContentHelpfulnessVote.down),
        ),
      ],
    );
  }

  Widget _voteIcon({
    required IconData icon,
    required bool selected,
    required Color selectedColor,
    required VoidCallback? onTap,
  }) {
    return Material(
      color: selected ? selectedColor.withValues(alpha: 0.15) : Colors.white,
      shape: CircleBorder(
        side: BorderSide(
          color: selected ? selectedColor : const Color(0xFFD1D5DB),
          width: selected ? 2 : 1,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(
            icon,
            size: 18,
            color: selected ? selectedColor : const Color(0xFF6B7280),
          ),
        ),
      ),
    );
  }

  Future<void> _sendWhatsApp(BuildContext context) async {
    // Resolved before the awaits below — see share_telemetry.dart.
    final telemetry = shareTelemetryOf(context);
    final encoded = Uri.encodeComponent(widget.text);
    final rawPhone =
        widget.patientPhone?.replaceAll(RegExp(r'[^\d]'), '') ?? '';
    final phoneParam = rawPhone.isNotEmpty ? 'phone=$rawPhone&' : '';
    final nativeUri =
        Uri.parse('whatsapp://send?${phoneParam}text=$encoded');
    if (await canLaunchUrl(nativeUri)) {
      await launchUrl(nativeUri);
      _recordShare(telemetry, TelemetryShareChannel.whatsapp, launched: true);
      return;
    }
    final webUri = Uri.parse(
        'https://wa.me/${rawPhone.isNotEmpty ? rawPhone : ''}?text=$encoded');
    if (await canLaunchUrl(webUri)) {
      await launchUrl(webUri, mode: LaunchMode.externalApplication);
      _recordShare(telemetry, TelemetryShareChannel.whatsapp, launched: true);
      return;
    }
    _recordShare(telemetry, TelemetryShareChannel.whatsapp, launched: false);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(NabaStrings.whatsAppNotInstalled)),
      );
    }
  }

  Future<void> _sendSms(BuildContext context) async {
    final telemetry = shareTelemetryOf(context);
    final encoded = Uri.encodeComponent(widget.text);
    final phone = widget.patientPhone ?? '';
    final uri = Uri.parse('sms:$phone?body=$encoded');
    if (!await canLaunchUrl(uri)) {
      _recordShare(telemetry, TelemetryShareChannel.sms, launched: false);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(NabaStrings.smsNotAvailable)),
        );
      }
      return;
    }
    await launchUrl(uri);
    _recordShare(telemetry, TelemetryShareChannel.sms, launched: true);
  }

  Widget _sendChip({
    required Color color,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.2),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: Colors.white),
            const SizedBox(width: 7),
            Text(
              label,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  @override
  Widget build(BuildContext context) {
    final recipientLine = widget.patientLabel != null
        ? VisitFlowStrings.recipientLineFor(
            widget.patientLabel!, widget.patientPhone)
        : null;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: _outerBg(),
        borderRadius: BorderRadius.circular(14),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── WhatsApp-green header ──────────────────────────
            Container(
              color: const Color(0xFF008069),
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Row(
                children: [
                  const Icon(Icons.star_rounded,
                      size: 11, color: Colors.white),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          NabaStrings.aiCounsellingGuide,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        if (recipientLine != null)
                          Text(
                            recipientLine,
                            style: const TextStyle(
                              fontSize: 7.5,
                              color: Color(0xBFFFFFFF),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            // ── WhatsApp chat area ─────────────────────────────
            Container(
              width: double.infinity,
              color: const Color(0xFFECE5DD),
              padding: const EdgeInsets.all(10),
              child: Column(
                children: [
                  // Message bubble
                  Container(
                    width: double.infinity,
                    padding:
                        const EdgeInsets.fromLTRB(12, 10, 12, 8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.text,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF111111),
                            height: 1.45,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: const [
                            Text(
                              '10:52',
                              style: TextStyle(
                                fontSize: 9,
                                color: Color(0xFF8E9BA8),
                              ),
                            ),
                            SizedBox(width: 3),
                            Icon(Icons.done_all_rounded,
                                size: 13,
                                color: Color(0xFF53BDEB)),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  ListenableBuilder(
                    listenable: widget.ratingBlock,
                    builder: (context, _) => _helpfulnessRow(),
                  ),
                  const SizedBox(height: 10),
                  // WhatsApp + SMS — same counselling body; SMS for patients
                  // without WhatsApp (parity with CounsellingScreen).
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      _sendChip(
                        color: const Color(0xFF25D366),
                        icon: Icons.chat_rounded,
                        label: NabaStrings.sendViaWhatsApp,
                        onTap: () => _sendWhatsApp(context),
                      ),
                      _sendChip(
                        color: const Color(0xFF1565C0),
                        icon: Icons.sms_rounded,
                        label: NabaStrings.sendViaSms,
                        onTap: () => _sendSms(context),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Shows all follow-up items: first item has a date picker; remaining items
// are compact left-border-coloured timeline rows.
class _FollowUpTimeline extends StatelessWidget {
  const _FollowUpTimeline({
    required this.items,
    this.programme = Programme.unknown,
    this.onDateChanged,
  });
  final List<NabaFollowUpItem> items;

  /// Primary programme, used only when a timeline string cannot be parsed.
  final Programme programme;
  final ValueChanged<DateTime>? onDateChanged;

  /// Earliest follow-up first so the date picker matches the soonest message
  /// (e.g. NCD "In 2 days" before ANC "In 4 weeks" on a combined visit).
  static List<NabaFollowUpItem> sortedBySoonest(List<NabaFollowUpItem> items) {
    if (items.length <= 1) return items;
    final sorted = [...items];
    sorted.sort((a, b) => _FollowUpDateRowState.resolveDate(a)
        .compareTo(_FollowUpDateRowState.resolveDate(b)));
    return sorted;
  }

  @override
  Widget build(BuildContext context) {
    final ordered = sortedBySoonest(items);
    return Column(
      children: [
        _FollowUpDateRow(
          item: ordered.first,
          programme: programme,
          onDateChanged: onDateChanged,
        ),
        for (final item in ordered.skip(1)) ...[
          const SizedBox(height: 6),
          _FollowUpTimelineItem(item: item),
        ],
      ],
    );
  }
}

// Compact timeline row with a coloured left border — used for secondary
// follow-up items (after the primary date-picker row).
class _FollowUpTimelineItem extends StatelessWidget {
  const _FollowUpTimelineItem({required this.item});
  final NabaFollowUpItem item;

  static Color _borderColor(String timeline) {
    final t = timeline.toLowerCase();
    if (t.contains('today') || t.contains('now') ||
        t.contains('immediate') || t == 'in 1 day') {
      return const Color(0xFFDC2626);
    }
    if (t.contains('week') &&
        !t.contains('4 week') &&
        !t.contains('monthly')) {
      return const Color(0xFFB45309);
    }
    return const Color(0xFF0D9488);
  }

  @override
  Widget build(BuildContext context) {
    final borderColor = _borderColor(item.timeline);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 4,
            decoration: BoxDecoration(
              color: borderColor,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(8),
                bottomLeft: Radius.circular(8),
              ),
            ),
          ),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: const BorderRadius.only(
                  topRight: Radius.circular(8),
                  bottomRight: Radius.circular(8),
                ),
                border: Border(
                  top: BorderSide(color: borderColor.withValues(alpha: 0.25)),
                  right: BorderSide(color: borderColor.withValues(alpha: 0.25)),
                  bottom: BorderSide(color: borderColor.withValues(alpha: 0.25)),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      item.activity,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textPrimary,
                        height: 1.35,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: borderColor.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      item.timeline,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: borderColor,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FollowUpDateRow extends StatefulWidget {
  const _FollowUpDateRow({
    required this.item,
    this.programme = Programme.unknown,
    this.onDateChanged,
  });
  final NabaFollowUpItem item;
  final Programme programme;
  final ValueChanged<DateTime>? onDateChanged;

  @override
  State<_FollowUpDateRow> createState() => _FollowUpDateRowState();
}

class _FollowUpDateRowState extends State<_FollowUpDateRow> {
  late DateTime _date;

  static const _cardBg   = Color(0xFFF3F4F8);
  static const _cardText = Color(0xFF9D174D);
  static const _bellColor  = Color(0xFFB45309);

  /// Public static helper so _Step3AiRecoState can compute the default date
  /// for a follow-up item without needing to instantiate the widget.
  ///
  /// Timeline text is the source of truth when it parses (so "In 2 days" never
  /// becomes +28 via an ANC programme default). Programme cadence is only a
  /// fallback for unparseable / empty timelines.
  static DateTime resolveDate(NabaFollowUpItem item, [Programme? fallbackProgramme]) {
    if (item.resolvedDate != null) return item.resolvedDate!;
    final fromTimeline = _tryParseTimeline(item.timeline);
    if (fromTimeline != null) return fromTimeline;
    final days = _followUpDays(item.programme) ??
        (fallbackProgramme != null
            ? _programmeFollowUpDays(fallbackProgramme)
            : null);
    if (days != null) {
      final now = DateTime.now();
      return DateTime(now.year, now.month, now.day).add(Duration(days: days));
    }
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day).add(const Duration(days: 28));
  }

  @override
  void initState() {
    super.initState();
    debugPrint('[_FollowUpDateRowState] initState');
    _date = resolveDate(widget.item, widget.programme);
  }

  /// Routine follow-up interval (in days) for a programme name string.
  static int? _followUpDays(String? programme) {
    switch (programme?.toUpperCase()) {
      case 'ANC':
        return 28; // 4 weeks
      case 'NCD':
        return 14; // 2 weeks
      default:
        return null;
    }
  }

  /// Routine follow-up interval (in days) for a [Programme] enum value.
  static int? _programmeFollowUpDays(Programme programme) {
    switch (programme) {
      case Programme.anc:
        return 28; // 4 weeks
      case Programme.ncd:
        return 14; // 2 weeks
      default:
        return null;
    }
  }

  /// Parses "in X day(s) / week(s) / month(s)". Null when the string has no
  /// recognisable interval (caller falls back to programme cadence).
  static DateTime? _tryParseTimeline(String timeline) {
    final t = timeline.toLowerCase();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final weekMatch = RegExp(r'(\d+)\s*week').firstMatch(t);
    if (weekMatch != null) {
      return today.add(Duration(days: int.parse(weekMatch.group(1)!) * 7));
    }
    final dayMatch = RegExp(r'(\d+)\s*day').firstMatch(t);
    if (dayMatch != null) {
      return today.add(Duration(days: int.parse(dayMatch.group(1)!)));
    }
    final monthMatch = RegExp(r'(\d+)\s*month').firstMatch(t);
    if (monthMatch != null) {
      return DateTime(
        today.year,
        today.month + int.parse(monthMatch.group(1)!),
        today.day,
      );
    }
    return null;
  }

  String get _formatted =>
      '${_date.day.toString().padLeft(2, '0')}-'
      '${_date.month.toString().padLeft(2, '0')}-'
      '${_date.year}';

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365 * 2)),
    );
    if (picked != null && mounted) {
      // GA (LEAP-152): how far out, and how much the SK moved it — no dates.
      final today = DateTime.now();
      final day0 = DateTime(today.year, today.month, today.day);
      final pickedDay = DateTime(picked.year, picked.month, picked.day);
      final prevDay = DateTime(_date.year, _date.month, _date.day);
      if (pickedDay != prevDay) {
        Analytics.event(AnalyticsEvent.followUpDateChanged, {
          AnalyticsParam.visitId: GaVisit.currentId,
          AnalyticsParam.daysAhead: pickedDay.difference(day0).inDays,
          AnalyticsParam.daysChanged: pickedDay.difference(prevDay).inDays,
        });
      }
      setState(() => _date = picked);
      widget.onDateChanged?.call(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onDateChanged == null ? null : _pickDate,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: _cardBg,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // Bell icon
                Container(
                  width: 36,
                  height: 36,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFEF3C7),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.notifications_rounded,
                    size: 18,
                    color: _bellColor,
                  ),
                ),
                const SizedBox(width: 10),
                // Label
                Text(
                  VisitFlowStrings.followUpLabel,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: _cardText,
                  ),
                ),
                const SizedBox(width: 10),
                // Date field
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(
                            _formatted,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: AppColors.navy,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        if (widget.onDateChanged != null)
                          const Icon(Icons.calendar_today_rounded,
                              size: 14, color: _cardText),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              VisitFlowStrings.followUpAutoScheduledNote,
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textMuted,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SkeletonCard extends StatelessWidget {
  const _SkeletonCard({required this.color, required this.height});
  final Color color;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      width: double.infinity,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(AppRadius.card),
      ),
    );
  }
}


/// Derives the Shukhee booking `reason` text from the visit's AI
/// recommendation, so the teleconsult flow never needs a manual reason
/// field. Prefers the referral reason when a referral is actually
/// recommended (the clinically urgent path), then the doctor-handover note,
/// then the general visit summary; falls back to a generic string built
/// from the patient label if NABA returned none of those.
///
/// When [clinicalContextSummary] is given (a real rising-trend summary from
/// [VitalsTrendAnalyzer], ANC visits only), it's appended here -- this is the
/// ONLY place that string is added to the booking reason, so the teleconsult
/// screen's "record shared with Sukhee" banner (which renders this same
/// combined reason) never claims to have shared something that wasn't
/// actually sent.
String _deriveTeleconsultReason(
  NabaResponse naba,
  String patientLabel, {
  String? clinicalContextSummary,
}) {
  final String base;
  final referral = naba.referralRecommendation;
  if (referral != null && referral.required_ && (referral.reason?.trim().isNotEmpty ?? false)) {
    base = referral.reason!.trim();
  } else if (naba.doctorHandover?.trim().isNotEmpty ?? false) {
    base = naba.doctorHandover!.trim();
  } else if (naba.visitSummary.summary.trim().isNotEmpty) {
    base = naba.visitSummary.summary.trim();
  } else {
    base = 'Teleconsult requested for $patientLabel';
  }
  if (clinicalContextSummary == null || clinicalContextSummary.isEmpty) return base;
  return '$base\n\n$clinicalContextSummary';
}

/// Pink "Call a doctor now" button for Step 3.
///
/// Enabled when the device has network connectivity; greyed + tooltip shown
/// when offline. Taps navigate to [TeleconsultScreen] for the real Shukhee
/// booking + call flow.
class _TeleconsultButton extends StatefulWidget {
  const _TeleconsultButton({
    required this.patientLabel,
    required this.patientId,
    this.visitId,
    this.patientPhone,
    this.reason,
    this.patientGender,
    this.patientDob,
    this.visitNumber,
    this.gestationalWeeks,
    this.clinicalContextSummary,
    this.whatsappMessage,
    this.confirmedSymptoms = const <String>{},
    this.referredReasons = const [],
  });

  final String patientLabel;
  final String patientId;

  /// Threaded through as `encounter_id` when the real Shukhee booking fires.
  final String? visitId;

  /// The patient's contact number, if already known — avoids the teleconsult
  /// screen's own phone-entry fallback sheet.
  final String? patientPhone;

  /// Pre-derived reason text for the booking (from the visit's AI
  /// recommendation) — see [_deriveTeleconsultReason]. Already includes
  /// [clinicalContextSummary] when applicable.
  final String? reason;

  final String? patientGender;

  /// The patient's date of birth (ISO 8601), if known — required by
  /// Shukhee's `find_or_create_shukhee_patient` to auto-create a patient
  /// record on their side for a contact number they haven't seen before
  /// (alongside [patientLabel]/[patientGender]). Omitting it doesn't break
  /// an already-registered patient's booking, but silently breaks every
  /// *new* patient's first booking.
  final String? patientDob;

  /// ANC/PNC visit number (1-based) — for the teleconsult header's
  /// "ANC Visit N" label. Null for non-ANC/PNC visits.
  final int? visitNumber;

  /// For the teleconsult header's "N weeks pregnant" subtitle.
  final int? gestationalWeeks;

  /// The real BP-trend/urine-protein summary already folded into [reason] --
  /// passed again here so the teleconsult screen's "record shared with
  /// Sukhee" banner can render the exact same text rather than re-deriving
  /// it (see [_deriveTeleconsultReason]'s doc comment).
  final String? clinicalContextSummary;

  /// The same NABA-derived WhatsApp message used by the inline
  /// [_AiCounsellingCard] — powers the wrap-up screen's "Send counselling to
  /// family" button.
  final String? whatsappMessage;

  /// Triage symptom codes confirmed for this visit (see
  /// `_Step3AiRecoState._confirmedSymptoms`) -- mapped to human-readable
  /// labels and sent as `clinicalData.chiefComplaints` at booking time (see
  /// `TeleconsultClinicalDataBuilder`). Empty when nothing was confirmed.
  final Set<String> confirmedSymptoms;

  /// Structured risk-flag/gap strings behind [reason]'s concatenated text
  /// (see `_Step3AiRecoState.widget.referredReasons` /
  /// `_offlineReferralReasonText`) -- sent as `clinicalData.pastIllness` at
  /// booking time (see `TeleconsultClinicalDataBuilder`). Empty when the
  /// visit raised no risk flags.
  final List<String> referredReasons;

  @override
  State<_TeleconsultButton> createState() => _TeleconsultButtonState();
}

class _TeleconsultButtonState extends State<_TeleconsultButton> {
  bool _isOnline = false;
  bool _refreshingControls = false;
  StreamSubscription<List<ConnectivityResult>>? _sub;

  @override
  void initState() {
    super.initState();
    _checkConnectivity();
    _sub = Connectivity().onConnectivityChanged.listen((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      if (mounted) setState(() => _isOnline = online);
    });
    // Re-check the backend kill-switch live every time this button mounts
    // (i.e. every time Step 3 loads), rather than relying on the value
    // fetched at login -- the flag (and the SK's own Shukhee account
    // mapping) can change server-side at any time. Fire-and-forget: the
    // fetch is non-fatal and silently no-ops when offline (see
    // UserHierarchyService._fetchShukheeControls), so this needs no
    // explicit online gating of its own.
    unawaited(context.read<UserHierarchyService>().refreshShukheeControls());
  }

  Future<void> _checkConnectivity() async {
    final results = await Connectivity().checkConnectivity();
    final online = results.any((r) => r != ConnectivityResult.none);
    if (mounted) setState(() => _isOnline = online);
  }

  /// Manual re-check against the backend -- lets the SK confirm "is it
  /// enabled yet" right now (e.g. right after an admin flips the Shukhee
  /// Settings checkbox or sets up their UHIS Shukhee User mapping) without
  /// needing to leave this screen or relaunch the app.
  Future<void> _refreshControls() async {
    if (_refreshingControls) return;
    setState(() => _refreshingControls = true);
    await context.read<UserHierarchyService>().refreshShukheeControls();
    if (mounted) setState(() => _refreshingControls = false);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  static const _pink = Color(0xFFEC4899);

  /// Gates the real Shukhee booking flow behind a full-screen patient-consent
  /// page (`/teleconsult/consent`) -- see `TeleconsultConsentScreen`. Only
  /// proceeds to `/teleconsult` when the SK confirms consent (`agreed:
  /// true`); declining or backing out leaves the SK on this screen. The
  /// accepted `version`/`lng` are forwarded so `TeleconsultScreen` can attach
  /// them to the resulting Call Logs row once booking succeeds.
  Future<void> _onTap(BuildContext context) async {
    Analytics.event(AnalyticsEvent.callDoctorTapped, {
      AnalyticsParam.visitId: GaVisit.currentId,
      AnalyticsParam.source: AnalyticsValue.visitStep3,
    });
    final result = await context.push<TeleconsultConsentDecision>(
      '/teleconsult/consent',
      extra: {
        'patientLabel': widget.patientLabel,
        'patientId': widget.patientId,
        if (widget.visitId != null) 'visitId': widget.visitId,
        if (widget.patientDob != null) 'patientDob': widget.patientDob,
      },
    );
    Analytics.event(AnalyticsEvent.teleconsultConsent, {
      AnalyticsParam.visitId: GaVisit.currentId,
      AnalyticsParam.result: result == null
          ? AnalyticsValue.cancelled
          : (result.agreed ? AnalyticsValue.agreed : AnalyticsValue.declined),
    });
    if (result?.agreed != true || !context.mounted) return;
    context.push(
      '/teleconsult',
      extra: {
        'patientLabel': widget.patientLabel,
        'patientId': widget.patientId,
        if (widget.visitId != null) 'visitId': widget.visitId,
        if (widget.patientPhone != null) 'patientPhone': widget.patientPhone,
        if (widget.reason != null) 'reason': widget.reason,
        if (widget.patientGender != null) 'patientGender': widget.patientGender,
        if (widget.patientDob != null) 'patientDob': widget.patientDob,
        if (widget.visitNumber != null) 'visitNumber': widget.visitNumber,
        if (widget.gestationalWeeks != null) 'gestationalWeeks': widget.gestationalWeeks,
        if (widget.clinicalContextSummary != null)
          'clinicalContextSummary': widget.clinicalContextSummary,
        if (widget.confirmedSymptoms.isNotEmpty) 'confirmedSymptoms': widget.confirmedSymptoms,
        if (widget.referredReasons.isNotEmpty) 'referredReasons': widget.referredReasons,
        if (widget.whatsappMessage != null) 'whatsappMessage': widget.whatsappMessage,
        'consentVersion': result!.version,
        'consentVersionId': result.versionId,
        'consentLng': result.lng,
        'itemsChecked': result.itemsChecked,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final backendEnabled =
        context.watch<UserHierarchyService>().shukheeControls.teleconsultEnabled;
    final featureVisible = isTeleconsultVisible(
      buildFlag: AppConfig.teleconsultEnabled,
      backendFlag: backendEnabled,
    );
    final enabled = _isOnline && featureVisible;
    final bg = enabled ? _pink : _pink.withValues(alpha: 0.35);
    final hint = !featureVisible
        ? NabaStrings.callDoctorUnavailableHint
        : NabaStrings.callDoctorOfflineHint;
    final button = Tooltip(
      message: enabled ? '' : hint,
      child: SizedBox(
        width: double.infinity,
        child: FilledButton(
          onPressed: enabled ? () => _onTap(context) : null,
          style: FilledButton.styleFrom(
            backgroundColor: bg,
            disabledBackgroundColor: bg,
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white.withValues(alpha: 0.6),
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.smartphone_rounded, size: 20),
              const SizedBox(width: 10),
              Text(
                NabaStrings.callDoctorNow,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '· ${NabaStrings.callDoctorNowBn}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w400,
                  color: Colors.white.withValues(alpha: 0.82),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    // Only offer a manual re-check when the feature isn't already usable --
    // nothing to refresh once it's enabled, and _isOnline already updates
    // itself live via the connectivity listener above.
    if (enabled) return button;
    return Row(
      children: [
        Expanded(child: button),
        const SizedBox(width: 8),
        Tooltip(
          message: NabaStrings.callDoctorRefreshTooltip,
          child: SizedBox(
            width: 44,
            height: 44,
            child: _refreshingControls
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : IconButton(
                    onPressed: _refreshControls,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
          ),
        ),
      ],
    );
  }
}

class _BottomCtaBar extends StatelessWidget {
  const _BottomCtaBar({
    required this.accepted,
    required this.onAccepted,
    required this.patientId,
    this.patientLabel,
    this.visitId,
    this.patientPhone,
    this.teleconsultReason,
    this.patientGender,
    this.patientDob,
    this.visitNumber,
    this.gestationalWeeks,
    this.clinicalContextSummary,
    this.whatsappMessage,
    this.confirmedSymptoms = const <String>{},
    this.referredReasons = const [],
  });
  final bool accepted;
  final VoidCallback onAccepted;
  final String? patientLabel;

  /// The real Patient id (see [_Step3AiReco.patientId]'s own doc comment) --
  /// threaded to [_TeleconsultButton] for both the consent-decision record
  /// and the booking call. NOT the household member id: an earlier version
  /// of this bar used `memberId` here, which is null/empty for some visits
  /// and made every teleconsult consent decision for them permanently
  /// unrecordable server-side (`record_consent_decision` requires a
  /// non-empty `patient_id`).
  final String patientId;
  final String? visitId;
  final String? patientPhone;
  final String? teleconsultReason;
  final String? patientGender;
  final String? patientDob;
  final int? visitNumber;
  final int? gestationalWeeks;
  final String? clinicalContextSummary;
  final String? whatsappMessage;
  final Set<String> confirmedSymptoms;
  final List<String> referredReasons;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 1, color: AppColors.border),
        const SizedBox(height: 16),
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
              // Teleconsult first — primary visual weight (pink filled)
              _TeleconsultButton(
                patientLabel: patientLabel ?? '',
                patientId: patientId,
                visitId: visitId,
                patientPhone: patientPhone,
                reason: teleconsultReason,
                patientGender: patientGender,
                patientDob: patientDob,
                visitNumber: visitNumber,
                gestationalWeeks: gestationalWeeks,
                clinicalContextSummary: clinicalContextSummary,
                whatsappMessage: whatsappMessage,
                confirmedSymptoms: confirmedSymptoms,
                referredReasons: referredReasons,
              ),
              const SizedBox(height: 8),
              // Accept / save — secondary (outlined navy)
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: accepted ? null : onAccepted,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.navy,
                    side: BorderSide(
                      color: accepted
                          ? AppColors.navy.withValues(alpha: 0.25)
                          : AppColors.navy,
                      width: 1.5,
                    ),
                    padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: Text(
                    NabaStrings.acceptProposal,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: accepted
                          ? AppColors.navy.withValues(alpha: 0.35)
                          : AppColors.navy,
                    ),
                  ),
                ),
              ),
              // "Send Counselling Message" is intentionally omitted here —
              // the AI Counselling Guide card above already has "Send this
              // message" for the same WhatsApp content.
            ],
          ),
        ],
      );
  }
}

// ── Household member data holder (Step 3 strip) ───────────────────────────────

class _HouseholdMember {
  const _HouseholdMember({
    required this.patientId,
    required this.name,
    required this.primaryProgramme,
    required this.isCurrentPatient,
  });

  final String patientId;
  final String name;
  final Programme primaryProgramme;
  final bool isCurrentPatient;
}

// ── Household member strip ────────────────────────────────────────────────────

class _HouseholdMemberStrip extends StatelessWidget {
  const _HouseholdMemberStrip({
    required this.members,
    required this.onTapMember,
  });

  final List<_HouseholdMember> members;
  // Null while the AI recommendation is still loading — members are shown
  // as a preview but taps are disabled until the care plan is ready.
  final void Function(String patientId)? onTapMember;

  static (Color ring, Color labelColor, String visitLabel) _style(Programme p) {
    switch (p) {
      case Programme.anc:
        return (const Color(0xFFFBCFE8), const Color(0xFFEC4899), VisitFlowStrings.visitLabelAnc);
      case Programme.pnc:
        return (const Color(0xFFA7F3D0), const Color(0xFF10B981), VisitFlowStrings.visitLabelPncDue);
      case Programme.imci:
        return (const Color(0xFFFDE68A), const Color(0xFFF59E0B), VisitFlowStrings.visitLabelChildVisit);
      case Programme.ncd:
        return (const Color(0xFFFDE68A), const Color(0xFF92400E), VisitFlowStrings.visitLabelBpCheck);
      case Programme.tb:
        return (const Color(0xFFA5B4FC), const Color(0xFF4F46E5), VisitFlowStrings.visitLabelTbCheck);
      case Programme.epi:
        return (const Color(0xFF93C5FD), const Color(0xFF1D4ED8), VisitFlowStrings.visitLabelVaccines);
      case Programme.nutrition:
        return (const Color(0xFF6EE7B7), const Color(0xFF15803D), VisitFlowStrings.visitLabelNutrition);
      default:
        return (const Color(0xFFE5E7EB), AppColors.textMuted, VisitFlowStrings.visitLabelScheduled);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.people_rounded, size: 16, color: AppColors.navy),
              const SizedBox(width: 6),
              Text(
                VisitFlowStrings.alsoCoverWhileHere,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppColors.navy,
                  letterSpacing: 0.8,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (int i = 0; i < members.length; i++) ...[
                  if (i == 1)
                    Padding(
                      padding: const EdgeInsets.only(right: 14, top: 4),
                      child: SizedBox(
                        height: 72,
                        child: VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: const Color(0xFFE2E8F0),
                        ),
                      ),
                    ),
                  if (members[i].isCurrentPatient)
                    _MemberAvatar(
                      member: members[i],
                      ringColor: AppColors.navy,
                      ringWidth: 3.0,
                      labelText: VisitFlowStrings.viewingLabel,
                      labelColor: AppColors.navy,
                      labelBold: true,
                      onTap: null,
                    )
                  else ...[
                    Builder(builder: (context) {
                      final (ring, labelColor, visitLabel) =
                          _style(members[i].primaryProgramme);
                      final pid = members[i].patientId;
                      return Opacity(
                        opacity: onTapMember != null ? 1.0 : 0.45,
                        child: _MemberAvatar(
                          member: members[i],
                          ringColor: ring,
                          ringWidth: 1.5,
                          labelText: visitLabel,
                          labelColor: labelColor,
                          labelBold: false,
                          onTap: onTapMember != null
                              ? () => onTapMember!(pid)
                              : null,
                        ),
                      );
                    }),
                  ],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MemberAvatar extends StatelessWidget {
  const _MemberAvatar({
    required this.member,
    required this.ringColor,
    required this.ringWidth,
    required this.labelText,
    required this.labelColor,
    required this.labelBold,
    required this.onTap,
  });

  final _HouseholdMember member;
  final Color ringColor;
  final double ringWidth;
  final String labelText;
  final Color labelColor;
  final bool labelBold;
  final VoidCallback? onTap;

  static String _emoji(Programme p) {
    switch (p) {
      case Programme.anc:
        return '🤰';
      case Programme.pnc:
        return '👩';
      case Programme.imci:
      case Programme.epi:
        return '👶';
      case Programme.ncd:
        return '👨';
      case Programme.tb:
        return '😷';
      case Programme.nutrition:
        return '🥦';
      case Programme.familyPlanning:
        return '👪';
      default:
        return '👤';
    }
  }

  static Color _bgColor(Programme p) {
    switch (p) {
      case Programme.anc:
      case Programme.pnc:
        return const Color(0xFFFDF2F8);
      case Programme.imci:
      case Programme.epi:
        return const Color(0xFFFEF3C7);
      case Programme.ncd:
        return const Color(0xFFFEF9EC);
      case Programme.tb:
        return const Color(0xFFEEF2FF);
      case Programme.nutrition:
      case Programme.familyPlanning:
        return const Color(0xFFF0FDF4);
      default:
        return const Color(0xFFF8FAFC);
    }
  }

  @override
  Widget build(BuildContext context) {
    final firstName = member.name.split(' ').first;
    return Padding(
      padding: const EdgeInsets.only(right: 14),
      child: GestureDetector(
        onTap: onTap,
        child: SizedBox(
          width: 56,
          child: Column(
            children: [
              Container(
                width: member.isCurrentPatient ? 46.0 : 42.0,
                height: member.isCurrentPatient ? 46.0 : 42.0,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _bgColor(member.primaryProgramme),
                  border: Border.all(color: ringColor, width: ringWidth),
                ),
                child: Center(
                  child: Text(
                    _emoji(member.primaryProgramme),
                    style: TextStyle(
                      fontSize: member.isCurrentPatient ? 20.0 : 18.0,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 5),
              Text(
                firstName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: labelBold ? FontWeight.w700 : FontWeight.w500,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                labelText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: labelBold ? FontWeight.w600 : FontWeight.w400,
                  color: labelColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

