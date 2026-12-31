import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/analytics/analytics_events.dart';
import '../../../core/analytics/visit_analytics.dart';
import '../../../core/clinical/anc_spice_labels.dart';
import '../../../core/clinical/assessment_thresholds.dart';
import '../../../core/clinical/cvd_risk_calculator.dart';
import '../../../core/clinical/other_services_referral.dart';
import '../../../core/clinical/pnc_mandatory_rules.dart';
import '../../../core/clinical/referral_evaluator.dart';
import '../../../core/constants/app_strings.dart';
import '../../../core/db/local_assessment_dao.dart';
import '../../../core/db/patient_dao.dart';
import '../../../core/telemetry/telemetry_service.dart';
import 'package:uuid/uuid.dart';
import '../../../core/config/app_config.dart';
import '../../../core/services/location_service.dart';
import '../../../core/telemetry/value_audit_dao.dart';
import '../../../core/telemetry/value_audit_entry.dart';
import '../../../core/db/pregnancy_episode_dao.dart';
import '../../../core/db/pregnancy_snapshot_dao.dart';
import 'pregnancy_outcome_snapshot_mapper.dart';
import '../../../core/debug/asr_diagnostics.dart';
import '../../../core/debug/console_log.dart';
import '../../../core/mission/mission_pregnancy_facts.dart';
import '../../../core/models/patient.dart';
import '../../../core/models/json_read.dart';
import '../../../core/models/referral.dart';
import '../../../core/risk/anc_status.dart';
import '../../../core/risk/cataract_status.dart';
import '../../../core/risk/eye_care_status.dart';
import '../../../core/risk/ncd_status.dart';
import '../../../core/risk/pnc_status.dart';
import '../../../core/risk/pregnancy_outcome_status.dart';
import '../anc/anc_visit_extraction_models.dart';
import '../anc/scanned_lmp_skip.dart';
import '../ncd/ncd_visit_extraction_models.dart';
import '../../../core/risk/pw_risk_factors.dart';
import '../../../core/time/calendar_day.dart';
import '../../referral/referral_repository.dart';
import '../../scribe/models/ai_extracted_field.dart';
import '../assessment_repository.dart';
import '../models/anc_assessment.dart';
import '../naba/naba_models.dart';
import 'canonical_visit_data.dart';
import 'childhood_visit.dart';
import 'form_config.dart';
import 'rmnch_follow_up_calculator.dart';
import 'unified_payload_mapper.dart';
import 'unified_section_rules.dart';
import 'visit_summary_details.dart';
import 'vitals_trend.dart';
import '../../../core/i18n/app_date_format.dart';

/// Manages in-progress canonical form state for a single visit.
///
/// Autosaves field changes to [assessment_draft] via [AssessmentDraftDao].
/// On submit, decomposes to per-programme payloads and enqueues as
/// [local_assessments] rows for offline sync.
class UnifiedFormNotifier extends ChangeNotifier {
  UnifiedFormNotifier({
    required String encounterId,
    required String patientId,
    required List<String> activeFormTypes,
    required AssessmentDraftDao draftDao,
    required AssessmentRepository assessmentRepo,
    required PatientDao patientDao,
    required PregnancySnapshotDao pregnancySnapshotDao,
    required PregnancyEpisodeDao pregnancyEpisodeDao,
    String? memberId,
    String? householdId,
    String? villageId,
    int householdMemberLocalId = 0,
    String? pregnancyEpisodeId,
    String? defaultReferralSiteId,
    ReferralRepository? referralRepo,
    TelemetryService? telemetryService,
    ValueAuditDao? valueAuditDao,
    bool rejectImplausibleScannedLmp = AppConfig.ancScanRejectImplausibleLmp,
  }) : _rejectImplausibleScannedLmp = rejectImplausibleScannedLmp,
       _encounterId = encounterId,
       _patientId = patientId,
       _activeFormTypes = activeFormTypes,
       _draftDao = draftDao,
       _assessmentRepo = assessmentRepo,
       _patientDao = patientDao,
       _pregnancySnapshotDao = pregnancySnapshotDao,
       _pregnancyEpisodeDao = pregnancyEpisodeDao,
       _memberId = memberId,
       _householdId = householdId,
       _villageId = villageId,
       _householdMemberLocalId = householdMemberLocalId,
       _pregnancyEpisodeId = pregnancyEpisodeId,
       _defaultReferralSiteId = defaultReferralSiteId,
       _referralRepo = referralRepo,
       _telemetryService = telemetryService,
       _valueAuditDao = valueAuditDao;

  final String _encounterId;
  final String _patientId;
  final List<String> _activeFormTypes;
  final AssessmentDraftDao _draftDao;
  final AssessmentRepository _assessmentRepo;
  final PatientDao _patientDao;
  final PregnancySnapshotDao _pregnancySnapshotDao;
  final PregnancyEpisodeDao _pregnancyEpisodeDao;
  final String? _memberId;
  final String? _householdId;
  final String? _villageId;
  final int _householdMemberLocalId;
  final String? _pregnancyEpisodeId;
  final String? _defaultReferralSiteId;
  final ReferralRepository? _referralRepo;

  /// Both optional so existing callers and tests construct unchanged. When
  /// either is absent the visit simply emits no telemetry — a missing metric
  /// must never be able to affect a clinical submit.
  final TelemetryService? _telemetryService;

  /// Field ids the screen is currently rendering, and how many refs it laid
  /// out in total. Pushed by [UnifiedFormScreen] rather than re-derived here:
  /// visibility depends on progressive-disclosure state only the screen
  /// evaluates. Assigned without notifying — it is read at submit, never
  /// rendered, so waking listeners from a build would only risk a loop.
  Set<String> _visibleFieldIds = const {};
  int _renderedFieldCount = 0;

  /// Programmes whose sections the screen actually laid out. Not always the
  /// same as [_activeFormTypes]: `activeSections` also renders *enrolled*
  /// form types, so a combined visit can show eye-care or NCD sections that
  /// the active list doesn't name. Needed so `libraryTotal` spans the same
  /// programmes as `renderedTotal` — otherwise "fields rendered" can exceed
  /// "fields in form", which reads as a miscount.
  Set<String> _renderedFormTypes = const {};

  void setRenderedFieldStats({
    required Set<String> visibleFieldIds,
    required int renderedTotal,
    Set<String> renderedFormTypes = const {},
  }) {
    _visibleFieldIds = visibleFieldIds;
    _renderedFieldCount = renderedTotal;
    _renderedFormTypes = renderedFormTypes;
  }

  DateTime? _lmpDate;
  DateTime? _eddDate;
  int? _gestationalWeeks;

  /// LMP date loaded from patient raw JSON at init.
  DateTime? get lmpDate => _lmpDate;

  ScannedLmpSkip? _lastScanLmpSkip;

  /// Why the last [applyScannedAncVisit] left the PW Profile LMP unfilled, or
  /// null when it was applied, not applicable or SK-entered.
  ScannedLmpSkip? get lastScanLmpSkip => _lastScanLmpSkip;

  List<ScannedLmpWarning> _lastScanLmpWarnings = const [];

  /// The checks the LMP filled in by the last [applyScannedAncVisit] failed;
  /// empty when it passed them or was not filled in.
  List<ScannedLmpWarning> get lastScanLmpWarnings => _lastScanLmpWarnings;

  List<ScannedLmpWarning> _scannedLmpFieldWarnings = const [];

  /// The checks failed by the scanned LMP now in the `lmp` field, shown under
  /// the field until the SK changes the date. Unlike [lastScanLmpWarnings] it
  /// outlives a later scan that leaves the field alone (LMP not read, or
  /// rejected), since the date it warns about is still there.
  List<ScannedLmpWarning> get scannedLmpFieldWarnings =>
      _scannedLmpFieldWarnings;

  /// Whether a scanned LMP that disagrees with the card's EDD is rejected
  /// rather than filled in with a warning
  /// ([AppConfig.ancScanRejectImplausibleLmp]). A too-recent or too-old LMP is
  /// always rejected.
  final bool _rejectImplausibleScannedLmp;

  /// Estimated delivery date (LMP + 280 days).
  DateTime? get eddDate => _eddDate;

  /// Gestational weeks loaded from patient raw JSON at init.
  int? get gestationalWeeks => _gestationalWeeks;

  /// Gestational age for the ANC rules, with the part week kept (Spice).
  /// The form stores GA only as display text (`gestationalWeek`), so the
  /// value comes from the LMP; form ids are a last fallback.
  double? get ancGestationalAgeWeeks =>
      AncSpiceRules.gestationalAgeWeeks(
        lmp: _lmpDate,
        wholeWeeks: _gestationalWeeks,
      ) ??
      _toDouble(_data.getValue('gestationalAge')) ??
      _toDouble(_data.getValue('gestationalWeeks'));

  /// This ANC visit's 1-based number, once assigned.
  int? get _ancVisitNumber => _toDouble(
        _data.getValue('ancVisitNumber') ?? _data.getValue('visitNo'),
      )?.toInt();

  /// ANC visits saved before this one (Spice `pregnancyDetail.ancVisitNo`).
  int? get _previousAncVisits => switch (_ancVisitNumber) {
        final n? => n - 1,
        null => null,
      };

  CanonicalVisitData _data = const CanonicalVisitData();
  bool _submitting = false;
  String? _submitError;
  Set<String> _validationErrors = const {};

  /// Debounces [_saveDraft] so rapid keystrokes coalesce into one DB write
  /// instead of persisting every intermediate value (e.g. "1", "12", "120").
  Timer? _saveDraftTimer;

  bool _lastIsReferred = false;
  List<String> _lastReferredReasons = const [];
  String? _lastReferralFacility;
  List<String> _lastPwRiskFactors = const [];
  List<NabaReferralAssessment> _lastNabaReferralAssessments = const [];

  /// Provenance per fieldId — who last set the value (SK vs AI scribe).
  /// Fields never touched have no entry (treated as manual-owned once typed).
  final Map<String, FieldSource> _fieldSources = {};

  /// Verbatim transcript quote backing an AI-filled value (null when the
  /// server didn't supply one). Keyed by fieldId, AI-filled fields only.
  final Map<String, String?> _fieldSourceSegments = {};

  /// Fields where AI proposed a value but the SK had already filled them, so
  /// the proposal was rejected. Visit-scoped; see the `sk_owned` branch in
  /// [applyAiPrefill].
  final Set<String> _aiOverriddenFieldIds = {};

  /// Wall-clock bounds of the scribe session(s) that touched this form, epoch
  /// ms. Reported to telemetry as "AI Scribe Start/End Time".
  ///
  /// Earliest start and latest end across every session on the form: an SK can
  /// dictate, review, then dictate again, and the report means "when was AI
  /// listening for this visit", not "the last time it was".
  int? _scribeStartedAtMs;
  int? _scribeEndedAtMs;

  /// Rejection categories accumulated across every fill on this form.
  ///
  /// [applyAiPrefill] already computes these per call and hands them to
  /// AsrDiagnostics; accumulating them here is what lets the visit report an
  /// overall success/failure status instead of nothing at all.
  final Map<String, int> _asrRejectionCounts = {};

  /// What AI put in a field, captured the instant before the SK's first edit
  /// overwrote it. Field id -> AI's value as a string.
  ///
  /// **Clinical values.** Held only in memory during the visit and written to
  /// the PHI value-audit table at submit; never added to the telemetry
  /// payload, which stays ids-and-counts. Empty unless
  /// [AppConfig.valueAuditEnabled] — a build without that flag captures
  /// nothing at all.
  ///
  /// First edit only: an SK may edit the same field repeatedly, and AI's
  /// proposal is whatever was there before the *first* of those.
  final Map<String, String?> _aiProposedValues = {};

  /// Null in tests and in any build without the value-audit flag wired.
  final ValueAuditDao? _valueAuditDao;

  /// True once any fill applied at least one field — the difference between
  /// "AI ran and produced nothing" and "AI never ran".
  bool _anyAiFillApplied = false;

  /// When true, height was taken from a prior visit and must not be edited /
  /// re-shown — mirrors Spice readonly prefill; Flutter also hides the field.
  bool _heightLockedFromPrior = false;

  /// Android BDNCD SK: true when this patient already has a prior NCD
  /// assessment — drives follow-up-only fields (e.g. medication adherence).
  bool _isNcdFollowUp = false;

  /// Snapshot/history inputs for PNC Hb / glucose mandatory gates.
  PncMandatoryHistory _pncMandatoryHistory = PncMandatoryHistory.empty;

  /// Field library, supplied by the form screen once `field_library.json` is
  /// parsed. Used at submit time to translate stored option ids into the wire
  /// `value` codes Spice sends (see [_withWireOptionValues]), and to clear
  /// fields a condition has just hidden (see [_clearHiddenDependents]).
  Map<String, FieldDef> _fieldDefs = const {};
  Map<String, List<FieldVisibilityRule>> _visibilityRules = const {};

  /// driver fieldId → every fieldId its `condition` array targets.
  final Map<String, Set<String>> _conditionTargets = {};

  set formConfig(FormConfig config) {
    _fieldDefs = config.fields;
    _visibilityRules = config.visibilityRulesByTargetId;
    _conditionTargets.clear();
    for (final def in config.fields.values) {
      for (final condition in def.conditions) {
        _conditionTargets
            .putIfAbsent(def.id, () => <String>{})
            .add(condition.targetId);
      }
    }
  }

  /// `value` codes Spice sends (see [_withWireOptionValues]).
  set fieldDefs(Map<String, FieldDef> defs) => _fieldDefs = defs;

  CanonicalVisitData get data => _data;
  bool get submitting => _submitting;

  /// Referral result computed during the most-recent [submit] call.
  /// Read by [visit_form_screen] after submit to propagate to the Step-3 card.
  bool get lastIsReferred => _lastIsReferred;

  static const neverReferredAssessmentTypes =
      VisitSummaryDetails.neverReferredAssessmentTypes;

  /// Spice `ReferralResultGenerator.calculatePregnancyOutcomeStatus` adds
  /// this reason to every pregnancy outcome.
  static const pregnancyOutcomeReason = 'Family Planning Consult';

  static bool _isPregnancyOutcome(String type) =>
      type == 'PREGNANCY_OUTCOME' || type == 'PREGNANCYOUTCOME';

  /// The referral one saved assessment carries: only what its own programme
  /// raised, as on Android, where each assessment is saved with its own
  /// referral result — another programme's referral on the same visit must
  /// not mark it referred (the server would open a referral ticket for it).
  /// [neverReferredAssessmentTypes] (PW, FP, PO, eye care) are never
  /// referred. A pregnancy outcome still sends Spice's fixed reason
  /// ([pregnancyOutcomeReason]) with patientStatus "Recovered".
  static ({bool isReferred, List<String>? reasons}) referralForAssessment({
    required String assessmentType,
    required VisitReferral referral,
  }) {
    if (_isPregnancyOutcome(assessmentType)) {
      return (isReferred: false, reasons: const [pregnancyOutcomeReason]);
    }
    if (VisitSummaryDetails.isNeverReferred(assessmentType)) {
      return (isReferred: false, reasons: null);
    }
    final reasons = referral.reasonsByType[assessmentType];
    return (
      isReferred: referral.referredBy.contains(assessmentType),
      reasons: reasons == null || reasons.isEmpty ? null : reasons,
    );
  }

  /// Form types on this visit that the last [submit] did not save because
  /// the LMP is under 6 weeks (see [FieldVisibilityRules.savableFormTypes]).
  /// The caller must not enrol, schedule or summarise them either.
  Set<String> get lastWithheldFormTypes => _lastWithheldFormTypes;
  Set<String> _lastWithheldFormTypes = const {};

  /// Number of assessments the last [submit] saved — 0 when, for example,
  /// a PW-only visit had a too-early LMP. Nothing to schedule then.
  int get lastSavedCount => _lastSavedCount;
  int _lastSavedCount = 0;

  /// The form types a submit may save. Everything on the save path reads
  /// this, never [_activeFormTypes] directly, so a too-early pregnancy is
  /// left out of payloads, referral, NABA and the pregnancy episode alike.
  /// (Rendering, the draft and form telemetry keep [_activeFormTypes].)
  List<String> get _savedFormTypes => FieldVisibilityRules.savableFormTypes(
    activeFormTypes: _activeFormTypes,
    data: _data,
  );

  List<String> get lastReferredReasons => _lastReferredReasons;
  String? get lastReferralFacility => _lastReferralFacility;

  /// PWPROFILE risk labels for Step 3 (UHIS “Risk factors identified”).
  List<String> get lastPwRiskFactors => _lastPwRiskFactors;

  /// Per-assessment referral inputs for `naba/generate` (mirrors `_computeReferral`).
  List<NabaReferralAssessment> get lastNabaReferralAssessments =>
      _lastNabaReferralAssessments;
  String? get submitError => _submitError;
  Set<String> get validationErrors => _validationErrors;

  /// Provenance for [fieldId], or null when the field was never set.
  FieldSource? fieldSource(String fieldId) => _fieldSources[fieldId];

  /// Transcript quote backing an AI-filled [fieldId], when available.
  String? fieldSourceSegment(String fieldId) => _fieldSourceSegments[fieldId];

  /// True when height was prefilled from a prior visit and is hard-locked.
  bool get isHeightLockedFromPrior => _heightLockedFromPrior;

  /// True when a prior NCD assessment exists (SK follow-up visit).
  bool get isNcdFollowUp => _isNcdFollowUp;

  /// Loaded by [loadPncMandatoryHistory] for PNC Hb / glucose required rules.
  PncMandatoryHistory get pncMandatoryHistory => _pncMandatoryHistory;

  /// Height is locked when prefilled from a prior visit, or on ANC visit 2+
  /// (field is hidden in the UI; value is still kept for payload / BMI).
  bool _isHeightLocked() {
    if (_heightLockedFromPrior) return true;
    final visitNo =
        _asInt(_data.getValue('ancVisitNumber')) ??
        _asInt(_data.getValue('visitNo'));
    return visitNo != null && visitNo > 1;
  }

  /// Resolves which ANC visit is currently being recorded, for the card-scan
  /// button — which needs this *during* data entry, not just at [submit]
  /// time (where `ancVisitNumber` is normally first assigned, from the same
  /// `_pregnancySnapshotDao.nextAncVisitNo` counter). A pure read: it does
  /// not persist anything, so calling it here does not disturb or duplicate
  /// the assignment [submit] does later in the same visit.
  Future<int> resolveCurrentAncVisitNumber() async {
    final existing =
        _asInt(_data.getValue('ancVisitNumber')) ??
        _asInt(_data.getValue('visitNo'));
    if (existing != null) return existing;
    final localId = await _localPatientId();
    return _pregnancySnapshotDao.nextAncVisitNo(localId, memberId: _memberId);
  }

  /// Resolves which NCD visit is currently being recorded, for the card-scan
  /// button — same "pure read, safe to call mid-visit" reasoning as
  /// [resolveCurrentAncVisitNumber], but NCD has no dedicated server-synced
  /// visit counter (`PregnancySnapshotDao` is pregnancy-episode-scoped, not
  /// applicable here) — see
  /// `AssessmentRepository.priorNcdVisitCount`'s doc comment.
  Future<int> resolveCurrentNcdVisitNumber() async {
    return 1 +
        await _assessmentRepo.priorNcdVisitCount(
          _patientId,
          alsoId: await _localPatientId(),
        );
  }

  int? _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  /// All AI-populated fields still pending SK review (drives banner count).
  int get aiPendingCount =>
      _fieldSources.values.where((s) => s == FieldSource.aiPending).length;

  /// FHIR encounter id for this visit.
  String get encounterId => _encounterId;

  /// FHIR patient id for this visit (empty when unknown). Exposed so the
  /// vitals-trend card can look up prior-visit history.
  String get patientId => _patientId;

  /// Household-member id for this visit, when it differs from [patientId].
  /// Pregnancy snapshot rows are sometimes keyed by it.
  String? get memberId => _memberId;

  /// Loads prior ANC visit snapshots for the vitals-trend card, oldest-first.
  Future<List<VisitVitals>> ancVitalsHistory() async => _assessmentRepo
      .ancVitalsHistory(_patientId, alsoId: await _localPatientId());

  /// ANC visits already on file for this patient (local + synced history).
  Future<int> priorAncVisitCount() async => _assessmentRepo.priorAncVisitCount(
    _patientId,
    alsoId: await _localPatientId(),
  );

  /// Returns the most-recent weight (kg) recorded for this patient from ANY
  /// prior visit, or `null` when no prior weight exists.
  Future<double?> lastRecordedWeight() async {
    final aliases = await _patientAliasIds();
    return _assessmentRepo.lastRecordedWeight(
      _patientId,
      extraIds: aliases,
      memberId: _memberId,
    );
  }

  /// Returns the most-recent height (cm) recorded for this patient from ANY
  /// prior visit, or `null` when no prior height exists.
  Future<double?> lastRecordedHeight() async {
    final aliases = await _patientAliasIds();
    return _assessmentRepo.lastRecordedHeight(
      _patientId,
      extraIds: aliases,
      memberId: _memberId,
    );
  }

  /// Pre-seeds height and weight from the patient's most-recent prior ANC,
  /// NCD, or Cataract assessment when those fields are not yet filled in this
  /// visit. Called after [loadDraft] so a saved draft always wins over
  /// historical values. Height and weight are resolved independently (latest
  /// non-empty value for each field).
  ///
  /// When a prior height exists, the field is hard-locked (and hidden on
  /// NCD/cataract/ANC) even if a draft already held the value.
  Future<void> preloadBiometrics() async {
    var changed = false;
    final aliases = await _patientAliasIds();
    final priorHeight = await _assessmentRepo.lastRecordedHeight(
      _patientId,
      extraIds: aliases,
      memberId: _memberId,
    );
    if (priorHeight != null) {
      if (_isBlankField(_data.getValue('height'))) {
        _setPrefilled('height', priorHeight);
        changed = true;
      }
      if (!_heightLockedFromPrior) {
        _heightLockedFromPrior = true;
        changed = true;
      }
    }
    if (_isBlankField(_data.getValue('weight'))) {
      final w = await _assessmentRepo.lastRecordedWeight(
        _patientId,
        extraIds: aliases,
        memberId: _memberId,
      );
      if (w != null) {
        _setPrefilled('weight', w);
        changed = true;
      }
    }
    // Resolve SK follow-up early so ncdSymptomsMedication visibility matches
    // Android BDNCD (shown only when prior NCD history exists).
    final priorNcd = await _assessmentRepo.hasPriorNcdAssessment(
      _patientId,
      extraIds: aliases,
    );
    if (priorNcd != _isNcdFollowUp) {
      _isNcdFollowUp = priorNcd;
      changed = true;
    }
    if (changed) {
      _recomputeBmi();
      notifyListeners();
    }
  }

  /// Local PK + server patient id + member id — assessments / history may be
  /// keyed by any of these depending on sync path.
  Future<List<String>> _patientAliasIds() async {
    final ids = <String>{};
    if (_patientId.isNotEmpty) ids.add(_patientId);
    final memberId = _memberId?.trim();
    if (memberId != null && memberId.isNotEmpty) ids.add(memberId);
    try {
      final patient = await _patientDao.byAnyId(_patientId);
      if (patient != null) {
        if (patient.id.isNotEmpty) ids.add(patient.id);
        final serverId = patient.patientId?.trim();
        if (serverId != null && serverId.isNotEmpty) ids.add(serverId);
      }
    } catch (_) {}
    return ids.toList(growable: false);
  }

  static bool _isBlankField(dynamic value) {
    if (value == null) return true;
    if (value is String && value.trim().isEmpty) return true;
    return false;
  }

  /// Pre-fills `pregnantWomanExistingIllness` and `pregnantWomanOnTreatment`
  /// from the most recent prior ANC assessment. Only seeds when the SK has not
  /// already entered a value (i.e., field is null in current data).
  Future<void> preloadAncMedicalHistory() async {
    if (_data.getValue('pregnantWomanExistingIllness') != null) return;
    final prior = await _assessmentRepo.lastAncIllnessData(
      _patientId,
      alsoId: await _localPatientId(),
    );
    if (prior == null) return;
    var changed = false;
    for (final entry in prior.entries) {
      if (_data.getValue(entry.key) == null) {
        _setPrefilled(entry.key, entry.value);
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// Pre-fills stable ANC obstetric history fields: previousPregnancyComplications,
  /// ttTdCompleted, facilityIdentifiedForDelivery.
  Future<void> preloadAncChronic() async {
    final prior = await _assessmentRepo.lastAncChronicData(
      _patientId,
      alsoId: await _localPatientId(),
    );
    if (prior == null) return;
    var changed = false;
    for (final entry in prior.entries) {
      if (_data.getValue(entry.key) == null) {
        _setPrefilled(entry.key, entry.value);
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// Prefill ANC/PW fields from the local pregnancy episode snapshot
  /// (Spice `PregnancyDetail` continuity). Does not overwrite SK-entered values.
  Future<void> preloadFromPregnancySnapshot() async {
    PregnancySnapshotRow? snap;
    try {
      snap = await _pregnancySnapshotForPatient();
    } catch (e) {
      debugPrint('[PregnancySnapshot] preload skipped: $e');
      return;
    }
    if (snap == null) return;

    var changed = false;
    void putIfEmpty(String key, dynamic value) {
      if (value == null) return;
      if (_data.getValue(key) != null) return;
      _setPrefilled(key, value);
      changed = true;
    }

    putIfEmpty('gravida', snap.gravida);
    putIfEmpty('parity', snap.parity);
    putIfEmpty('livingChildren', snap.livingChildren);
    putIfEmpty('ageOfLastChild', snap.ageOfLastChild);
    putIfEmpty('pregnancyTest', snap.pregnancyTest);
    putIfEmpty(
      'previousPregnancyComplications',
      PregnancySnapshotRow.decodeJsonList(snap.previousPregnancyComplications),
    );
    putIfEmpty(
      'pregnantWomanExistingIllness',
      PregnancySnapshotRow.decodeJsonList(snap.existingIllness),
    );
    putIfEmpty(
      'pregnantWomanOnTreatment',
      PregnancySnapshotRow.decodeJsonList(snap.onTreatment),
    );
    putIfEmpty('ttTdCompleted', snap.ttTdCompleted);
    putIfEmpty(
      'facilityIdentifiedForDelivery',
      snap.facilityIdentifiedForDelivery,
    );
    // Spice PregnancyDetail.ancWeight — prior ANC weight for visit 2+.
    // Fallback when assessment-history lookup missed the dual patient-id path.
    putIfEmpty('weight', snap.ancWeight);

    // Seed in-memory GA from snapshot LMP when not already set (same-page
    // LMP edit wins via _applyPwProfileLmpChange).
    if (_gestationalWeeks == null && snap.lmpDate != null) {
      _lmpDate = DateTime.fromMillisecondsSinceEpoch(snap.lmpDate!);
      if (snap.eddDate != null) {
        _eddDate = DateTime.fromMillisecondsSinceEpoch(snap.eddDate!);
      }
      _gestationalWeeks = snap.gestationalWeeksFromLmp;
      changed = true;
    }

    if (changed) {
      // Weight may have arrived from ancWeight after height prefill.
      _recomputeBmi();
      notifyListeners();
    }
  }

  /// Pre-fills stable NCD diagnosis/medication/lifestyle fields:
  /// isBeforeHtnDiagnosis, medicationFrequencyBp, isBeforeDiabetesDiagnosis,
  /// medicationFrequencyBg, isRegularSmoker.
  Future<void> preloadNcdChronic() async {
    if (_data.getValue('isBeforeHtnDiagnosis') != null) return;
    final prior = await _assessmentRepo.lastNcdChronicData(_patientId);
    if (prior == null) return;
    var changed = false;
    for (final entry in prior.entries) {
      if (_data.getValue(entry.key) == null) {
        _setPrefilled(entry.key, entry.value);
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// Pre-fills stable PNC Mother history fields: gravida, parity,
  /// livingChildren, and comorbidity/treatment flags.
  ///
  /// Always fills missing keys (do not early-return on gravida): visit 2+
  /// hides HTN/DM radios but still needs their prefilled values in data for
  /// payload / referral (Android `setPncIllnessValue` after hide).
  Future<void> preloadPncMotherChronic() async {
    final prior = await _assessmentRepo.lastPncMotherChronicData(_patientId);
    if (prior == null) return;
    var changed = false;
    for (final entry in prior.entries) {
      if (_data.getValue(entry.key) == null) {
        _setPrefilled(entry.key, entry.value);
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// Loads ANC/PNC history used by [PncMandatoryRules] (first-PNC-no-ANC,
  /// prior anemia, prior high sugar). Call after chronic prefill.
  Future<void> loadPncMandatoryHistory() async {
    if (!_activeFormTypes.contains('pncMother')) return;
    final snap = await _pregnancySnapshotForPatient();
    final illness = await _assessmentRepo.lastPncIllnessFlags(_patientId);
    final ancAnemia = await _assessmentRepo.hadAnemiaDuringPregnancy(
      _patientId,
    );

    bool isYes(Object? v) {
      if (v is bool) return v;
      final s = v?.toString().trim().toLowerCase() ?? '';
      return s == 'yes' || s == 'true' || s == '1';
    }

    final existing =
        PregnancySnapshotRow.decodeJsonList(snap?.existingIllness) ?? const [];
    final dmFromSnap = existing.any((e) {
      final s = e.toLowerCase();
      return s.contains('dm') || s.contains('gdm') || s.contains('diabetes');
    });

    final highSugar = illness?['bloodSugar'];
    _pncMandatoryHistory = PncMandatoryHistory(
      pncVisitNumber: (snap?.pncVisitNo ?? 0) + 1,
      ancVisitCount: snap?.ancVisitNo ?? 0,
      hadAnemiaDuringPregnancy: ancAnemia,
      priorPncAnemiaLevel: illness?['anemia']?.toString(),
      priorPncHighBloodSugar:
          highSugar == true || highSugar?.toString().toLowerCase() == 'true',
      knownDmOrGdmFromHistory:
          dmFromSnap ||
          isYes(illness?['dmPatient']) ||
          isYes(illness?['gdmPatient']),
    );
    debugPrint(
      '[PncMandatory] visit=${_pncMandatoryHistory.pncVisitNumber} '
      'anc=${_pncMandatoryHistory.ancVisitCount} '
      'ancAnemia=${_pncMandatoryHistory.hadAnemiaDuringPregnancy} '
      'priorAnemia=${_pncMandatoryHistory.priorPncAnemiaLevel} '
      'priorHighSugar=${_pncMandatoryHistory.priorPncHighBloodSugar} '
      'knownDm=${_pncMandatoryHistory.knownDmOrGdmFromHistory}',
    );
    notifyListeners();
  }

  /// Pre-fills stable Family Planning fields: familyPlanningMethods,
  /// desireForChildrenInFuture, numberOfLivingChildren.
  Future<void> preloadFpChronic() async {
    if (_data.getValue('familyPlanningMethods') != null) return;
    final prior = await _assessmentRepo.lastFpData(_patientId);
    if (prior == null) return;
    var changed = false;
    for (final entry in prior.entries) {
      if (_data.getValue(entry.key) == null) {
        _setPrefilled(entry.key, entry.value);
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// Marks the given field IDs as having validation errors and notifies
  /// listeners so the form can highlight them.
  void setValidationErrors(Set<String> errors) {
    _validationErrors = errors;
    notifyListeners();
  }

  /// Removes [fieldIds] from the canonical data — used right before submit
  /// to strip stale values for fields that are no longer visible (e.g. the
  /// SK entered Parity, then changed Gravida back to 1, hiding Parity).
  /// Without this, a value the SK can no longer see or edit would still be
  /// included in the submitted payload. See [FieldVisibilityRules] in
  /// unified_section_rules.dart — the caller (unified_form_screen.dart)
  /// computes which fields are currently hidden using the same rules the
  /// form itself renders with.
  void clearFields(Set<String> fieldIds) {
    if (fieldIds.isEmpty) return;
    _data = _data.removeFields(fieldIds);
    _saveDraft();
    notifyListeners();
  }

  /// Load existing draft from DB on screen init.
  ///
  /// Merges draft values ON TOP of any values already in [_data] (e.g. triage
  /// pre-fills seeded before this call).  This means the draft wins for any
  /// field it contains, but triage-derived defaults are preserved for fields
  /// not yet saved in the draft.
  Future<void> loadDraft() async {
    final row = await _draftDao.getDraft(_encounterId);
    if (row == null) return;
    try {
      final map = jsonDecode(row.fieldValues) as Map<String, dynamic>;
      _data = _data.merge(CanonicalVisitData(map));
      _restoreFieldSources(row.fieldSources);
      // Recompute EDD / GA from stored LMP (Android LMP callback parity).
      final draftLmp = _data.getValue('lmp');
      if (draftLmp != null) {
        _applyPwProfileLmpChange(draftLmp);
      }
      notifyListeners();
    } catch (e) {
      debugPrint('[UnifiedForm] draft parse error: $e');
    }
  }

  /// Stamps `daysSinceDelivery` from PO `dateOfDelivery` or the pregnancy
  /// snapshot so follow-up banding and PNC gaps match Android.
  Future<void> seedDaysSinceDeliveryIfNeeded() async {
    if (!_activeFormTypes.contains('pncMother')) return;
    if (_data.getValue('daysSinceDelivery') != null) return;
    final snap = await _pregnancySnapshotForPatient();
    final days = UnifiedPayloadMapper.computeDaysSinceDelivery(
      _data,
      snapshotDeliveryDateMillis: snap?.deliveryDateMillis,
    );
    if (days == null) return;
    _setDerived('daysSinceDelivery', days);
    debugPrint('[PncDays] seeded daysSinceDelivery=$days patient=$_patientId');
    notifyListeners();
  }

  /// Android RMNCH summary auto-fills next follow-up; seed when empty so the
  /// SK does not enter it manually. Draft / SK edits always win.
  ///
  /// ANC (community): today + 28 days
  /// (`AssessmentRMNCHSummaryFragment.bindAncSummary`).
  /// PNC mother: bands from `daysSinceDelivery` when that field is set.
  void seedRmnchFollowUpIfNeeded() {
    final existing = _data.getValue('followUpVisit');
    if (existing != null && existing.toString().trim().isNotEmpty) return;

    DateTime? next;
    if (_activeFormTypes.contains('anc')) {
      next = RmnchFollowUpCalculator.ancCommunityDefault();
    } else if (_activeFormTypes.contains('pncMother')) {
      final days = int.tryParse(
        _data.getValue('daysSinceDelivery')?.toString() ?? '',
      );
      if (days != null) {
        next = RmnchFollowUpCalculator.pncFromDaysSinceDelivery(days);
      }
    }
    if (next == null) return;

    final iso = RmnchFollowUpCalculator.toFormDate(next);
    debugPrint(
      '[FollowUp] auto-seed followUpVisit=$iso '
      '(forms=$_activeFormTypes)',
    );
    _setDerived('followUpVisit', iso);
    notifyListeners();
    _saveDraft();
  }

  /// Restores AI-provenance marking persisted with the draft so restored
  /// AI-filled values are still visibly "AI-filled — verify" rather than
  /// indistinguishable from SK-typed entries.
  void _restoreFieldSources(String? raw) {
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final sources = decoded['sources'] as Map<String, dynamic>? ?? const {};
      final segments = decoded['segments'] as Map<String, dynamic>? ?? const {};
      for (final entry in sources.entries) {
        final source = FieldSource.values
            .where((s) => s.name == entry.value)
            .firstOrNull;
        if (source != null) _fieldSources[entry.key] = source;
      }
      for (final entry in segments.entries) {
        _fieldSourceSegments[entry.key] = entry.value as String?;
      }
      final overridden = decoded['aiOverridden'];
      if (overridden is List) {
        _aiOverriddenFieldIds.addAll(overridden.map((e) => e.toString()));
      }
    } catch (e) {
      debugPrint('[UnifiedForm] field-sources parse error: $e');
    }
  }

  /// Load LMP and EDD for this ANC visit.
  ///
  /// Priority order:
  /// 1. Pregnancy snapshot (`lmp_date` / `edd_date`) written at sync / enroll
  ///    (patientId, then [memberId] if dates still missing).
  /// 2. Optional seed from VisitFlow (already resolved from the same snapshot).
  /// 3. LMP from server-synced past ANC assessments via
  ///    [AssessmentRepository.lmpDateFromHistory].
  /// 4. Nested-aware patient rawJson (bulk member DTO / pregnancyDetails).
  Future<void> loadPregnancyData({
    DateTime? seedLmp,
    DateTime? seedEdd,
    int? seedWeeks,
  }) async {
    try {
      DateTime? lmp;
      DateTime? edd;
      int? weeks;
      var source = 'none';

      // ── 1. Prefer pregnancy snapshot (stable per-patient store) ───────────
      final snap = await _pregnancySnapshotForPatient();
      debugPrint(
        '[LMP] load patient=$_patientId member=$_memberId snapshot='
        '${snap == null ? "missing" : "hit"} '
        'lmpMs=${snap?.lmpDate} eddMs=${snap?.eddDate}',
      );
      if (snap?.lmpDate != null) {
        lmp = DateTime.fromMillisecondsSinceEpoch(snap!.lmpDate!);
        weeks = DateTime.now().difference(lmp).inDays ~/ 7;
        source = 'snapshot.lmp';
      } else if (snap?.eddDate != null) {
        edd = DateTime.fromMillisecondsSinceEpoch(snap!.eddDate!);
        lmp = edd.subtract(
          const Duration(days: FieldVisibilityRules.eddOffsetDays),
        );
        weeks = DateTime.now().difference(lmp).inDays ~/ 7;
        source = 'snapshot.edd→lmp';
      }
      if (snap?.eddDate != null) {
        edd ??= DateTime.fromMillisecondsSinceEpoch(snap!.eddDate!);
      }

      // ── 2. Seed from VisitFlow (already resolved before Step 2 mounts) ───
      if (lmp == null && seedLmp != null) {
        lmp = seedLmp;
        weeks = DateTime.now().difference(lmp).inDays ~/ 7;
        source = 'visitFlow.seedLmp';
      }
      if (edd == null && seedEdd != null) {
        edd = seedEdd;
        if (lmp == null) {
          lmp = edd.subtract(const Duration(days: 280));
          weeks = DateTime.now().difference(lmp).inDays ~/ 7;
          source = 'visitFlow.seedEdd';
        }
      }
      if (lmp == null && seedWeeks != null && seedWeeks > 0) {
        weeks = seedWeeks;
        lmp = DateTime.now().subtract(Duration(days: seedWeeks * 7));
        source = 'visitFlow.seedWeeks';
      }

      // ── 3. Fallback: scan server-synced ANC assessment history ────────────
      if (lmp == null) {
        debugPrint('[LMP] load snapshot empty — trying assessment history');
        lmp = await _assessmentRepo.lmpDateFromHistory(_patientId);
        if (lmp != null) {
          weeks = DateTime.now().difference(lmp).inDays ~/ 7;
          source = 'assessmentHistory';
        }
      }

      // ── 4. Fallback: patient rawJson (flatten nested pregnancy DTOs) ─────
      if (lmp == null) {
        final patient = await _patientDao.byAnyId(_patientId);
        if (patient == null) {
          debugPrint('[LMP] load patient $_patientId not found in DB');
        }
        if (patient != null) {
          try {
            final json = jsonDecode(patient.rawJson) as Map<String, dynamic>;
            final flat = _flattenPregnancyRaw(json);
            debugPrint(
              '[LMP] load rawJson keys lmp=${flat['lmpDate']} '
              'lastMenstrualPeriod=${flat['lastMenstrualPeriod']} '
              'ga=${flat['gestationalWeeks'] ?? flat['gestationalAge']}',
            );
            lmp = JsonRead.firstDateTime(flat, const [
              'lmpDate',
              'lastMenstrualPeriod',
              'lastMenstrualPeriodDate',
              'lmp',
              'lmpValue',
              'menstrualDate',
              'lastPeriodDate',
            ]);
            if (lmp != null) {
              weeks = DateTime.now().difference(lmp).inDays ~/ 7;
              source = 'patient.rawJson';
            } else {
              for (final key in const [
                'gestationalWeeks',
                'gestationalAge',
                'gaWeeks',
                'weeksPregnant',
              ]) {
                final v = flat[key];
                int? w;
                if (v is int) w = v;
                if (v is num) w = v.toInt();
                if (v is String) w = int.tryParse(v);
                if (w != null && w > 0 && w < 45) {
                  weeks = w;
                  lmp = DateTime.now().subtract(Duration(days: w * 7));
                  source = 'patient.$key';
                  break;
                }
              }
            }
            edd ??= JsonRead.firstDateTime(flat, const [
              'estimatedDeliveryDate',
              'edd',
              'eddDate',
            ]);
          } catch (_) {}
        }
      }

      edd ??= lmp?.add(const Duration(days: 280));
      _lmpDate = lmp;
      _eddDate = edd;
      _gestationalWeeks = weeks;
      debugPrint(
        '[LMP] card data READY source=$source showLmp=${lmp != null} '
        'lmp=$lmp weeks=$weeks edd=$edd',
      );
      notifyListeners();
    } catch (e) {
      debugPrint('[LMP] load FAILED: $e');
    }
  }

  /// Flatten nested pregnancy DTOs so LMP/EDD keys are readable at top level.
  static Map<String, dynamic> _flattenPregnancyRaw(Map<String, dynamic> raw) {
    final flat = <String, dynamic>{...raw};
    for (final sub in const [
      'pregnancyDetails',
      'pregnancyDetail',
      'pwProfile',
      'pregnancyProfile',
      'obstetricHistory',
      'observations',
      'assessmentDetails',
      'pregnancyInfos',
    ]) {
      final nested = raw[sub];
      if (nested is Map) {
        for (final e in nested.entries) {
          flat.putIfAbsent(e.key.toString(), () => e.value);
        }
      } else if (nested is List) {
        for (final item in nested) {
          if (item is! Map) continue;
          for (final e in item.entries) {
            flat.putIfAbsent(e.key.toString(), () => e.value);
          }
        }
      }
    }
    return flat;
  }

  /// Update a single field and autosave draft.
  ///
  /// When `height` or `weight` changes, BMI is automatically recomputed and
  /// stored under the `bmi` field so the `_InfoLabelField` stays in sync.
  void updateField(String fieldId, dynamic value) {
    if (fieldId == 'height' && _isHeightLocked()) {
      debugPrint('[UnifiedForm] height locked — ignoring edit');
      return;
    }
    final valueType = value?.runtimeType ?? 'null';
    if (value is List) {
      ConsoleLog.step('[FormField] $fieldId (List[${value.length}]) = $value');
    } else {
      ConsoleLog.step('[FormField] $fieldId ($valueType) = $value');
    }
    // Before the write: the value still in the field IS AI's proposal, and
    // this is the only moment it can be read.
    _captureAiValueBeforeFirstEdit(fieldId);
    _data = _data.setValue(fieldId, value);
    // SK edit of an AI-filled value → aiModified (audit trail keeps the AI
    // origin); any other SK entry → manual. Either way the field is now
    // SK-owned and later AI extractions must never overwrite it.
    final priorSource = _groupSourceFor(fieldId);
    // `aiModified` counts as AI-origin too, not just `aiPending`. Recognising
    // only `aiPending` meant the FIRST edit of an AI-filled field set
    // `aiModified` correctly and every edit after it saw a non-aiPending
    // source and fell through to `manual` — silently converting a correction
    // into manual entry. On a real handset `temperature` was edited 12 times
    // and reported as manual; the same downgrade hit any second edit within a
    // mirror group, because propagation leaves the whole group `aiModified`.
    final aiOrigin =
        priorSource == FieldSource.aiPending ||
        priorSource == FieldSource.aiModified;
    final scanOrigin =
        priorSource == FieldSource.scanPending ||
        priorSource == FieldSource.scanModified;
    _fieldSources[fieldId] = aiOrigin
        ? FieldSource.aiModified
        : scanOrigin
        ? FieldSource.scanModified
        : FieldSource.manual;
    if (fieldId == 'height' || fieldId == 'weight') {
      _recomputeBmi();
    }
    // Android AssessmentPregnantWomenRegistrationFragment: LMP drives EDD,
    // gestational week labels, and clears obstetric fields when too early.
    if (fieldId == 'lmp') {
      _scannedLmpFieldWarnings = const [];
      _applyPwProfileLmpChange(value);
    }
    // Android resets on-treatment when existing illness changes.
    if (fieldId == 'pregnantWomanExistingIllness') {
      _data = _data.setValue('pregnantWomanOnTreatment', null);
    }
    // Combined PO+PNC: picking dateOfDelivery drives daysSinceDelivery + follow-up.
    if (fieldId == 'dateOfDelivery' && _activeFormTypes.contains('pncMother')) {
      final days = UnifiedPayloadMapper.computeDaysSinceDelivery(_data);
      if (days != null) {
        _data = _data.setValue('daysSinceDelivery', days);
        final next = RmnchFollowUpCalculator.pncFromDaysSinceDelivery(days);
        _data = _data.setValue(
          'followUpVisit',
          RmnchFollowUpCalculator.toFormDate(next),
        );
      }
    }
    // PNC summary recalculates follow-up when days-since-delivery changes.
    if (fieldId == 'daysSinceDelivery' &&
        _activeFormTypes.contains('pncMother')) {
      final days = int.tryParse(value?.toString() ?? '');
      if (days != null) {
        final next = RmnchFollowUpCalculator.pncFromDaysSinceDelivery(days);
        _data = _data.setValue(
          'followUpVisit',
          RmnchFollowUpCalculator.toFormDate(next),
        );
      }
    }
    // Cross-programme BP sync: NCD uses `bpLogDetails` list; ANC/PNC use
    // flat systolic/diastolic/pulse. Keep both shapes aligned so filling
    // either widget updates the other (pulse already did this; sys/dia
    // were missing — SK reported only pulse mirrored).
    _mirrorBpAcrossProgrammes(fieldId, value);
    // Aliases must carry the provenance of the field acted on — see
    // [_propagateSourceToMirrors] for the correction-loss this fixes.
    _propagateSourceToMirrors(fieldId);
    // Cross-programme BG sync: NCD/ANC BloodGlucoseEntry uses
    // glucoseType + glucose; PNC (and legacy ANC) use bloodSugar +
    // fastingBloodSugar/randomBloodSugar (and bloodSugarFasting/
    // bloodSugarRandom). Keep both vocabularies aligned for ANC+NCD and
    // PNC+NCD combined visits.
    _mirrorGlucoseAcrossProgrammes(fieldId, value);
    _propagateSourceToMirrors(fieldId);
    if (fieldId == 'liveBirthNumbers') {
      _resizeNewbornDetails(value);
    }
    if (fieldId == 'deliveryOutcomeType') {
      debugPrint(
        '[DeliveryOutcome] updateField deliveryOutcomeType=$value → notifyListeners',
      );
      _resetPregnancyOutcomeBranches(value?.toString());
    }
    if (fieldId == 'timeOfDeath') {
      if (value?.toString() == 'beforeDelivery') {
        // Death before delivery hides the whole delivery-outcome branch.
        _clearPregnancyOutcomeFields(_deliveryOutcomeFieldIds);
        _data = _data.setValue('newbornDetails', null);
      } else {
        // Death during/after delivery re-opens delivery + baby cards.
        _resizeNewbornDetails(_data.getValue('liveBirthNumbers'));
      }
    }
    _clearHiddenDependents(fieldId);
    notifyListeners();
    _saveDraft();
  }

  /// Drops the values of every field this edit has just hidden, then cascades
  /// into their own dependents.
  ///
  /// Android `FormGenerator.setViewVisibility(resetValue = true)` calls
  /// `resetChildViews` whenever a `condition` hides a view, so a de-selected
  /// branch leaves nothing behind. Without this, switching Eye Test Outcome
  /// from Presbyopia to No Problem would hide the glasses chain but still
  /// submit the Glass Power / Type of Glass / Type of Frame answers.
  void _clearHiddenDependents(String driverId, [Set<String>? seen]) {
    final targets = _conditionTargets[driverId];
    if (targets == null) return;
    final visited = seen ?? <String>{driverId};
    for (final targetId in targets) {
      if (!visited.add(targetId)) continue;
      if (_visibleByConditionRules(targetId)) continue;
      if (_data.getValue(targetId) != null) {
        _data = _data.removeFields({targetId});
        _fieldSources.remove(targetId);
        _fieldSourceSegments.remove(targetId);
        _aiOverriddenFieldIds.remove(targetId);
      }
      _clearHiddenDependents(targetId, visited);
    }
  }

  /// The `condition`-rule half of [FieldVisibilityRules.isFieldVisible].
  ///
  /// Fields with no rule targeting them are reported visible so the
  /// programme-specific gates evaluated in the widget layer (ANC gestational
  /// age, PW profile LMP, obstetric chain) are never second-guessed here —
  /// those hide fields without a de-selected driver to clear them.
  bool _visibleByConditionRules(String fieldId) {
    // The Gravida → Parity → Living Children → Age of Last Child chain is
    // resolved by its own branch in isFieldVisible, which runs *after* the
    // rules layer — reading the rules alone would under-report it as hidden.
    if (_fieldDefs[fieldId]?.compositeGroup == 'obstetricHistory') return true;
    final rules = _visibilityRules[fieldId];
    if (rules == null || rules.isEmpty) return true;
    for (final rule in rules) {
      if (rule.matches(_data.getValue(rule.driverId))) {
        return rule.visibility == 'visible';
      }
    }
    final anyDriverSet = rules.any((r) => _data.getValue(r.driverId) != null);
    if (anyDriverSet && rules.every((r) => r.visibility == 'visible')) {
      return false;
    }
    return _fieldDefs[fieldId]?.visibility != 'gone';
  }

  static const Set<String> _maternalDeathFieldIds = {
    'timeOfDeath',
    'gestationMonthAtDeath',
    'causeOfDeath',
  };

  static const Set<String> _abortionFieldIds = {
    'gestationMonthAtAbortion',
    'typeOfAbortion',
  };

  static const Set<String> _deliveryOutcomeFieldIds = {
    'deliveryOutcome',
    'liveBirthNumbers',
    'stillbirthNumbers',
    'placeOfDelivery',
    'dateOfDelivery',
    'modeOfDelivery',
    'birthAttendant',
    'anyComplicationsDuringDelivery',
    'complicationsDuringDelivery',
  };

  /// Android `AssessmentPregnancyOutcomeFragment` calls
  /// `formGenerator.resetChildViews` on every branch it hides. Values left
  /// behind by a de-selected branch keep driving their own `condition` rules —
  /// `gestationMonthAtAbortion >= 1` and `timeOfDeath == beforeDelivery` both
  /// declare every delivery-outcome field `gone` — so re-selecting "Delivery
  /// outcome" would render the section with no fields at all.
  void _resetPregnancyOutcomeBranches(String? outcome) {
    final stale = <String>{
      if (outcome != 'maternalDeath') ..._maternalDeathFieldIds,
      if (outcome != 'abortion') ..._abortionFieldIds,
      if (outcome == 'abortion') ..._deliveryOutcomeFieldIds,
    };
    _clearPregnancyOutcomeFields(stale);

    if (outcome == 'abortion') {
      _data = _data.setValue('newbornDetails', null);
    } else {
      _resizeNewbornDetails(_data.getValue('liveBirthNumbers'));
    }
  }

  void _clearPregnancyOutcomeFields(Set<String> fieldIds) {
    if (fieldIds.isEmpty) return;
    _data = _data.removeFields(fieldIds);
    for (final id in fieldIds) {
      _fieldSources.remove(id);
      _aiOverriddenFieldIds.remove(id);
    }
  }

  /// Android `AssessmentPregnancyOutcomeFragment.updateBabySections` — keep
  /// `newbornDetails` list length in sync with `liveBirthNumbers` (max 4).
  static const int maxNewbornCards = 4;

  void _resizeNewbornDetails(dynamic rawCount) {
    final parsed = rawCount is num
        ? rawCount.toInt()
        : int.tryParse(rawCount?.toString().trim() ?? '') ?? 0;
    final count = parsed.clamp(0, maxNewbornCards);

    final existingRaw = _data.getValue('newbornDetails');
    final existing = <Map<String, dynamic>>[];
    if (existingRaw is List) {
      for (final e in existingRaw) {
        if (e is Map) {
          existing.add(Map<String, dynamic>.from(e));
        }
      }
    }

    if (count == 0) {
      _data = _data.setValue('newbornDetails', null);
      return;
    }

    while (existing.length < count) {
      existing.add(<String, dynamic>{});
    }
    if (existing.length > count) {
      existing.removeRange(count, existing.length);
    }
    _data = _data.setValue('newbornDetails', existing);
  }

  /// Copies flat `babyAlive` / `babySex` / `neonatalDeathCause` (the
  /// fieldRefs the PO layout and ASR schema use) onto the first
  /// `newbornDetails` card so the on-screen baby widgets and the wire
  /// payload both see the fill. Extra babies stay empty for the SK.
  void _stampAiBabyFieldsOntoNewbornCards() {
    final raw = _data.getValue('newbornDetails');
    if (raw is! List || raw.isEmpty) return;
    final alive = _data.getValue('babyAlive');
    final sex = _data.getValue('babySex');
    final cause = _data.getValue('neonatalDeathCause');
    if (alive == null && sex == null && cause == null) return;

    final list = <Map<String, dynamic>>[
      for (final e in raw)
        e is Map ? Map<String, dynamic>.from(e) : <String, dynamic>{},
    ];
    if (list.isEmpty) return;
    final first = list.first;
    if (alive != null) first['isBabyAlive'] = alive;
    if (sex != null) first['sex'] = sex;
    if (cause != null) first['causeOfNeonatalDeath'] = cause;
    list[0] = first;
    _data = _data.setValue('newbornDetails', list);
    // AI-stamped baby fields: the composite carries AI provenance so a
    // later SK edit is classified as a correction, not manual entry.
    _fieldSources['newbornDetails'] ??= FieldSource.aiPending;
  }

  /// Updates one baby entry inside `newbornDetails` and notifies listeners.
  void updateNewbornField(int babyIndex, String key, dynamic value) {
    final existingRaw = _data.getValue('newbornDetails');
    final list = <Map<String, dynamic>>[];
    if (existingRaw is List) {
      for (final e in existingRaw) {
        if (e is Map) {
          list.add(Map<String, dynamic>.from(e));
        }
      }
    }
    while (list.length <= babyIndex) {
      list.add(<String, dynamic>{});
    }
    final entry = Map<String, dynamic>.from(list[babyIndex]);
    if (value == null || (value is String && value.trim().isEmpty)) {
      entry.remove(key);
    } else {
      entry[key] = value;
    }
    // Spice clears cause when baby is marked alive.
    if (key == 'isBabyAlive' && value?.toString().toLowerCase() == 'yes') {
      entry.remove('causeOfNeonatalDeath');
    }
    list[babyIndex] = entry;
    _data = _data.setValue('newbornDetails', list);
    // Same transition as [updateField]: an SK edit of an AI-filled
    // composite is a correction; any other SK entry is manual.
    _fieldSources['newbornDetails'] =
        _fieldSources['newbornDetails'] == FieldSource.aiPending
        ? FieldSource.aiModified
        : FieldSource.manual;
    notifyListeners();
    _saveDraft();
  }

  static const _glucoseMirrorFieldIds = {
    'glucoseType',
    'glucose',
    'bloodSugar',
    'fastingBloodSugar',
    'randomBloodSugar',
    'bloodSugarFasting',
    'bloodSugarRandom',
  };

  /// Keeps NCD/ANC `glucoseType`+`glucose` and PNC/ANC maternal BG keys in sync.
  ///
  /// Vocabularies:
  /// - NCD / ANC BloodGlucoseEntry: `glucoseType` (`fbs`/`rbs`) + `glucose`
  /// - PNC: `bloodSugar` (`fasting`/`random`) + `fastingBloodSugar` /
  ///   `randomBloodSugar`
  /// - Legacy ANC typed fields: `bloodSugarFasting` / `bloodSugarRandom`
  ///
  /// Mutates [_data] only (same pattern as [_mirrorBpAcrossProgrammes]) so
  /// we never recurse through [updateField].
  void _mirrorGlucoseAcrossProgrammes(String fieldId, dynamic value) {
    const ncdType = 'glucoseType';
    const ncdValue = 'glucose';
    const maternalType = 'bloodSugar';
    const maternalFbs = 'fastingBloodSugar';
    const maternalRbs = 'randomBloodSugar';
    const ancFbs = 'bloodSugarFasting';
    const ancRbs = 'bloodSugarRandom';

    String? toMaternalType(String? raw) {
      switch (raw) {
        case 'fbs':
        case 'fasting':
          return 'fasting';
        case 'rbs':
        case 'ppbs':
        case 'random':
          return 'random';
        default:
          return null;
      }
    }

    String? toNcdType(String? raw) {
      switch (raw) {
        case 'fbs':
        case 'fasting':
          return 'fbs';
        case 'rbs':
        case 'ppbs':
        case 'random':
          return 'rbs';
        default:
          return null;
      }
    }

    void writeFasting(dynamic v) {
      _data = _data.setValue(maternalType, 'fasting');
      _data = _data.setValue(ncdType, 'fbs');
      _data = _data.setValue(ncdValue, v);
      _data = _data.setValue(maternalFbs, v);
      _data = _data.setValue(ancFbs, v);
    }

    void writeRandom(dynamic v) {
      _data = _data.setValue(maternalType, 'random');
      _data = _data.setValue(ncdType, 'rbs');
      _data = _data.setValue(ncdValue, v);
      _data = _data.setValue(maternalRbs, v);
      _data = _data.setValue(ancRbs, v);
    }

    if (fieldId == ncdType) {
      final maternal = toMaternalType(value?.toString());
      _data = _data.setValue(maternalType, maternal);
      final g = _data.getValue(ncdValue);
      if (maternal == 'fasting' && g != null) {
        _data = _data.setValue(maternalFbs, g);
        _data = _data.setValue(ancFbs, g);
      } else if (maternal == 'random' && g != null) {
        _data = _data.setValue(maternalRbs, g);
        _data = _data.setValue(ancRbs, g);
      }
      return;
    }

    if (fieldId == ncdValue) {
      final type = toMaternalType(
        _data.getValue(ncdType)?.toString() ??
            _data.getValue(maternalType)?.toString(),
      );
      if (type == 'fasting') {
        writeFasting(value);
      } else if (type == 'random') {
        writeRandom(value);
      }
      return;
    }

    if (fieldId == maternalType) {
      final ncd = toNcdType(value?.toString());
      _data = _data.setValue(ncdType, ncd);
      if (ncd == 'fbs') {
        final v = _data.getValue(maternalFbs) ?? _data.getValue(ancFbs);
        if (v != null) _data = _data.setValue(ncdValue, v);
      } else if (ncd == 'rbs') {
        final v = _data.getValue(maternalRbs) ?? _data.getValue(ancRbs);
        if (v != null) _data = _data.setValue(ncdValue, v);
      }
      return;
    }

    if (fieldId == maternalFbs || fieldId == ancFbs) {
      writeFasting(value);
      return;
    }

    if (fieldId == maternalRbs || fieldId == ancRbs) {
      writeRandom(value);
    }
  }

  /// Keeps NCD `bpLogDetails` and ANC/PNC flat BP keys in sync.
  /// Field ids that are alternate names for the SAME clinical value, written
  /// by the mirror helpers below so each programme's vocabulary stays in sync.
  ///
  /// Telemetry collapses each group to a single entry: six names for one
  /// glucose reading is one capture opportunity and one SK action, so counting
  /// them separately would report six manual entries (or six corrections) for
  /// one thing the SK did. Kept here, beside the helpers that create the
  /// aliases, rather than in `UnifiedSectionRules._semanticFieldGroups` —
  /// that list governs which *section* renders a field, a different concern.
  static const List<Set<String>> _mirrorGroups = [
    // The numeric reading.
    {
      'glucose',
      'bloodSugarFasting',
      'bloodSugarRandom',
      'fastingBloodSugar',
      'randomBloodSugar',
    },
    // The fasting/random qualifier.
    {'glucoseType', 'bloodSugar'},
  ];

  /// Composite containers: one field id holding several **distinct** values.
  ///
  /// `bpLogDetails` is a list of `{systolic, diastolic, pulse}` — the same data
  /// the flat fields hold, in a different shape. It is deliberately NOT a
  /// mirror group: systolic, diastolic and pulse are three separate clinical
  /// measurements, not aliases of one another, so they are counted
  /// individually (the SK filled three boxes) and provenance never propagates
  /// between them. Treating them as one group counted a whole BP reading as a
  /// single field and stamped one edit across all three.
  ///
  /// The container itself is excluded from the buckets — it is not a field the
  /// SK sees, and counting it alongside its members would double-count.
  static const Map<String, Set<String>> _compositeMembers = {
    'bpLogDetails': {'systolic', 'diastolic', 'pulse'},
  };

  /// Extra leaf values a capture target's widget writes besides the target.
  ///
  /// `glucoseType`'s `_BloodGlucoseEntryField` writes the fasting/random
  /// qualifier AND the numeric `glucose` reading — two distinct clinical
  /// values (they sit in different [_mirrorGroups], so they are not aliases)
  /// from one widget with one layout `fieldRef`.
  ///
  /// `glucose` therefore can never appear in [_visibleFieldIds], so it was
  /// absent from the capture denominator while AI genuinely filled it. The
  /// numerator counts leaves and the denominator counted widgets, and a real
  /// visit reported 9 fields filled against 7 visible.
  ///
  /// Composite containers are NOT listed here: [_compositeMembers] already
  /// names their leaves, and those REPLACE the container rather than adding
  /// to it, because the container is not a value in its own right.
  static const Map<String, Set<String>> _siblingLeaves = {
    'glucoseType': {'glucose'},
  };

  /// The distinct leaf values that [target]'s widget writes.
  ///
  /// The unit of the capture denominator, so that it counts the same things
  /// `aiFilled` does.
  static Set<String> _captureLeaves(String target) {
    final members = _compositeMembers[target];
    if (members != null) return members;
    final siblings = _siblingLeaves[target];
    return siblings == null ? {target} : {target, ...siblings};
  }

  /// The provenance already recorded for [fieldId], or failing that for any
  /// alias of the same clinical value.
  ///
  /// Group-aware on purpose: if AI filled `glucose` and the SK edits
  /// `bloodSugarRandom`, the edit is a **correction of an AI value**, even
  /// though that particular field id had no source of its own.
  FieldSource? _groupSourceFor(String fieldId) {
    final own = _fieldSources[fieldId];
    if (own != null) return own;
    for (final group in _mirrorGroups) {
      if (!group.contains(fieldId)) continue;
      for (final alias in group) {
        final s = _fieldSources[alias];
        if (s != null) return s;
      }
      return null;
    }
    // A member with no source of its own inherits the container's, so editing
    // a BP box AI had filled is still recognised as a correction.
    for (final entry in _compositeMembers.entries) {
      if (entry.key == fieldId) continue;
      if (entry.value.contains(fieldId)) return _fieldSources[entry.key];
    }
    return _compositeMembers.containsKey(fieldId)
        ? _firstNonNullSource(_compositeMembers[fieldId]!)
        : null;
  }

  FieldSource? _firstNonNullSource(Iterable<String> ids) {
    for (final id in ids) {
      final s = _fieldSources[id];
      if (s != null) return s;
    }
    return null;
  }

  /// Gives every mirrored alias the provenance of the field actually acted on.
  ///
  /// The mirror helpers deliberately write `_data` directly so they never
  /// recurse through [updateField] — which also meant they wrote no
  /// [FieldSource] at all. The consequence was silent and wrong: when AI filled
  /// a glucose or BP value and the SK edited the *mirrored* field,
  /// [updateField] saw a null source and stamped `manual` instead of
  /// `aiModified`, so a real correction was reclassified as manual entry.
  ///
  /// An alias that is already SK-owned keeps its own source — a stronger claim
  /// must never be downgraded by a mirror pass.
  void _propagateSourceToMirrors(String originFieldId) {
    final origin = _fieldSources[originFieldId];
    if (origin == null) return;
    for (final group in _mirrorGroups) {
      if (!group.contains(originFieldId)) continue;
      for (final alias in group) {
        if (alias == originFieldId) continue;
        if (_data.getValue(alias) == null) continue;
        // Unconditional: the group is one clinical value, so it carries one
        // provenance. Skipping aliases here would leave the group in mixed
        // states and make the bucket depend on which alias got classified
        // first.
        _fieldSources[alias] = origin;
      }
      return;
    }

    // Container edited (the BP widget writes the list): every value it now
    // holds came from that edit, so the members inherit.
    final members = _compositeMembers[originFieldId];
    if (members != null) {
      for (final member in members) {
        if (_data.getValue(member) == null) continue;
        _fieldSources[member] = origin;
      }
      return;
    }

    // Member edited: only the container follows. Never the sibling members —
    // changing systolic says nothing about diastolic.
    for (final entry in _compositeMembers.entries) {
      if (entry.value.contains(originFieldId)) {
        if (_data.getValue(entry.key) != null) {
          _fieldSources[entry.key] = origin;
        }
        return;
      }
    }
  }

  /// Records a value the SK did not enter and AI did not propose — history,
  /// chronic record, or a prior visit. Single home for the preload paths so
  /// the classification cannot drift between them.
  void _setPrefilled(String fieldId, dynamic value) {
    _data = _data.setValue(fieldId, value);
    _fieldSources[fieldId] = FieldSource.prefilled;
  }

  @visibleForTesting
  static Set<String> captureLeavesForTesting(String target) =>
      _captureLeaves(target);

  @visibleForTesting
  int? get formOpenedAtMsForTesting => _formOpenedAtMs;

  @visibleForTesting
  Future<int?> visitDurationMsForTesting() => _visitDurationMs();

  /// Test seam for the preload paths: the real ones ([preloadBiometrics] and
  /// friends) need DAOs, but the classification only cares that the value
  /// arrived with [FieldSource.prefilled].
  @visibleForTesting
  void applyPrefilledForTesting(String fieldId, dynamic value) =>
      _setPrefilled(fieldId, value);

  /// Test seam for the computed paths (BMI, EDD, follow-up dates).
  @visibleForTesting
  void applyDerivedForTesting(String fieldId, dynamic value) =>
      _setDerived(fieldId, value);

  /// Records a value computed from other fields rather than captured.
  void _setDerived(String fieldId, dynamic value) {
    _data = _data.setValue(fieldId, value);
    _fieldSources[fieldId] = FieldSource.derived;
  }

  void _mirrorBpAcrossProgrammes(String fieldId, dynamic value) {
    const flatKeys = {'systolic', 'diastolic', 'pulse'};

    if (fieldId == 'bpLogDetails' && value is List && value.isNotEmpty) {
      final last = value.last;
      if (last is! Map) return;
      for (final key in flatKeys) {
        final v = last[key];
        if (v != null) _data = _data.setValue(key, v);
      }
      return;
    }

    if (!flatKeys.contains(fieldId)) return;

    final readings = _data.getValue('bpLogDetails');
    final List<dynamic> updated;
    final Map<String, dynamic> last;
    if (readings is List && readings.isNotEmpty) {
      updated = List<dynamic>.from(readings);
      last = Map<String, dynamic>.from(
        updated.last is Map ? updated.last as Map : const {},
      );
    } else {
      // Seed a reading so NCD's BP widget can show ANC/PNC entries.
      updated = <dynamic>[];
      last = <String, dynamic>{};
    }
    if (value == null) {
      last.remove(fieldId);
    } else {
      last[fieldId] = value;
    }
    // Drop empty seed rows (no sys/dia yet) — pulse-only still kept so NCD
    // can show a mirrored pulse before BP is entered.
    final hasSysDia = last['systolic'] != null || last['diastolic'] != null;
    final hasPulse = last['pulse'] != null;
    if (!hasSysDia && !hasPulse) {
      if (readings is List && readings.isNotEmpty) {
        updated[updated.length - 1] = last;
        _data = _data.setValue('bpLogDetails', updated);
      }
      return;
    }
    if (updated.isEmpty) {
      updated.add(last);
    } else {
      updated[updated.length - 1] = last;
    }
    _data = _data.setValue('bpLogDetails', updated);
  }

  void _recomputeBmi() {
    final h = _toDouble(_data.getValue('height'));
    final w = _toDouble(_data.getValue('weight'));
    if (h != null && h > 0 && w != null && w > 0) {
      // Spice CommonUtils.calculateBMI / getBMIForNcd: 2 decimals.
      final bmi = UnifiedPayloadMapper.spiceBmi(h, w);
      if (bmi != null) {
        _setDerived('bmi', bmi);
        return;
      }
    }
    // Height or weight cleared or invalid: drop the old BMI so it is not
    // sent, or scored for CVD risk, against measurements no longer here.
    if (_data.getValue('bmi') != null) {
      _data = _data.removeFields(const ['bmi']);
      _fieldSources.remove('bmi');
    }
  }

  // A getter, not a static final: caching the DateFormat would freeze it in
  // whichever language was active at first use.
  static DateFormat get _eddDisplayFormat => AppDateFormat.dayMonthNameYearFmt;

  /// Fields Android resets when LMP is cleared or is < 6 weeks ago.
  static const _pwLmpClearedFieldIds = {
    'EDD',
    'gestationalWeek',
    'pregnancyTest',
    'gravida',
    'parity',
    'livingChildren',
    'ageOfLastChild',
  };

  /// Mirrors Android LMP callback: compute EDD + GA when ≥ 42 days; otherwise
  /// clear the rest of the pregnancy-details fields (too-early path).
  ///
  /// Also updates [_gestationalWeeks] / [_lmpDate] / [_eddDate] so ANC
  /// show/hide on the same combined PW+ANC form reacts immediately.
  void _applyPwProfileLmpChange(dynamic value) {
    final raw = value?.toString();
    final lmp = (raw == null || raw.isEmpty) ? null : DateTime.tryParse(raw);
    if (lmp == null) {
      _data = _data.removeFields(_pwLmpClearedFieldIds);
      _lmpDate = null;
      _eddDate = null;
      _gestationalWeeks = null;
      return;
    }

    final days = CalendarDay.daysBetween(lmp, DateTime.now());
    if (days < FieldVisibilityRules.lmpThresholdDays) {
      _data = _data.removeFields(_pwLmpClearedFieldIds);
      _lmpDate = lmp;
      _eddDate = null;
      _gestationalWeeks = null;
      return;
    }

    final edd = lmp.add(
      const Duration(days: FieldVisibilityRules.eddOffsetDays),
    );
    final weeks = days ~/ 7;
    final remDays = days % 7;
    _lmpDate = lmp;
    _eddDate = edd;
    _gestationalWeeks = weeks;
    _setDerived('EDD', _eddDisplayFormat.format(edd));
    // Android formatGestationalAge(Pair): "X weeks Y days "
    _setDerived('gestationalWeek', '$weeks weeks $remDays days');

    if (days > FieldVisibilityRules.pregnancyTestMaxGestationalDays) {
      _data = _data.setValue('pregnancyTest', null);
    }
  }

  static double? _toDouble(dynamic v) {
    if (v is double) return v;
    if (v is int) return v.toDouble();
    if (v is String) return double.tryParse(v);
    return null;
  }

  /// Merge AI Scribe pre-filled fields into canonical data.
  ///
  /// Legacy path (batch SOAP prefill). Skips SK-owned fields but performs no
  /// schema validation — prefer [applyAiPrefill] for realtime ASR fills.
  void applyScribePrefill(Map<String, dynamic> fields) {
    final accepted = <String, dynamic>{};
    for (final entry in fields.entries) {
      if (_isSkOwned(entry.key)) continue;
      accepted[entry.key] = entry.value;
      _fieldSources[entry.key] = FieldSource.aiPending;
    }
    if (accepted.isEmpty) return;
    _data = _data.merge(CanonicalVisitData(accepted));
    notifyListeners();
    _saveDraft();
  }

  /// Apply realtime-ASR extracted fields with validation + provenance.
  ///
  /// The safety gate between the AI service and the form:
  /// - **SK always wins** — fields whose source is `manual` or `aiModified`
  ///   are never overwritten (AI-over-AI refresh of `aiPending` is allowed:
  ///   a later extraction legitimately corrects an earlier one).
  /// - **Schema validation** — each value is checked against the canonical
  ///   [FieldDef] from `field_library.json` ([fieldDefs]); enum values must
  ///   match an `optionsList` id (display names are mapped to ids), numerics
  ///   must parse. Anything invalid is skipped and reported back.
  ///
  /// Returns human-readable descriptions of rejected fields so the banner
  /// can surface them as unmapped findings instead of dropping silently.
  List<String> applyAiPrefill(
    List<AIExtractedField> fields, {
    required Map<String, FieldDef> fieldDefs,
  }) {
    final rejected = <String>[];
    var appliedAny = false;
    var appliedCount = 0;
    var appliedDeliveryOutcomeType = false;
    var appliedLiveBirthNumbers = false;
    // Category counts only — never field ids or values — for the
    // ASR_FORM_APPLY diagnostic event below.
    final rejectedByCategory = <String, int>{};
    void countRejection(String category) {
      rejectedByCategory[category] = (rejectedByCategory[category] ?? 0) + 1;
    }

    debugPrint(
      '<==================== ASR FORM FILL: ${fields.length} field(s) '
      'incoming ====================>',
    );

    for (final field in fields) {
      if (_isSkOwned(field.fieldId)) {
        debugPrint(
          '<----- asr SKIPPED  [${field.fieldId}] SK-owned '
          '(${_fieldSources[field.fieldId]?.name}) — value "${field.value}" '
          'NOT applied ----->',
        );
        countRejection('sk_owned');
        // AI disagreed with a value the SK had already entered. Previously
        // only counted as a rejection category and discarded — but it is the
        // only signal for "SK typed first, AI proposed something else", which
        // the correction rate cannot see.
        _aiOverriddenFieldIds.add(field.fieldId);
        continue;
      }

      final def = fieldDefs[field.fieldId];
      if (def == null) {
        debugPrint(
          '<----- asr REJECTED [${field.fieldId}] unknown field — '
          'value "${field.value}" ----->',
        );
        rejected.add('${field.fieldId}: unknown field');
        countRejection('unsupported_field');
        continue;
      }

      final validated = _validateAgainstDef(field.value, def);
      if (validated == null) {
        debugPrint(
          '<----- asr REJECTED [${field.fieldId}] "${field.value}" '
          'failed ${def.widgetHint.name} validation '
          '(allowed: ${def.options.map((o) => o.id).join('/')}) ----->',
        );
        rejected.add('${def.label}: "${field.value}" not a valid value');
        countRejection('validation_failed');
        continue;
      }

      // Flicker guard: if this field was already set by AI from the same source
      // segment, the LLM is re-processing unchanged context — skip to prevent
      // urinaryAlbumin / urineProtein-style oscillation across rounds.
      final storedSegment = _fieldSourceSegments[field.fieldId];
      final incomingSegment = field.sourceSegment;
      if (_fieldSources[field.fieldId] == FieldSource.aiPending &&
          storedSegment != null &&
          incomingSegment != null &&
          storedSegment == incomingSegment &&
          _data.getValue(field.fieldId) != null) {
        countRejection('unchanged_duplicate');
        continue;
      }

      final previous = _data.getValue(field.fieldId);
      _data = _data.setValue(field.fieldId, validated);
      _fieldSources[field.fieldId] = FieldSource.aiPending;
      _fieldSourceSegments[field.fieldId] = field.sourceSegment;
      appliedAny = true;
      appliedCount++;
      if (field.fieldId == 'deliveryOutcomeType') {
        appliedDeliveryOutcomeType = true;
      }
      if (field.fieldId == 'liveBirthNumbers') {
        appliedLiveBirthNumbers = true;
      }
      debugPrint(
        '<----- asr APPLIED  [${field.fieldId}] = $validated '
        '${previous == null ? '' : '(was: $previous) '}'
        'src="${field.sourceSegment ?? '-'}" ----->',
      );
      if (field.fieldId == 'height' || field.fieldId == 'weight') {
        _recomputeBmi();
      }
      if (field.fieldId == 'lmp') {
        _applyPwProfileLmpChange(validated);
      }
      // The BP card renders from the flat systolic/diastolic/pulse keys,
      // not the bpLogDetails array (which the payload mapper consumes) —
      // mirror the latest reading so the fill is visible on-screen.
      if (field.fieldId == 'bpLogDetails' &&
          validated is List &&
          validated.isNotEmpty) {
        final last = validated.last as Map<String, dynamic>;
        for (final key in const ['systolic', 'diastolic', 'pulse']) {
          final v = last[key];
          if (v == null || _isSkOwned(key)) continue;
          _data = _data.setValue(key, v);
          _fieldSources[key] = FieldSource.aiPending;
          _fieldSourceSegments[key] = field.sourceSegment;
          debugPrint(
            '<----- asr APPLIED  [$key] = $v '
            '(mirrored from bpLogDetails) ----->',
          );
        }
      } else if (const {
            'systolic',
            'diastolic',
            'pulse',
          }.contains(field.fieldId) &&
          !_isSkOwned('bpLogDetails')) {
        // Inverse: PNC/ANC flat BP → NCD bpLogDetails so both widgets
        // show the reading on a combined PNC+NCD (or PO+PNC+NCD) visit.
        _mirrorBpAcrossProgrammes(field.fieldId, validated);
      }
      if (_glucoseMirrorFieldIds.contains(field.fieldId)) {
        final protected = {
          for (final k in _glucoseMirrorFieldIds)
            if (k != field.fieldId && _isSkOwned(k)) k: _data.getValue(k),
        };
        _mirrorGlucoseAcrossProgrammes(field.fieldId, validated);
        for (final e in protected.entries) {
          _data = _data.setValue(e.key, e.value);
        }
      }
      // Inverse of the BP case: the ANC screen renders deliveryFacilityType
      // but the payload mapper reads facilityIdentifiedForDelivery (identical
      // option ids) — mirror so the submitted payload carries the value too.
      if (field.fieldId == 'deliveryFacilityType' &&
          !_isSkOwned('facilityIdentifiedForDelivery')) {
        _data = _data.setValue('facilityIdentifiedForDelivery', validated);
        _fieldSources['facilityIdentifiedForDelivery'] = FieldSource.aiPending;
        _fieldSourceSegments['facilityIdentifiedForDelivery'] =
            field.sourceSegment;
        debugPrint(
          '<----- asr APPLIED  [facilityIdentifiedForDelivery] = '
          '$validated (mirrored from deliveryFacilityType) ----->',
        );
      }
    }

    // Same branch cleanup typing runs in updateField — otherwise AI can
    // fill abortion + live-birth fields in one pass and leave a hidden
    // branch driving visibility. After the batch so later fields in this
    // same extraction cannot re-populate a branch we just cleared.
    if (appliedDeliveryOutcomeType) {
      _resetPregnancyOutcomeBranches(
        _data.getValue('deliveryOutcomeType')?.toString(),
      );
    } else if (appliedLiveBirthNumbers) {
      _resizeNewbornDetails(_data.getValue('liveBirthNumbers'));
    }
    _stampAiBabyFieldsOntoNewbornCards();

    debugPrint(
      '<==================== ASR FORM FILL done: '
      '${fields.length - rejected.length} applied, '
      '${rejected.length} rejected ====================>',
    );
    _logAsrCoverage(fieldDefs);

    // Correlated with the realtime controller's own ASR_SESSION_SUMMARY by
    // the same encounter id — this event carries fields_applied/rejected,
    // which the controller has no visibility into (form population happens
    // here, several layers away from the WebSocket/controller). Counts and
    // category labels only — never a field id or value.
    AsrDiagnostics.event(
      'ASR_FORM_APPLY',
      encounterId: _encounterId,
      fields: {
        'fieldsReceived': fields.length,
        'fieldsApplied': appliedCount,
        'fieldsRejected': fields.length - appliedCount,
        'rejectedByCategory': rejectedByCategory,
      },
    );

    // Keep the same counts for the visit-level report. Categories only — this
    // never holds a field id or a value.
    rejectedByCategory.forEach((category, count) {
      _asrRejectionCounts[category] =
          (_asrRejectionCounts[category] ?? 0) + count;
    });
    if (appliedCount > 0) _anyAiFillApplied = true;

    if (appliedAny) {
      notifyListeners();
      _saveDraft();
    }
    return rejected;
  }

  /// Widget kinds that carry a voice-fillable value — mirrors the server
  /// generator's skip rules (layout labels, computed BMI, date pickers and
  /// composite widgets are never ASR targets).
  static const Set<WidgetHint> _extractableHints = {
    WidgetHint.radioGroup,
    WidgetHint.dialogCheckbox,
    WidgetHint.spinner,
    WidgetHint.bloodGlucoseEntry,
    WidgetHint.numeric,
    WidgetHint.bpField,
  };

  /// Per-programme ASR coverage snapshot after each extraction:
  ///   <---- asr COVERAGE [anc]: 8/24 AI-filled · 2 manual · 14 empty ---->
  ///   <---- asr MISSING  [anc]: hemoglobin, fundalHeight, … ---->
  /// Fields of [programme] that AI Scribe could plausibly fill. Single home
  /// for this predicate — both the coverage log line and the telemetry event
  /// read it, so the reported denominator can never drift from the logged one.
  /// `bmi` is excluded because it is computed from height/weight, never spoken.
  List<FieldDef> _extractionTargets(
    Map<String, FieldDef> fieldDefs,
    String programme,
  ) => fieldDefs.values
      .where(
        (d) =>
            d.programmeIds.contains(programme) &&
            _extractableHints.contains(d.widgetHint) &&
            d.id != 'bmi',
      )
      .toList();

  void _logAsrCoverage(Map<String, FieldDef> fieldDefs) {
    for (final programme in _activeFormTypes) {
      final targets = _extractionTargets(fieldDefs, programme);
      if (targets.isEmpty) continue;

      final aiFilled = <String>[];
      final manual = <String>[];
      final empty = <String>[];
      for (final d in targets) {
        final hasValue = _data.getValue(d.id) != null;
        final source = _fieldSources[d.id];
        if (hasValue &&
            (source == FieldSource.aiPending ||
                source == FieldSource.aiModified)) {
          aiFilled.add(d.id);
        } else if (hasValue) {
          manual.add(d.id);
        } else {
          empty.add(d.id);
        }
      }
      debugPrint(
        '<---- asr COVERAGE [$programme]: '
        '${aiFilled.length}/${targets.length} AI-filled · '
        '${manual.length} manual · ${empty.length} empty ---->',
      );
      if (empty.isNotEmpty) {
        debugPrint(
          '<---- asr MISSING  [$programme]: ${empty.join(', ')} ---->',
        );
      }
    }
  }

  /// Builds a form-field coverage snapshot for the S3 training sidecar.
  ///
  /// Returns a structured map with per-programme fill status and the full
  /// ASR transcript. Written as `{sampleId}.coverage.json` alongside the WAV.
  Map<String, dynamic> coverageSnapshot(String? transcript) {
    final programmes = <String, dynamic>{};
    for (final programme in _activeFormTypes) {
      final targets = _fieldDefs.values
          .where(
            (d) =>
                d.programmeIds.contains(programme) &&
                _extractableHints.contains(d.widgetHint) &&
                d.id != 'bmi',
          )
          .toList();
      if (targets.isEmpty) continue;
      final aiFilled = <String>[];
      final manual = <String>[];
      final empty = <String>[];
      final fields = <String, dynamic>{};
      for (final d in targets) {
        final value = _data.getValue(d.id);
        final source = _fieldSources[d.id];
        final hasValue = value != null;
        String? sourceStr;
        if (hasValue &&
            (source == FieldSource.aiPending ||
                source == FieldSource.aiModified)) {
          aiFilled.add(d.id);
          sourceStr = source!.name;
        } else if (hasValue) {
          manual.add(d.id);
          sourceStr = source?.name ?? 'manual';
        } else {
          empty.add(d.id);
        }
        fields[d.id] = {'value': value?.toString(), 'source': sourceStr};
      }
      programmes[programme] = {
        'total': targets.length,
        'aiFilled': aiFilled.length,
        'manual': manual.length,
        'empty': empty.length,
        'fields': fields,
      };
    }
    return {
      'encounterId': _encounterId,
      'assessmentType': _activeFormTypes.join(','),
      'capturedAt': DateTime.now().toUtc().toIso8601String(),
      'transcript': transcript,
      'programmes': programmes,
    };
  }

  /// True when the SK typed or edited this field — AI must never overwrite.
  /// Also true for height locked from a prior visit / ANC visit 2+.
  bool _isSkOwned(String fieldId) {
    if (fieldId == 'height' && _isHeightLocked()) return true;
    final source = _fieldSources[fieldId];
    return source == FieldSource.manual ||
        source == FieldSource.aiModified ||
        source == FieldSource.scanModified;
  }

  /// Validates and canonicalises [value] against [def].
  ///
  /// Returns the value to store, or null when invalid. Enum-backed widgets
  /// accept either the option id or its display name (mapped to the id —
  /// the server extracts display names for non-mnemonic ids like the PNC
  /// danger-sign codes "1".."8").
  dynamic _validateAgainstDef(dynamic value, FieldDef def) {
    if (value == null) return null;

    // Any option-backed field is enum-matched regardless of widget kind —
    // e.g. glucoseType renders as BloodGlucoseEntry but carries fbs/rbs
    // options that the widget matches by id.
    if (def.options.isNotEmpty && def.widgetHint != WidgetHint.bpField) {
      if (def.widgetHint == WidgetHint.dialogCheckbox || value is List) {
        final list = value is List ? value : [value];
        final matched = <String>[];
        for (final item in list) {
          final m = _matchOption(item, def.options);
          if (m == null) return null; // one bad entry invalidates the set
          matched.add(m);
        }
        return matched.isEmpty ? null : matched;
      }
      return _matchOption(value, def.options);
    }

    switch (def.widgetHint) {
      case WidgetHint.radioGroup:
      case WidgetHint.spinner:
        return _matchOption(value, def.options);
      case WidgetHint.dialogCheckbox:
        final list = value is List ? value : [value];
        final matched = <String>[];
        for (final item in list) {
          final m = _matchOption(item, def.options);
          if (m == null) return null; // one bad entry invalidates the set
          matched.add(m);
        }
        return matched.isEmpty ? null : matched;
      case WidgetHint.bpField:
        // Expect [{systolic, diastolic, pulse?}, ...] with numeric entries.
        if (value is! List || value.isEmpty) return null;
        final readings = <Map<String, dynamic>>[];
        for (final item in value) {
          if (item is! Map) return null;
          final systolic = _asNum(item['systolic']);
          final diastolic = _asNum(item['diastolic']);
          if (systolic == null && diastolic == null) return null;
          readings.add(<String, dynamic>{
            'systolic': ?systolic,
            'diastolic': ?diastolic,
            if (_asNum(item['pulse']) != null) 'pulse': _asNum(item['pulse']),
          });
        }
        return readings;
      case WidgetHint.numeric:
      case WidgetHint.bloodGlucose:
      case WidgetHint.bloodGlucoseEntry:
        // Numeric when parseable; EditText also carries free text (notes).
        if (value is num) return value;
        if (value is String) return _asNum(value) ?? value;
        return null;
      default:
        // Layout-only or unsupported widgets never receive AI fills.
        return null;
    }
  }

  /// Matches [value] against option ids first, then display names → id.
  /// Also accepts bool / 1|0 aliases for Yes/No options (see [FieldOption.matchId]).
  static String? _matchOption(dynamic value, List<FieldOption> options) =>
      FieldOption.matchId(value, options);

  static num? _asNum(dynamic v) {
    if (v is num) return v;
    if (v is String) return num.tryParse(v.trim());
    return null;
  }

  // Maps `AncVisitExtraction`'s fields to this form's field ids (from
  // `assets/forms/layout_manifests.json`'s `ancSpecificVitals` section).
  // `visitDate` and `fetalHeartSoundPresent` have no form-field counterpart
  // today, so they're read-only context, not applied here.
  static Map<String, dynamic> _ancScanFieldMap(AncVisitExtraction visit) => {
    if (visit.weightKg != null) 'weight': visit.weightKg,
    if (visit.bpSystolic != null) 'systolic': visit.bpSystolic,
    if (visit.bpDiastolic != null) 'diastolic': visit.bpDiastolic,
    if (visit.fundalHeightCm != null) 'fundalHeight': visit.fundalHeightCm,
    if (visit.hemoglobinGmDl != null) 'hemoglobin': visit.hemoglobinGmDl,
    if (visit.glucoseMmolL != null) 'glucose': visit.glucoseMmolL,
    if (visit.pulseBpm != null) 'pulse': visit.pulseBpm,
    if (visit.temperatureF != null) 'temperature': visit.temperatureF,
    // The card marks these with a +/- or checkmark/cross, but the form's
    // own options are "Present"/"Absent"/"yes"/"no" — never show the
    // raw card symbol in the UI, only map to the form's existing wire
    // ids (field_library.json's `optionsList[].id`, not its display
    // label — Spice's `present` / `absent`).
    if (visit.urinaryAlbuminPresent != null)
      'urinaryAlbumin': visit.urinaryAlbuminPresent! ? 'present' : 'absent',
    if (visit.urinaryBilirubinPresent != null)
      'urinaryBilirubin': visit.urinaryBilirubinPresent! ? 'present' : 'absent',
    if (visit.edemaPresent != null)
      'edema': visit.edemaPresent! ? 'present' : 'absent',
    if (visit.ttTdCompleted != null)
      'ttTdCompleted': visit.ttTdCompleted! ? 'yes' : 'no',
    if (visit.usgDone != null)
      'ultrasound': visit.usgDone! ? 'done' : 'notDone',
  };

  /// Applies a Gemini-vision ANC card scan's result ([visit]) to this form —
  /// the camera-scan counterpart to [applyExtractedFields]'s AI-Scribe fill.
  /// Never overwrites a field the SK already typed/edited (same `_isSkOwned`
  /// guard as the scribe path). Returns the number of fields actually
  /// applied, for the caller's confirmation UI / telemetry.
  int applyScannedAncVisit(AncVisitExtraction visit) {
    var appliedCount = 0;
    final scanned = _ancScanFieldMap(visit);
    if (scanned.isNotEmpty) _gaScanCards.add('anc'); // GA (LEAP-152)
    if (_applyScannedLmp(visit.lmpDate, visit.eddDate)) appliedCount++;
    for (final entry in scanned.entries) {
      final fieldId = entry.key;
      if (_isSkOwned(fieldId)) {
        debugPrint(
          '[AncScan] SKIPPED [$fieldId] SK-owned — '
          'value "${entry.value}" NOT applied',
        );
        // GA: the card had a value but the SK's own entry won → rejected.
        _gaScanSkipped.addAll(_captureLeaves(fieldId));
        continue;
      }
      _data = _data.setValue(fieldId, entry.value);
      _fieldSources[fieldId] = FieldSource.scanPending;
      appliedCount++;
      debugPrint('[AncScan] APPLIED [$fieldId] = ${entry.value}');
    }
    if (appliedCount > 0) {
      _saveDraft();
      notifyListeners();
    }
    return appliedCount;
  }

  /// Applies the card header's LMP to the PW Profile's `lmp` field — only
  /// when PW Profile is part of this visit (a new woman registered with
  /// PW + ANC together) and the SK hasn't set it. The date is then checked.
  /// Outside the LMP field's own range it is always rejected:
  /// - under [FieldVisibilityRules.lmpThresholdDays] old, or in the future
  ///   ([ScannedLmpSkip.tooRecent]): [_applyPwProfileLmpChange] would treat
  ///   it as "too early" and clear the SK's pregnancy details;
  /// - older than [FieldVisibilityRules.lmpMinDaysBefore]
  ///   ([ScannedLmpSkip.tooOld]): its EDD is already past, and once that is
  ///   over `PregnancyCohortRules.overdueGraceDays` ago she drops out of ANC.
  ///
  /// An LMP that disagrees with the card's EDD (see [_lmpAgreesWithEdd]) only
  /// leaves a wrong date the SK can correct: it is rejected while
  /// [_rejectImplausibleScannedLmp] is on, and otherwise applied and reported
  /// in [lastScanLmpWarnings] and [scannedLmpFieldWarnings]. Goes through
  /// [_applyPwProfileLmpChange] so EDD, gestational age and ANC visibility
  /// update exactly as if the SK had picked the date. Returns whether the
  /// field was applied.
  bool _applyScannedLmp(DateTime? lmp, DateTime? edd) {
    _lastScanLmpSkip = null;
    _lastScanLmpWarnings = const [];
    if (!_activeFormTypes.contains('pwProfile')) return false;
    if (lmp == null) {
      if (!_isSkOwned('lmp')) _lastScanLmpSkip = ScannedLmpSkip.notRead;
      debugPrint('[AncScan] SKIPPED [lmp] not read from the card');
      return false;
    }
    _gaScanCards.add('anc'); // GA (LEAP-152): the LMP came off the ANC card
    if (_isSkOwned('lmp')) {
      debugPrint('[AncScan] SKIPPED [lmp] SK-owned');
      _gaScanSkipped.addAll(_captureLeaves('lmp'));
      return false;
    }
    final days = CalendarDay.daysBetween(lmp, DateTime.now());
    if (days < FieldVisibilityRules.lmpThresholdDays) {
      _lastScanLmpSkip = ScannedLmpSkip.tooRecent;
      debugPrint('[AncScan] SKIPPED [lmp] $lmp too recent or in the future');
      return false;
    }
    if (days > FieldVisibilityRules.lmpMinDaysBefore) {
      _lastScanLmpSkip = ScannedLmpSkip.tooOld;
      debugPrint(
        '[AncScan] SKIPPED [lmp] $lmp older than the LMP field allows',
      );
      return false;
    }
    if (!_lmpAgreesWithEdd(lmp, edd)) {
      if (_rejectImplausibleScannedLmp) {
        _lastScanLmpSkip = ScannedLmpSkip.eddMismatch;
        debugPrint('[AncScan] SKIPPED [lmp] $lmp disagrees with card EDD');
        return false;
      }
      _lastScanLmpWarnings = const [ScannedLmpWarning.eddMismatch];
      debugPrint('[AncScan] WARNING [lmp] $lmp disagrees with card EDD');
    }
    final iso = DateTime(
      lmp.year,
      lmp.month,
      lmp.day,
    ).toIso8601String().substring(0, 10);
    _data = _data.setValue('lmp', iso);
    _fieldSources['lmp'] = FieldSource.scanPending;
    _applyPwProfileLmpChange(iso);
    _scannedLmpFieldWarnings = _lastScanLmpWarnings;
    debugPrint('[AncScan] APPLIED [lmp] = $iso');
    return true;
  }

  /// A card prints both LMP and EDD (LMP + 280 days). If they disagree by
  /// more than [FieldVisibilityRules.scanEddToleranceDays], one was misread
  /// and the LMP is not trusted. Without an EDD, or with one more than
  /// [FieldVisibilityRules.scanEddPlausibleDays] from today, there is nothing
  /// to check.
  static bool _lmpAgreesWithEdd(DateTime lmp, DateTime? edd) {
    if (edd == null) return true;
    if (CalendarDay.daysBetween(edd, DateTime.now()).abs() >
        FieldVisibilityRules.scanEddPlausibleDays) {
      debugPrint(
        '[AncScan] IGNORED EDD $edd, implausible for a card scanned now',
      );
      return true;
    }
    final expected = lmp.add(
      const Duration(days: FieldVisibilityRules.eddOffsetDays),
    );
    return CalendarDay.daysBetween(expected, edd).abs() <=
        FieldVisibilityRules.scanEddToleranceDays;
  }

  // Maps `NcdVisitExtraction`'s fields to this form's field ids (from
  // `assets/forms/layout_manifests.json`'s `ncdBiometrics`/`bpLog`/
  // `glucoseLog` sections). `visitDate` has no form-field counterpart today,
  // so it's read-only context, not applied here. `glucoseType` is already
  // the app's own option id ("fbs"/"rbs" — set by the backend prompt to
  // match `field_library.json` exactly), never a raw card label.
  //
  // BP is NOT two flat `systolic`/`diastolic` fields on this form (unlike
  // ANC's vitals section) — NCD renders a single composite `bpLogDetails`
  // widget (`_BpReadingField` in unified_form_screen.dart) backed by
  // `List<Map>` readings (`BpLogDetails.toJson()`'s shape), the same wire
  // format `BpHistoryDao` already reads back out. Writing flat
  // systolic/diastolic here silently applies to nothing the UI renders.
  static Map<String, dynamic> _ncdScanFieldMap(NcdVisitExtraction visit) => {
    if (visit.weightKg != null) 'weight': visit.weightKg,
    if (visit.heightCm != null) 'height': visit.heightCm,
    if (visit.bpSystolic != null && visit.bpDiastolic != null)
      'bpLogDetails': [
        {'systolic': visit.bpSystolic, 'diastolic': visit.bpDiastolic},
      ],
    if (visit.glucoseMmolL != null) 'glucose': visit.glucoseMmolL,
    if (visit.glucoseType != null) 'glucoseType': visit.glucoseType,
  };

  /// Applies a Gemini-vision NCD card scan's result ([visit]) to this form —
  /// the camera-scan counterpart to [applyScannedAncVisit]. Never overwrites
  /// a field the SK already typed/edited (same `_isSkOwned` guard). Returns
  /// the number of fields actually applied, for the caller's confirmation
  /// UI / telemetry.
  int applyScannedNcdVisit(NcdVisitExtraction visit) {
    var appliedCount = 0;
    final scanned = _ncdScanFieldMap(visit);
    if (scanned.isNotEmpty) _gaScanCards.add('ncd'); // GA (LEAP-152)
    for (final entry in scanned.entries) {
      final fieldId = entry.key;
      if (_isSkOwned(fieldId)) {
        debugPrint(
          '[NcdScan] SKIPPED [$fieldId] SK-owned — '
          'value "${entry.value}" NOT applied',
        );
        // GA: the card had a value but the SK's own entry won → rejected.
        _gaScanSkipped.addAll(_captureLeaves(fieldId));
        continue;
      }
      _data = _data.setValue(fieldId, entry.value);
      _fieldSources[fieldId] = FieldSource.scanPending;
      appliedCount++;
      debugPrint('[NcdScan] APPLIED [$fieldId] = ${entry.value}');
    }
    if (appliedCount > 0) {
      _saveDraft();
      notifyListeners();
    }
    return appliedCount;
  }

  /// Decompose canonical data into per-programme payloads and save as
  /// [local_assessments] rows (sync_status=pending).
  ///
  /// Draft deletion is left to [_VisitFormScreenState._onSectionedSubmit] so it
  /// can extract vitals from [field_values] before deleting the draft row.
  ///
  /// Returns list of saved local IDs. Throws on DB error.
  Future<List<String>> submit() async {
    if (_submitting) {
      debugPrint(
        '[SubmitBlocked] submit() ignored — a save is already running',
      );
      return const [];
    }
    _submitting = true;
    _submitError = null;
    notifyListeners();

    // What this submit may save — computed once, used by every step below.
    final formTypes = _savedFormTypes;
    _lastWithheldFormTypes = Set.unmodifiable(
      _activeFormTypes.toSet().difference(formTypes.toSet()),
    );
    _lastSavedCount = 0;
    if (_lastWithheldFormTypes.isNotEmpty) {
      debugPrint(
        '[SubmitBlocked] $_lastWithheldFormTypes not saved — LMP is under '
        'the 6-week threshold',
      );
    }

    try {
      // Spice: pregnancyDetail.ancVisitNo / pncVisitNo → next = counter + 1,
      // stamped onto the payload before save, then written back.
      // Always key the snapshot by local patients.id (same as persist).
      final localId = await _localPatientId();
      int? assignedAncVisitNo;
      if (formTypes.contains('anc') &&
          _data.getValue('ancVisitNumber') == null &&
          _data.getValue('visitNo') == null) {
        assignedAncVisitNo = await _pregnancySnapshotDao.nextAncVisitNo(
          localId,
          memberId: _memberId,
        );
        _data = _data.setValue('ancVisitNumber', assignedAncVisitNo);
        debugPrint(
          '[AncVisitNo] assigned visitNo=$assignedAncVisitNo '
          'patient=$localId',
        );
      }

      final willEmitPnc =
          formTypes.contains('pncMother') &&
          (!formTypes.contains('pregnancyOutcome') ||
              _data.getValue('deliveryOutcomeType')?.toString() == 'liveBirth');
      // Decided once, here, and passed on: the PNC numbering below and the
      // episode write must agree on whether this outcome starts an episode.
      final newOutcomeEpisode =
          await _startsNewOutcomeEpisode(formTypes, localId);
      int? assignedPncVisitNo;
      if (willEmitPnc && _data.getValue('pncVisitNumber') == null) {
        // A delivery recorded on a new episode (the latest is already
        // closed) starts that episode's PNC count, as Spice rebuilds
        // PregnancyDetail for the outcome's episode before the PNC: visit 1,
        // not the previous pregnancy's count + 1.
        assignedPncVisitNo = newOutcomeEpisode
            ? 1
            : await _pregnancySnapshotDao.nextPncVisitNo(
                localId,
                memberId: _memberId,
              );
        _data = _data.setValue('pncVisitNumber', assignedPncVisitNo);
        debugPrint(
          '[PncVisitNo] assigned visitNo=$assignedPncVisitNo '
          'patient=$localId',
        );
      }

      // Spice evaluateAndAddPncSummaryData stamps daysSinceDelivery before save.
      // Always recompute so a same-visit PO dateOfDelivery wins over a stale seed.
      if (willEmitPnc) {
        final snap = await _pregnancySnapshotForPatient();
        final days = UnifiedPayloadMapper.computeDaysSinceDelivery(
          _data,
          snapshotDeliveryDateMillis: snap?.deliveryDateMillis,
        );
        if (days != null) {
          _data = _data.setValue('daysSinceDelivery', days);
          debugPrint('[PncDays] submit daysSinceDelivery=$days');
        }
      }

      // BD NCD: first visit uses threshold referral; follow-up uses color band.
      // Facility type is "Community Clinic" / "Upazila Health Complex" — never
      // the org FHIR id (that belongs in summary.referredSiteId for CC only).
      final isNcdFollowUp =
          (formTypes.contains('ncd') ||
              (formTypes.contains('cataract') &&
                  _data
                          .getValue('ncdServiceProvided')
                          ?.toString()
                          .toLowerCase() ==
                      'yes'))
          ? await _assessmentRepo.hasPriorNcdAssessment(
              _patientId,
              extraIds: await _patientAliasIds(),
            )
          : false;

      // ANC AI BP-trend: same analyzer as the Step 2 trend card. When
      // systolic/diastolic rise ≥5 across last 2 priors + today, auto-refer
      // even if today's reading is still below 140/90.
      final risingBpTrend = formTypes.contains('anc')
          ? VitalsTrendAnalyzer.hasRisingBpTrend(
              priorVisits: await ancVitalsHistory(),
              today: _todayAncVisitVitals(),
            )
          : false;

      // The member's date of birth, once: ANC's high-risk age rule (Spice
      // isHighRiskPregnancy), PW's risk factors and NCD's CVD risk.
      final hasNcd = formTypes.contains('ncd');
      // One read of the patient record for both date of birth and sex.
      final member =
          formTypes.contains('anc') ||
              formTypes.contains('pwProfile') ||
              hasNcd
          ? await _patientDobAndGender()
          : null;
      final memberDob = member?.dob;
      if (memberDob == null &&
          (formTypes.contains('anc') || formTypes.contains('pwProfile'))) {
        // Spice's age rule (<18 / >35) needs it; without it the high-risk
        // age reason is skipped.
        debugPrint(
          '[Referral] no date of birth for patient=$_patientId — '
          'high-risk age rule skipped',
        );
      }
      // Before the referral: Spice's childhood reason carries the visit
      // number ("Childhood Visit  N"), as ANC / PNC reasons do.
      if (formTypes.contains('pncChild') &&
          _data.getValue('childVisitNumber') == null) {
        // Spice pregnancyDetail.childVisitNo + 1 → pncChild.visitNo.
        final prior = await _assessmentRepo.priorChildhoodVisitCount(
          _patientId,
        );
        _data = _data.setValue('childVisitNumber', prior + 1);
        debugPrint(
          '[ChildVisitNo] assigned visitNo=${prior + 1} '
          'patient=$_patientId',
        );
      }
      final referral = _computeReferral(
        formTypes: formTypes,
        isNcdFollowUp: isNcdFollowUp,
        risingBpTrend: risingBpTrend,
        memberDateOfBirth: memberDob,
      );
      // Visit level: Step 3, NABA and the local referral alert.
      final isReferred = referral.referred;
      final referredReasons = referral.reasons;
      final referredBy = referral.referredBy;
      // NCD's own referral: a cataract visit carries its NCD answers in the
      // CATARACT payload.
      final ncdOwner = formTypes.contains('ncd') ? 'NCD' : 'CATARACT';
      final ncdReferred = referredBy.contains(ncdOwner);
      final ncdReasons = referral.reasonsByType[ncdOwner] ?? const <String>[];
      _lastNabaReferralAssessments = _buildNabaReferralAssessments(
        formTypes: formTypes,
        isNcdFollowUp: isNcdFollowUp,
        ncdReferred: ncdReferred,
      );

      Map<String, dynamic>? ncdOtherDetails;
      final cataractNcdProvided =
          formTypes.contains('cataract') &&
          _data.getValue('ncdServiceProvided')?.toString().toLowerCase() ==
              'yes';
      if ((formTypes.contains('ncd') || cataractNcdProvided) &&
          ncdReferred) {
        final avg = UnifiedPayloadMapper.ncdAvgBp(_data);
        final glVal =
            _asDoubleField('glucoseValue') ??
            _asDoubleField('glucose') ??
            _asDoubleField('fastingBloodSugar') ??
            _asDoubleField('randomBloodSugar');
        final facilityType = NcdStatus.resolveFacilityType(
          isFollowUpVisit: isNcdFollowUp,
          referredReasons: ncdReasons,
          avgSystolic: avg.systolic,
          avgDiastolic: avg.diastolic,
          glucoseMmol: glVal,
        );
        _data = _data.setValue('referralFacilityType', facilityType);
        ncdOtherDetails = NcdStatus.referredSummary(
          referralFacilityType: facilityType,
          referredSiteId: _defaultReferralSiteId,
        );
      } else if (formTypes.contains('ncd')) {
        // Not referred: Spice's NCD summary Done still saves
        // referralFacilityType "-1" (updateOtherAssessmentDetails).
        ncdOtherDetails = NcdStatus.notReferredSummary;
      }

      final eyeCareOtherDetails =
          VisitSummaryDetails.eyeCareSummary(_defaultReferralSiteId);

      // Childhood visit: Spice stamps summary.nextVisitDate from birth + age
      // band (AssessmentViewModel, ChildHood_Visit menu).
      Map<String, dynamic>? childhoodOtherDetails;
      if (formTypes.contains('pncChild')) {
        String? childNextVisit;
        final dob = await _patientDateOfBirth();
        if (dob != null) {
          final months = ChildhoodVisit.ageInMonths(dob);
          if (months <= ChildhoodVisit.maxVisitMonth) {
            final next = ChildhoodVisit.nextVisitDate(
              ageInMonths: months,
              birthDate: dob,
            );
            if (next != null) {
              childNextVisit = ChildhoodVisit.formatNextVisitDate(next);
            }
          }
        }
        childhoodOtherDetails = ChildhoodVisit.summary(
          referred: referredBy.contains('CHILDHOOD_VISIT'),
          defaultSiteId: _defaultReferralSiteId,
          nextVisitDate: childNextVisit,
        );
      }

      // Communicable Diseases, referred: Spice calculateOtherDetails stamps
      // DEFAULT_SITE_ID (else "-1"); Step 3's picked facility replaces it.
      // Not referred: no summary.
      final otherServicesOtherDetails =
          referredBy.contains('OTHER_SERVICES')
              ? ChildhoodVisit.summary(
                  referred: true,
                  defaultSiteId: _defaultReferralSiteId,
                )
              : null;

      // Spice NCDAssessmentFragment scores CVD risk before save.
      final cvdRiskTable = hasNcd ? await _cvdRiskTable() : null;
      // PNC pregnancy-history card: read the ANC count at submit rather
      // than rely on the screen's async load having finished.
      final pncHistory = willEmitPnc ? await readPncHistoryForSubmit() : null;
      final payloads = UnifiedPayloadMapper.decompose(
        _withWireOptionValues(_data),
        formTypes.toSet(),
        risingBpTrend: risingBpTrend,
        memberDateOfBirth: memberDob,
        gestationalAgeWeeks: ancGestationalAgeWeeks,
        previousAncVisits: _previousAncVisits,
        cvdRiskTable: cvdRiskTable,
        memberGender: hasNcd ? member?.gender : null,
        pncMotherAncVisits: pncHistory?.ancVisits,
        pncHistoryUnknown: pncHistory?.unknown ?? false,
        pncHistoryEnteredKeys: pncHistory?.enteredKeys ?? const {},
      );
      if (payloads.isEmpty) {
        debugPrint(
          '[SubmitBlocked] no assessment payloads produced for form types '
          '$formTypes — nothing will be saved or synced',
        );
      }

      _lastIsReferred = isReferred;
      _lastReferredReasons = referredReasons;
      _lastReferralFacility =
          _data.getValue('referralFacility') as String? ??
          _data.getValue('referralFacilityType') as String?;
      ConsoleLog.step(
        '[ReferralFacility] form submit — referralFacility=${_data.getValue('referralFacility')} referralFacilityType=${_data.getValue('referralFacilityType')} → _lastReferralFacility=$_lastReferralFacility',
      );

      final savedIds = <String>[];
      // The local referral belongs to the assessment whose programme raised
      // it ([referredBy]); failing that, the first saved one that can be
      // referred (never PW or FP).
      ({String id, String type})? referralOwner;
      ({String id, String type})? firstReferable;
      final pwPayload = payloads
          .where((p) => p.assessmentType == 'PWPROFILE')
          .firstOrNull;
      List<String>? pwStatus;
      if (pwPayload != null) {
        final riskScreening = _pwRiskScreeningFromData();
        _lastPwRiskFactors = PwRiskFactors.compute(
          pregnancyHistory: pwPayload.details,
          riskScreening: riskScreening,
          dateOfBirth: memberDob,
        );
        pwStatus = [
          _lastPwRiskFactors.isEmpty
              ? PwRiskFactors.normalPregnancy
              : PwRiskFactors.highRisk,
        ];
      } else {
        _lastPwRiskFactors = const [];
      }
      final poStatus =
          payloads.any(
            (p) =>
                p.assessmentType == 'PREGNANCY_OUTCOME' ||
                p.assessmentType == 'PREGNANCYOUTCOME',
          )
          ? PregnancyOutcomeStatus.status(
              payloads
                  .firstWhere(
                    (p) =>
                        p.assessmentType == 'PREGNANCY_OUTCOME' ||
                        p.assessmentType == 'PREGNANCYOUTCOME',
                  )
                  .details,
            )
          : null;
      // Spice's NCD branch appends the eye problem / glasses tokens after the
      // BP/BG ones, dropping NO_EYE_PROBLEM so a clean eye check doesn't
      // dilute the NCD statuses.
      final ncdStatus = payloads.any((p) => p.assessmentType == 'NCD')
          ? [
              ...NcdStatus.status(
                isReferred: ncdReferred,
                referredReasons: ncdReasons,
              ),
              ...EyeCareStatus.status(
                _eyeCareCardOf(payloads, 'NCD'),
                skipNoProblem: true,
              ),
            ]
          : null;
      final eyeCareStatus = payloads.any((p) => p.assessmentType == 'EYE_CARE')
          ? EyeCareStatus.status(_eyeCareCardOf(payloads, 'EYE_CARE'))
          : null;
      final cataractStatus = payloads.any((p) => p.assessmentType == 'CATARACT')
          ? CataractStatus.status(
              _cataractCardOf(payloads),
              // UNCONTROLLED_BP / _BG come from NCD's reasons.
              referredReasons: ncdReasons,
            )
          : null;
      final ancStatus = payloads.any((p) => p.assessmentType == 'ANC')
          ? AncStatus.status(
              payloads.firstWhere((p) => p.assessmentType == 'ANC').details,
            )
          : null;
      final pncStatus = payloads.any((p) => p.assessmentType == 'PNC_MOTHER')
          ? PncStatus.status(
              payloads
                  .firstWhere((p) => p.assessmentType == 'PNC_MOTHER')
                  .details,
            )
          : null;

      // One real, persisted pregnancy episode id shared across every payload
      // in this submit — starts/updates/reads the episode in
      // PregnancyEpisodeDao (must run before the saveAssessment loop below so
      // every payload shares the same id; previously this was a fresh random
      // UUID per visit that never linked sequential visits to the same
      // pregnancy).
      String? sharedPregnancyEpisodeId = _pregnancyEpisodeId;
      final isOutcomeVisit = formTypes.contains('pregnancyOutcome');
      if (sharedPregnancyEpisodeId == null) {
        try {
          sharedPregnancyEpisodeId = await _persistPregnancyEpisodeAfterSubmit(
            formTypes: formTypes,
            payloads: payloads,
            assignedAncVisitNo: assignedAncVisitNo,
            assignedPncVisitNo: assignedPncVisitNo,
            newOutcomeEpisode: newOutcomeEpisode,
          );
        } catch (e, st) {
          ConsoleLog.warn(
            '[PregnancyEpisode] persist after submit failed '
            '(${e.runtimeType})',
          );
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: e,
              stack: st,
              library: 'unified_form_notifier',
              context: ErrorDescription('saving the pregnancy episode'),
              silent: !kDebugMode,
            ),
          );
          // An outcome without its episode would go out unlinked and leave
          // the post-submit close to guess: fail the submit so the SK can
          // retry (the retry reuses any episode this attempt created).
          if (isOutcomeVisit) rethrow;
        }
      }
      // Tells VisitFormScreen which episode this outcome belongs to, so its
      // post-submit close never falls back to an earlier pregnancy.
      lastOutcomeEpisodeId = isOutcomeVisit ? sharedPregnancyEpisodeId : null;
      lastOutcomeEpisodeClosed = isOutcomeVisit && newOutcomeEpisode;

      final skLocation = await LocationService.getCurrentPosition(
        source: 'visit',
      );
      for (final payload in payloads) {
        ConsoleLog.banner(
          '[PayloadDebug] submit — ${payload.assessmentType} payload:\n'
          '${const JsonEncoder.withIndent("  ").convert(payload.details)}',
        );
        final rowReferral = referralForAssessment(
          assessmentType: payload.assessmentType,
          referral: referral,
        );
        final id = await _assessmentRepo.saveAssessment(
          assessmentType: payload.assessmentType,
          assessmentDetails: payload.details,
          householdMemberLocalId: _householdMemberLocalId,
          memberId: _memberId,
          householdId: _householdId,
          patientId: _patientId,
          villageId: _villageId,
          encounterId: _encounterId,
          latitude: skLocation.latitude,
          longitude: skLocation.longitude,
          isReferred: rowReferral.isReferred,
          referredReasons: rowReferral.reasons,
          customStatus: payload.assessmentType == 'PWPROFILE'
              ? pwStatus
              : (payload.assessmentType == 'PREGNANCY_OUTCOME' ||
                    payload.assessmentType == 'PREGNANCYOUTCOME')
              ? (poStatus == null || poStatus.isEmpty ? null : poStatus)
              : payload.assessmentType == 'NCD'
              ? (ncdStatus == null || ncdStatus.isEmpty ? null : ncdStatus)
              : payload.assessmentType == 'ANC'
              ? ancStatus
              : payload.assessmentType == 'PNC_MOTHER'
              ? pncStatus
              : payload.assessmentType == 'EYE_CARE'
              ? (eyeCareStatus == null || eyeCareStatus.isEmpty
                    ? null
                    : eyeCareStatus)
              : payload.assessmentType == 'CATARACT'
              ? (cataractStatus == null || cataractStatus.isEmpty
                    ? null
                    : cataractStatus)
              : null,
          pregnancyEpisodeId: sharedPregnancyEpisodeId,
          otherDetails: switch (payload.assessmentType) {
            'NCD' => ncdOtherDetails,
            // Referred only: the not-referred "-1" summary is NCD's own.
            'CATARACT' =>
              cataractNcdProvided && ncdReferred ? ncdOtherDetails : null,
            'EYE_CARE' => eyeCareOtherDetails,
            'CHILDHOOD_VISIT' => childhoodOtherDetails,
            'OTHER_SERVICES' => otherServicesOtherDetails,
            _ => null,
          },
        );
        savedIds.add(id);
        _lastSavedCount = savedIds.length;
        final saved = (id: id, type: payload.assessmentType);
        if (referredBy.contains(payload.assessmentType)) {
          referralOwner ??= saved;
        }
        if (!VisitSummaryDetails.isNeverReferred(payload.assessmentType)) {
          firstReferable ??= saved;
        }
      }
      final referralTarget = referralOwner ?? firstReferable;

      // Childhood: stamp/clear patients.next_due_at from the age-band
      // nextVisitDate on this submit so Home does not keep an older visit's
      // due date when this visit has none (or a newer stamp).
      if (formTypes.contains('pncChild') && _patientId.isNotEmpty) {
        try {
          final localId = await _localPatientId();
          final nextStr = childhoodOtherDetails?['nextVisitDate']?.toString();
          final next = nextStr == null || nextStr.isEmpty
              ? null
              : DateTime.tryParse(nextStr);
          final now = DateTime.now();
          final nowMs = now.millisecondsSinceEpoch;
          // Age-band stamp can still be on/before today after a late visit —
          // don't leave Home stuck on that past milestone.
          final dueMs = next == null
              ? null
              : DateTime(
                  next.year,
                  next.month,
                  next.day,
                ).millisecondsSinceEpoch;
          final dueIsFuture =
              dueMs != null &&
              dueMs >
                  DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
          if (dueIsFuture) {
            await _patientDao.patchVisitTiming(
              patientId: localId,
              lastVisitAt: nowMs,
              nextDueAt: dueMs,
            );
          } else {
            await _patientDao.patchVisitTiming(
              patientId: localId,
              lastVisitAt: nowMs,
              clearNextDueAt: true,
            );
          }
        } catch (e) {
          debugPrint(
            '[ChildhoodNextDue] next_due_at update failed (non-blocking): $e',
          );
        }
      }

      // CCE: bridge referred assessments into the local referrals table so
      // the dashboard bell / drawer see the case without waiting for sync.
      if (isReferred && referralTarget != null) {
        await _ensureLocalReferral(
          assessmentId: referralTarget.id,
          reasons: referredReasons,
          assessmentType: referralTarget.type,
        );
      }
      // Report telemetry last: every clinical write above has succeeded by
      // now, and this call cannot throw (see _emitVisitTelemetry).
      await _emitVisitTelemetry();
      await _emitAnalytics();
      return savedIds;
    } catch (e) {
      _submitError = e.toString();
      rethrow;
    } finally {
      _submitting = false;
      notifyListeners();
    }
  }

  /// Emits one `visit_completed` telemetry event for the weekly report.
  ///
  /// Runs only after every clinical write in [submit] has succeeded, and is
  /// wrapped so a telemetry failure can never turn a saved visit into a
  /// failed one. Buckets are unioned across active programmes (a field shared
  /// by ANC and NCD is one capture opportunity, not two).
  /// Buckets and denominators for [visit_completed], scoped to visible
  /// capture opportunities only.
  ///
  /// AI fills on fields outside the extraction target set (rescued
  /// out-of-programme edits) or not visible on screen must not inflate
  /// [aiFilled] above [extractableVisible].
  @visibleForTesting
  ({
    List<String> captureFieldIds,
    int extractableVisible,
    List<String> aiCorrected,
    List<String> aiAcceptedUnchanged,
    List<String> scanCorrected,
    List<String> scanAcceptedUnchanged,
  })
  telemetryVisitCapture() {
    final b = classifyFieldProvenance();
    // Expanded to leaves, because `aiFilled` records leaves: AI fills
    // `systolic`/`diastolic`/`pulse`, never the `bpLogDetails` container, and
    // it fills `glucose` alongside `glucoseType`. Counting widgets here and
    // leaves there let the numerator exceed the denominator.
    final captureIds = <String>{
      for (final target in b.targetIds.where(_visibleFieldIds.contains))
        ..._captureLeaves(target),
    }.toList()..sort();
    return (
      captureFieldIds: captureIds,
      extractableVisible: captureIds.length,
      aiCorrected: b.aiCorrected.where(captureIds.contains).toList()..sort(),
      aiAcceptedUnchanged:
          b.aiAcceptedUnchanged.where(captureIds.contains).toList()..sort(),
      scanCorrected: b.scanCorrected.where(captureIds.contains).toList()
        ..sort(),
      scanAcceptedUnchanged:
          b.scanAcceptedUnchanged.where(captureIds.contains).toList()..sort(),
    );
  }

  Future<void> _emitVisitTelemetry() async {
    final telemetry = _telemetryService;
    if (telemetry == null) return;
    try {
      final b = classifyFieldProvenance();
      _closeScribeSpanAtSubmit();
      final capture = telemetryVisitCapture();
      // Shared with value-audit and visit-content via [ensureVisitUuid].
      final visitUuid = telemetry.ensureVisitUuid(_encounterId);
      await telemetry.recordVisitCompleted(
        visitUuid: visitUuid,
        programmes: List<String>.from(_activeFormTypes),
        scribeUsed:
            capture.aiCorrected.isNotEmpty ||
            capture.aiAcceptedUnchanged.isNotEmpty ||
            _aiOverriddenFieldIds.isNotEmpty,
        aiCorrected: capture.aiCorrected,
        aiAcceptedUnchanged: capture.aiAcceptedUnchanged,
        scanUsed:
            capture.scanCorrected.isNotEmpty ||
            capture.scanAcceptedUnchanged.isNotEmpty,
        scanCorrected: capture.scanCorrected,
        scanAcceptedUnchanged: capture.scanAcceptedUnchanged,
        manual: b.manual.toList(),
        prefilled: b.prefilled.toList(),
        derived: b.derived.toList(),
        aiOverridden: _aiOverriddenFieldIds.toList(),
        scribeStartedAtMs: _scribeStartedAtMs,
        scribeEndedAtMs: _scribeEndedAtMs,
        manualEditingMs: _manualEditingMs(),
        outcome: asrOutcome,
        failureReasons: asrFailureReasons,
        empty: b.empty.toList(),
        libraryTotal: b.libraryTotal,
        renderedTotal: _renderedFieldCount,
        extractableVisible: capture.extractableVisible,
        captureFieldIds: capture.captureFieldIds,
        durationMs: await _visitDurationMs(),
      );
      await _writeValueAudit(visitUuid);
    } on Object catch (e) {
      debugPrint('[Telemetry] visit_completed not emitted: $e');
    }
  }

  // ── Google Analytics (LEAP-152) ────────────────────────────────────────
  // Separate from the in-house telemetry above: reads the same provenance
  // and changes nothing it reports.

  /// Leaf fields each card can fill, read off [_ancScanFieldMap] /
  /// [_ncdScanFieldMap] themselves (via a card with every value present), so
  /// a field added to a scan map is counted here automatically. Nested
  /// lists such as NCD `bpLogDetails` count as their leaves.
  static final Map<String, Set<String>> _gaScanTargets = {
    'anc': _scanLeaves(
      _ancScanFieldMap(
        const AncVisitExtraction(
          weightKg: 1,
          bpSystolic: 1,
          bpDiastolic: 1,
          fundalHeightCm: 1,
          hemoglobinGmDl: 1,
          glucoseMmolL: 1,
          pulseBpm: 1,
          temperatureF: 1,
          urinaryAlbuminPresent: true,
          urinaryBilirubinPresent: true,
          edemaPresent: true,
          ttTdCompleted: true,
          usgDone: true,
        ),
      ),
    ).union({'lmp'}), // card-header LMP, applied by _applyScannedLmp
    'ncd': _scanLeaves(
      _ncdScanFieldMap(
        const NcdVisitExtraction(
          weightKg: 1,
          heightCm: 1,
          bpSystolic: 1,
          bpDiastolic: 1,
          glucoseMmolL: 1,
          glucoseType: 'FBS',
        ),
      ),
    ),
  };

  static Set<String> _scanLeaves(Map<String, dynamic> scanned) => {
    for (final e in scanned.entries)
      if (e.value is List)
        for (final row in e.value as List)
          if (row is Map) ...row.keys.cast<String>() else e.key
      else
        e.key,
  };

  @visibleForTesting
  static Map<String, Set<String>> get gaScanTargetsForTesting => _gaScanTargets;

  /// Cards whose scan was applied to this form (`anc`, `ncd`).
  final Set<String> _gaScanCards = {};

  /// Fields the card had a value for but the SK had already entered.
  final Set<String> _gaScanSkipped = {};

  /// GA `form_submitted`, one `ai_field_outcome` per AI-related field and
  /// `scribe_result`, after a successful save. Values never leave the phone;
  /// only field ids, outcomes and counts. Never throws.
  Future<void> _emitAnalytics() async {
    try {
      final b = classifyFieldProvenance();
      final capture = telemetryVisitCapture();
      final visibleLeaves = {
        for (final id in _visibleFieldIds) ..._captureLeaves(id),
      };
      final scanTargets = {
        for (final c in _gaScanCards) ...?_gaScanTargets[c],
      }.intersection(visibleLeaves);
      final aiKept = capture.aiAcceptedUnchanged.toSet();
      final aiEdited = capture.aiCorrected.toSet();
      final scanFilled = {...b.scanCorrected, ...b.scanAcceptedUnchanged};
      final scribeUsed =
          _scribeStartedAtMs != null ||
          aiKept.isNotEmpty ||
          aiEdited.isNotEmpty ||
          _aiOverriddenFieldIds.isNotEmpty;
      final scanUsed = _gaScanCards.isNotEmpty;

      String filledBy(String f) {
        if (b.manual.contains(f)) return AnalyticsValue.manual;
        if (scanFilled.contains(f)) return AnalyticsValue.scan;
        if (b.prefilled.contains(f)) return FieldSourceValue.prefilled;
        if (b.derived.contains(f)) return FieldSourceValue.derived;
        return _data.getValue(f) == null
            ? FieldSourceValue.empty
            : AnalyticsValue.other;
      }

      final visit = GaVisit.of(_encounterId);
      final programmes = (List<String>.from(
        _activeFormTypes,
      )..sort()).join(',');
      final aiCount = aiKept.length + aiEdited.length;
      final started = _scribeStartedAtMs;
      final ended = _scribeEndedAtMs;

      Analytics.event(AnalyticsEvent.formSubmitted, {
        AnalyticsParam.visitId: visit?.visitId,
        AnalyticsParam.programmes: programmes,
        AnalyticsParam.fieldsTotal: b.libraryTotal,
        AnalyticsParam.fieldsShown: _renderedFieldCount,
        AnalyticsParam.fieldsExtractable: capture.extractableVisible,
        AnalyticsParam.fieldsAi: aiCount,
        AnalyticsParam.fieldsScan: scanFilled.length,
        AnalyticsParam.fieldsManual: b.manual.length,
        AnalyticsParam.fieldsPrefilled: b.prefilled.length,
        AnalyticsParam.fieldsDerived: b.derived.length,
        AnalyticsParam.fieldsEmpty: b.empty.length,
        AnalyticsParam.formMs: await _visitDurationMs(),
        AnalyticsParam.manualEditMs: _manualEditingMs(),
        AnalyticsParam.scribeUsed: scribeUsed,
        AnalyticsParam.scanUsed: scanUsed,
        AnalyticsParam.micSecTotal: visit?.micSecTotal(2),
        AnalyticsParam.micSessions: visit?.micSessions(2),
        AnalyticsParam.scribeSpanMs:
            started != null && ended != null && ended > started
            ? ended - started
            : null,
      });

      sendAiFieldOutcomes(
        aiFieldOutcomes(
          scribeCapture: capture.captureFieldIds.toSet(),
          aiKept: aiKept,
          aiEdited: aiEdited,
          aiRejected: _aiOverriddenFieldIds.toSet(),
          scribeUsed: scribeUsed,
          scanTargets: scanTargets,
          scanKept: b.scanAcceptedUnchanged,
          scanEdited: b.scanCorrected,
          scanRejected: _gaScanSkipped,
          scanUsed: scanUsed,
          filledBy: filledBy,
        ),
        visitId: visit?.visitId,
        programmes: programmes,
      );

      // Fields outside scribe's capture list, by name (LEAP-152): which
      // fields SKs type or leave empty that scribe doesn't try to fill.
      for (final f in fieldSourcesOutsideCapture(
        capture: capture.captureFieldIds.toSet(),
        manual: b.manual,
        prefilled: b.prefilled,
        derived: b.derived,
        empty: b.empty,
      )) {
        Analytics.event(AnalyticsEvent.fieldSource, {
          AnalyticsParam.visitId: visit?.visitId,
          AnalyticsParam.field: f.field,
          AnalyticsParam.filledBy: f.source,
          AnalyticsParam.programmes: programmes,
        });
      }

      if (scribeUsed) {
        final reasons = asrFailureReasons;
        String? topReason;
        if (reasons != null && reasons.isNotEmpty) {
          topReason =
              (reasons.entries.toList()
                    ..sort((a, b) => b.value.compareTo(a.value)))
                  .first
                  .key;
        }
        Analytics.event(AnalyticsEvent.scribeResult, {
          AnalyticsParam.visitId: visit?.visitId,
          AnalyticsParam.step: 2,
          AnalyticsParam.result: asrOutcome ?? AnalyticsValue.failed,
          AnalyticsParam.failureReason: topReason,
          AnalyticsParam.fieldsFilled: aiCount,
        });
      }

      if (visit != null) {
        if (scribeUsed) visit.markScribeUsed(step: 2);
        if (scanUsed) visit.markScanUsed();
        final ai = aiCount > 0;
        final scan = scanFilled.isNotEmpty;
        final manual = b.manual.isNotEmpty;
        final modes = [ai, scan, manual].where((x) => x).length;
        visit.setInputMode(
          2,
          modes > 1
              ? AnalyticsValue.mixed
              : ai
              ? AnalyticsValue.voice
              : scan
              ? AnalyticsValue.scan
              : AnalyticsValue.manual,
        );
      }
    } on Object catch (e) {
      debugPrint('[Analytics] form events not sent: $e');
    }
  }

  /// Buckets every extraction-target field by how its value got there.
  ///
  /// Exposed for tests: the emission path in [_emitVisitTelemetry] needs a
  /// full [submit] (and therefore real DAOs), so keeping the classification
  /// behind that made it untestable — and it shipped with two wrong buckets
  /// that only a hand ground-truth run caught.
  @visibleForTesting
  ({
    Set<String> aiCorrected,
    Set<String> aiAcceptedUnchanged,
    Set<String> scanCorrected,
    Set<String> scanAcceptedUnchanged,
    Set<String> manual,
    Set<String> prefilled,
    Set<String> derived,
    Set<String> empty,
    Set<String> targetIds,
    int libraryTotal,
  })
  classifyFieldProvenance() {
    final aiCorrected = <String>{};
    final aiAcceptedUnchanged = <String>{};
    final scanCorrected = <String>{};
    final scanAcceptedUnchanged = <String>{};
    final manual = <String>{};
    final prefilled = <String>{};
    final derived = <String>{};
    final empty = <String>{};
    final targetIds = <String>{};
    // One entry per mirror group: six field names for one glucose reading is
    // one capture opportunity and one SK action, so the group is classified
    // once. Without this, editing a mirrored AI value would report several
    // corrections for a single edit.
    final claimedGroups = <int>{};

    for (final programme in _activeFormTypes) {
      for (final def in _extractionTargets(_fieldDefs, programme)) {
        if (!targetIds.add(def.id)) continue;
        // A container is not a field the SK sees; its members are counted
        // individually, so counting it too would double-count the reading.
        if (_compositeMembers.containsKey(def.id)) continue;
        final groupIndex = _mirrorGroups.indexWhere((g) => g.contains(def.id));
        if (groupIndex >= 0 && !claimedGroups.add(groupIndex)) continue;

        final hasValue = _data.getValue(def.id) != null;
        final source = _fieldSources[def.id];
        if (!hasValue) {
          empty.add(def.id);
          continue;
        }
        switch (source) {
          case FieldSource.aiModified:
            aiCorrected.add(def.id);
          case FieldSource.aiPending:
          case FieldSource.aiAccepted:
            // `aiPending` means the SK did not edit it — NOT that they
            // reviewed and approved it, since the live scribe path sets no
            // explicit accept. The correction rate is therefore a lower
            // bound on error, which is why `aiOverridden` is also reported.
            aiAcceptedUnchanged.add(def.id);
          case FieldSource.scanModified:
            scanCorrected.add(def.id);
          case FieldSource.scanPending:
          case FieldSource.scanAccepted:
            // Same "not yet edited ≠ reviewed" caveat as `aiAcceptedUnchanged`
            // above — the scan path also sets no explicit accept.
            scanAcceptedUnchanged.add(def.id);
          case FieldSource.manual:
            manual.add(def.id);
          case FieldSource.prefilled:
            prefilled.add(def.id);
          case FieldSource.derived:
            derived.add(def.id);
          case FieldSource.aiRejected:
          case null:
            // A value with no recorded provenance. Every write path is now
            // classified, so this should not occur — counted as prefilled
            // rather than manual so an unclassified write can never inflate
            // the SK's manual-effort figure again (the defect a ground-truth
            // run caught: 16 reported for 10 typed).
            prefilled.add(def.id);
        }
      }
    }

    // Anything with recorded provenance that the loop above did not reach —
    // typically a field belonging to a programme outside _activeFormTypes
    // (an eye-care or NCD field rendered on a combined visit). Those edits
    // were previously dropped entirely: `eyeTestOutcome` and `referPlace`
    // logged a transition on device and then appeared in no bucket at all.
    //
    // Deliberately NOT added to targetIds: they are real activity to
    // account for, but they were never offered to the extractor, so they
    // are not capture opportunities and must not move the capture rate.
    final classified = {
      ...aiCorrected,
      ...aiAcceptedUnchanged,
      ...scanCorrected,
      ...scanAcceptedUnchanged,
      ...manual,
      ...prefilled,
      ...derived,
      ...empty,
    };
    for (final entry in _fieldSources.entries) {
      final id = entry.key;
      if (classified.contains(id)) continue;
      if (_compositeMembers.containsKey(id)) continue;
      if (_data.getValue(id) == null) continue;
      if (_mirrorGroups.any(
        (g) => g.contains(id) && g.any(classified.contains),
      )) {
        continue; // its group is already represented
      }
      // Only rescue what a human or the AI actually did. `prefilled` and
      // `derived` are system-written; outside the target set they are not
      // actions and not capture opportunities, so sweeping them in would
      // resurrect fields deliberately excluded from the buckets (`bmi` is
      // computed from height/weight and is never a capture opportunity).
      switch (entry.value) {
        case FieldSource.aiModified:
          aiCorrected.add(id);
        case FieldSource.aiPending:
        case FieldSource.aiAccepted:
          aiAcceptedUnchanged.add(id);
        case FieldSource.scanModified:
          scanCorrected.add(id);
        case FieldSource.scanPending:
        case FieldSource.scanAccepted:
          scanAcceptedUnchanged.add(id);
        case FieldSource.manual:
          manual.add(id);
        case FieldSource.prefilled:
        case FieldSource.derived:
        case FieldSource.aiRejected:
          break;
      }
    }

    // "Total fields available in the form": every field declared by any
    // programme the screen rendered, extractable or not. Spans the rendered
    // set (not just _activeFormTypes) so the three denominators nest —
    // visible <= rendered <= in form.
    final countedProgrammes = {..._activeFormTypes, ..._renderedFormTypes};
    final libraryTotal = _fieldDefs.values
        .where((d) => d.programmeIds.any(countedProgrammes.contains))
        .length;

    return (
      aiCorrected: aiCorrected,
      aiAcceptedUnchanged: aiAcceptedUnchanged,
      scanCorrected: scanCorrected,
      scanAcceptedUnchanged: scanAcceptedUnchanged,
      manual: manual,
      prefilled: prefilled,
      derived: derived,
      empty: empty,
      targetIds: targetIds,
      libraryTotal: libraryTotal,
    );
  }

  /// Field ids where AI proposed a value the SK had already filled.
  @visibleForTesting
  Set<String> get aiOverriddenFieldIds => _aiOverriddenFieldIds;

  /// Records the wall-clock bounds of a scribe session that filled this form.
  ///
  /// Called by the screen from the scribe banner's fill callback, which is the
  /// only place that knows whether the batch or the live path ran. Widens the
  /// stored span rather than replacing it, so several sessions on one form
  /// report as one interval.
  ///
  /// Nulls are ignored: a fill that arrives without timing (an older banner, a
  /// path that never recorded) must not clear a span already captured.
  void markScribeSpan({int? startedAtMs, int? endedAtMs}) {
    if (startedAtMs != null &&
        (_scribeStartedAtMs == null || startedAtMs < _scribeStartedAtMs!)) {
      _scribeStartedAtMs = startedAtMs;
    }
    if (endedAtMs != null &&
        (_scribeEndedAtMs == null || endedAtMs > _scribeEndedAtMs!)) {
      _scribeEndedAtMs = endedAtMs;
    }
  }

  /// Closes a scribe span left open by a session still running at submit.
  ///
  /// The banner reports the end from `stop()`, which completes a moment AFTER
  /// this event is assembled — an SK who submits without first switching the
  /// live session off would otherwise record a start and no end, and so no
  /// manual-editing time either. Submitting IS the end of the span: the form
  /// cannot be edited afterwards, and the near-zero editing time that follows
  /// is the true measure for that flow.
  void _closeScribeSpanAtSubmit() {
    if (_scribeStartedAtMs == null || _scribeEndedAtMs != null) return;
    markScribeSpan(endedAtMs: DateTime.now().millisecondsSinceEpoch);
  }

  @visibleForTesting
  void closeScribeSpanAtSubmitForTesting() => _closeScribeSpanAtSubmit();

  /// The in-memory AI-value capture map. Empty unless
  /// [AppConfig.valueAuditEnabled] — which is what the tests pin.
  @visibleForTesting
  Map<String, String?> get aiProposedValuesForTesting =>
      Map.unmodifiable(_aiProposedValues);

  @visibleForTesting
  int? get scribeStartedAtMsForTesting => _scribeStartedAtMs;

  @visibleForTesting
  int? get scribeEndedAtMsForTesting => _scribeEndedAtMs;

  /// Remembers AI's value for [fieldId] if this is the SK's first edit of it.
  ///
  /// Gated on [AppConfig.valueAuditEnabled], so a build without the flag never
  /// holds a clinical value even in memory. Only `aiPending` qualifies: an
  /// `aiModified` source means the SK has already edited this field, so what
  /// is in it now is the SK's value, not AI's.
  void _captureAiValueBeforeFirstEdit(String fieldId) {
    if (!AppConfig.valueAuditEnabled) return;
    // A composite container is not a field the SK sees, and the report names
    // fields the way the rest of the log does — by leaf. Editing a BP reading
    // used to record `bpLogDetails` here while the edited-fields column named
    // `systolic`/`diastolic`, so the two columns could not be reconciled.
    final members = _compositeMembers[fieldId];
    if (members != null) {
      for (final member in members) {
        _captureAiValueBeforeFirstEdit(member);
      }
      return;
    }
    if (_aiProposedValues.containsKey(fieldId)) return;
    if (_groupSourceFor(fieldId) != FieldSource.aiPending) return;
    _aiProposedValues[fieldId] = _stringifyValue(_data.getValue(fieldId));
  }

  /// The form's own rendering of a value, not a re-formatted one.
  ///
  /// A report that shows a clinician what AI proposed has to show what it
  /// actually proposed, so this does not round, parse or infer units.
  static String? _stringifyValue(dynamic raw) {
    if (raw == null) return null;
    // Dart's own toString leaked into the report: a multi-select exported as
    // "[fever, cough]" and a BP reading as "[{systolic: 110, diastolic: 70}]".
    // Neither is what the form shows, which is what this is meant to capture.
    if (raw is List) return raw.map(_stringifyValue).join(', ');
    if (raw is Map) {
      return raw.entries.map((e) => '${e.key}: ${e.value}').join(', ');
    }
    return raw.toString();
  }

  /// Writes the before/after pairs for this visit to the PHI audit table.
  ///
  /// Final values are read HERE, at submit, not when the edit happened: the SK
  /// may edit the same field several times and only the last value reached the
  /// record. [visitUuid] is the same correlator the visit's telemetry event
  /// carries, which is what lets a report join the two streams.
  ///
  /// Never throws — a lost audit row is not worth failing a visit over, the
  /// same stance the telemetry emit takes.
  Future<void> _writeValueAudit(String visitUuid) async {
    if (!AppConfig.valueAuditEnabled) return;
    final dao = _valueAuditDao;
    if (dao == null || _aiProposedValues.isEmpty) return;
    try {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      // Only pairs where the value actually changed. The columns are labelled
      // "(edited fields)" and exist to show where AI was wrong; a field the SK
      // touched without changing (or a composite sibling dragged in by an edit
      // to its neighbour) exports as "Yes -> Yes", which reads as a disagreement
      // that never happened.
      final changed = [
        for (final entry in _aiProposedValues.entries)
          if (_stringifyValue(_data.getValue(entry.key)) != entry.value)
            ValueAuditEntry(
              id: const Uuid().v4(),
              visitUuid: visitUuid,
              fieldId: entry.key,
              aiValue: entry.value,
              finalValue: _stringifyValue(_data.getValue(entry.key)),
              occurredAt: now,
            ),
      ];
      if (changed.isEmpty) return;
      await dao.insertAll(changed);
      debugPrint(
        '[ValueAudit] wrote ${changed.length} pair(s) '
        '(${_aiProposedValues.length} captured, unchanged dropped)',
      );
    } on Object catch (e, st) {
      debugPrint('[ValueAudit] write failed: $e');
      debugPrint('[ValueAudit] $st');
    }
  }

  /// Overall status of AI Scribe on this form, or null when it never ran.
  ///
  /// `success` — fills applied and nothing was rejected.
  /// `partial` — fills applied but some proposals were dropped.
  /// `failed`  — AI proposed things and none of them stuck.
  ///
  /// Deliberately three states rather than a bool: "AI ran and every value was
  /// rejected" and "AI filled the form cleanly" are both non-events under a
  /// success flag, and the difference is the whole point of the metric.
  @visibleForTesting
  String? get asrOutcome {
    final rejected = _asrRejectionCounts.values.fold<int>(0, (a, b) => a + b);
    if (!_anyAiFillApplied && rejected == 0) return null;
    if (!_anyAiFillApplied) return 'failed';
    return rejected == 0 ? 'success' : 'partial';
  }

  /// Why proposals were dropped, by category, or null when none were.
  /// Categories only — never a field id or a value.
  @visibleForTesting
  Map<String, int>? get asrFailureReasons => _asrRejectionCounts.isEmpty
      ? null
      : Map.unmodifiable(_asrRejectionCounts);

  /// Wall-clock from the scribe session ending to now, in ms, or null when no
  /// session ran.
  ///
  /// A proxy for editing effort, not keystroke timing: it includes any pause
  /// the SK took between finishing dictation and submitting. Called at submit,
  /// so "now" is the submit instant. Negative spans (clock adjustment) return
  /// null rather than a nonsense duration.
  int? _manualEditingMs() {
    final ended = _scribeEndedAtMs;
    if (ended == null) return null;
    final elapsed = DateTime.now().millisecondsSinceEpoch - ended;
    return elapsed >= 0 ? elapsed : null;
  }

  /// Test seam for the clear path that drops values along with their
  /// provenance — exercised so a cleared field cannot keep reporting as an
  /// AI disagreement now that the override set is persisted in the draft.
  @visibleForTesting
  void clearPregnancyOutcomeFieldsForTesting(Set<String> fieldIds) =>
      _clearPregnancyOutcomeFields(fieldIds);

  /// Wall-clock duration of this visit, or null when the encounter row cannot
  /// be read. Includes any time the app spent backgrounded, which is why the
  /// report medians these rather than averaging them.
  /// When the assessment form came on screen, set once by [markFormOpened].
  int? _formOpenedAtMs;

  /// Stamps the start of form-completion timing.
  ///
  /// Called when the form is mounted. First call wins: the form screen can
  /// rebuild, and a later stamp would shorten the measured time.
  void markFormOpened() {
    _formOpenedAtMs ??= DateTime.now().millisecondsSinceEpoch;
  }

  /// How long the SK spent on the assessment form.
  ///
  /// Measured from [markFormOpened], NOT from the encounter's `startedAt`.
  /// The encounter is stamped in `EncounterRepository.createVisit()` — the
  /// moment "start visit" is tapped on the dashboard — which is several
  /// screens before the form exists: triage, the symptom picker, and the AI
  /// briefing cards all sit in between. Measuring from there reported whole
  /// visit time under a column labelled form-completion time, running one to
  /// two minutes long on a real assessment.
  ///
  /// Null when the form was never marked open, rather than falling back to
  /// the encounter stamp: a missing measurement is honest, and silently
  /// mixing two different meanings in one column is what this fixes.
  Future<int?> _visitDurationMs() async {
    final openedAt = _formOpenedAtMs;
    if (openedAt == null) {
      debugPrint('[Telemetry] form open never marked — duration not reported');
      return null;
    }
    final elapsed = DateTime.now().millisecondsSinceEpoch - openedAt;
    return elapsed >= 0 ? elapsed : null;
  }

  static int? _asPositiveInt(Object? raw) {
    final n = switch (raw) {
      final int v => v,
      final num v => v.toInt(),
      final String s => int.tryParse(s.trim()),
      _ => null,
    };
    if (n == null || n <= 0) return null;
    return n;
  }

  /// Write PW + ANC episode fields back to the local pregnancy snapshot
  /// (Spice `savePregnancyDetails` / `saveAncPregnancyDetails`).
  /// Starts, updates, or reads the pregnancy episode this visit belongs to,
  /// returning its id for use as the shared `pregnancyEpisodeId` on every
  /// [saveAssessment] call in this submit — the caller must run this
  /// *before* that loop so every payload shares the same real episode id
  /// (previously a fresh random UUID per visit that never actually linked
  /// sequential visits to the same pregnancy).
  Future<String?> _persistPregnancyEpisodeAfterSubmit({
    required List<String> formTypes,
    required List<ProgrammePayload> payloads,
    int? assignedAncVisitNo,
    int? assignedPncVisitNo,
    bool newOutcomeEpisode = false,
  }) async {
    final types = payloads.map((p) => p.assessmentType.toUpperCase()).toSet();
    if (!types.any(kPregnancyEpisodeLinkedTypes.contains)) return null;

    final hasPw =
        types.contains('PWPROFILE') ||
        types.contains('PW_PROFILE') ||
        formTypes.contains('pwProfile');
    final hasAnc = types.contains('ANC');
    final hasPnc = types.contains('PNC_MOTHER') || types.contains('PNC');
    final isOutcome =
        types.contains('PREGNANCY_OUTCOME') ||
        types.contains('PREGNANCYOUTCOME');
    final localId = await _localPatientId();

    // Spice resolvePregnancyOutcomeEpisodeId: an outcome reuses the open
    // episode, but when the latest one is closed (its outcome is already
    // recorded) the outcome gets a new episode. On a delivery visit the PNC
    // below then continues that new episode.
    // [newOutcomeEpisode] is decided once by the caller
    // ([_startsNewOutcomeEpisode]) so it matches the PNC numbering.
    if (newOutcomeEpisode) {
      final created = await _closeNewOutcomeEpisode(localId);
      if (!hasPnc) return created.id;
    } else if (isOutcome && !hasPw && !hasAnc && !hasPnc) {
      final open = await _pregnancyEpisodeDao.openEpisodeFor(localId);
      if (open != null) return open.id;
    }

    if (!hasPw && !hasAnc && !hasPnc) {
      // PREGNANCY_OUTCOME / CHILDHOOD_VISIT / CHILD_MENU only — these read
      // the relevant episode id but don't mutate it, EXCEPT for a direct-
      // entry Pregnancy Outcome (see below). Pregnancy Outcome's actual
      // close normally happens later, in VisitFormScreen's background
      // housekeeping (after this submit returns); a childhood/IMCI visit for
      // an already-born baby must reuse the mother's episode, not start a
      // new one, even if that episode is already closed.
      // CHILDHOOD_VISIT/CHILD_MENU never create an episode.
      final open = await _pregnancyEpisodeDao.openEpisodeFor(localId);
      if (open != null) return open.id;
      return (await _pregnancyEpisodeDao.mostRecentFor(localId))?.id;
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    int? ancNo;
    if (hasAnc) {
      ancNo = _asPositiveInt(
        assignedAncVisitNo ??
            _data.getValue('ancVisitNumber') ??
            _data.getValue('visitNo'),
      );
    }
    int? pncNo;
    if (hasPnc) {
      pncNo = _asPositiveInt(
        assignedPncVisitNo ?? _data.getValue('pncVisitNumber'),
      );
    }

    // Prefer in-memory LMP/EDD from this session; fall back to form LMP.
    int? lmpMs = _lmpDate?.millisecondsSinceEpoch;
    int? eddMs = _eddDate?.millisecondsSinceEpoch;
    if (lmpMs == null) {
      final raw = _data.getValue('lmp')?.toString();
      final parsed = raw == null || raw.isEmpty ? null : DateTime.tryParse(raw);
      if (parsed != null) {
        lmpMs = parsed.millisecondsSinceEpoch;
        eddMs ??= parsed.add(const Duration(days: 280)).millisecondsSinceEpoch;
      }
    }

    final weight = PregnancySnapshotRow.asDouble(_data.getValue('weight'));

    final patch = PregnancySnapshotRow(
      patientId: localId,
      facts: PregnancyFacts.empty,
      updatedAt: nowMs,
      lmpDate: hasPw || hasAnc ? lmpMs : null,
      eddDate: hasPw || hasAnc ? eddMs : null,
      ancVisitNo: ancNo,
      pncVisitNo: pncNo,
      gravida: hasPw || hasAnc
          ? PregnancySnapshotRow.asInt(_data.getValue('gravida'))
          : null,
      parity: hasPw || hasAnc
          ? PregnancySnapshotRow.asInt(_data.getValue('parity'))
          : null,
      livingChildren: hasPw || hasAnc
          ? PregnancySnapshotRow.asInt(_data.getValue('livingChildren'))
          : null,
      ageOfLastChild: hasPw || hasAnc
          ? _data.getValue('ageOfLastChild')?.toString()
          : null,
      pregnancyTest: hasPw ? _data.getValue('pregnancyTest')?.toString() : null,
      previousPregnancyComplications: hasAnc
          ? PregnancySnapshotRow.encodeJsonList(
              _data.getValue('previousPregnancyComplications'),
            )
          : null,
      existingIllness: hasAnc
          ? PregnancySnapshotRow.encodeJsonList(
              _data.getValue('pregnantWomanExistingIllness'),
            )
          : null,
      onTreatment: hasAnc
          ? PregnancySnapshotRow.encodeJsonList(
              _data.getValue('pregnantWomanOnTreatment'),
            )
          : null,
      ttTdCompleted: hasAnc
          ? _data.getValue('ttTdCompleted')?.toString()
          : null,
      facilityIdentifiedForDelivery: hasAnc
          ? _data.getValue('facilityIdentifiedForDelivery')?.toString()
          : null,
      ancWeight: hasAnc ? weight : null,
      lastAncVisitDateMs: hasAnc ? nowMs : null,
    );

    final PregnancyEpisodeRow episode;
    if (hasPw) {
      // New pregnancy episode — mirrors Android's savePregnancyDetails().
      episode = await _pregnancyEpisodeDao.startNewEpisode(
        patientId: localId,
        obstetric: patch,
      );
    } else {
      // ANC/PNC continuity — merge onto the currently open episode. Preserve
      // its existing mission facts first: PregnancyEpisodeDao.updateOpenEpisode
      // merges via PregnancySnapshotRow.mergedWith, which takes patch.facts
      // unconditionally, and this patch's facts are always PregnancyFacts.empty
      // (this method doesn't compute mission facts).
      // PNC alone continues the latest episode, even a closed one (Spice
      // resolveContinuingEpisodeId); see updateLatestEpisode.
      final pncOnly = hasPnc && !hasAnc;
      final existing = pncOnly
          ? await _pregnancyEpisodeDao.openEpisodeFor(localId) ??
                await _pregnancyEpisodeDao.mostRecentFor(localId)
          : await _pregnancyEpisodeDao.openEpisodeFor(localId);
      final withFacts = existing == null
          ? patch
          : patch.copyWith(facts: existing.obstetric.facts);
      episode = pncOnly
          ? await _pregnancyEpisodeDao.updateLatestEpisode(
              patientId: localId,
              patch: withFacts,
              deliveryDateMillis: _deliveryMillisFromDaysSince(),
            )
          : await _pregnancyEpisodeDao.updateOpenEpisode(
              patientId: localId,
              patch: withFacts,
            );
    }
    if (ancNo != null) {
      debugPrint('[AncVisitNo] persisted ancVisitNo=$ancNo patient=$localId');
    }
    if (pncNo != null) {
      debugPrint('[PncVisitNo] persisted pncVisitNo=$pncNo patient=$localId');
    }
    debugPrint(
      '[AncRevisitDebug] WRITE localId=$localId hasPw=$hasPw hasAnc=$hasAnc '
      'episodeId=${episode.id} isOpen=${episode.isOpen} '
      'lastAncVisitDateMs=${episode.obstetric.lastAncVisitDateMs} '
      'highRisk=${episode.obstetric.facts.highRiskPregnantWoman}',
    );
    return episode.id;
  }

  /// The delivery date implied by the PNC form's `daysSinceDelivery`
  /// (calendar days back from today), or null when it is not set.
  int? _deliveryMillisFromDaysSince() {
    final days = _asInt(_data.getValue('daysSinceDelivery'));
    if (days == null || days < 0) return null;
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day - days).millisecondsSinceEpoch;
  }

  /// Whether this submit records a pregnancy outcome on a new episode
  /// (Spice `resolvePregnancyOutcomeEpisodeId`): an outcome-only visit
  /// (no PW / ANC) whose mother has no open episode. The one place this is
  /// decided; the PNC numbering and the episode write both use it.
  Future<bool> _startsNewOutcomeEpisode(
    List<String> formTypes,
    String localId,
  ) async =>
      formTypes.contains('pregnancyOutcome') &&
      !formTypes.contains('pwProfile') &&
      !formTypes.contains('anc') &&
      _pregnancyEpisodeId == null &&
      await _pregnancyEpisodeDao.openEpisodeFor(localId) == null;

  /// Id of the new outcome episode created by an earlier attempt of this
  /// submit, so a retry after a later failure reuses it instead of
  /// creating a second one.
  String? _newOutcomeEpisodeId;

  /// The episode this submit's pregnancy outcome was recorded against, or
  /// null when the visit has no outcome. Read by VisitFormScreen.
  String? lastOutcomeEpisodeId;

  /// True when the submit already closed [lastOutcomeEpisodeId] (a new
  /// outcome episode), so VisitFormScreen must not close it again.
  bool lastOutcomeEpisodeClosed = false;

  @visibleForTesting
  Future<String?> persistPregnancyEpisodeForTesting({
    required List<String> formTypes,
    required List<ProgrammePayload> payloads,
    int? assignedPncVisitNo,
  }) async {
    final localId = await _localPatientId();
    return _persistPregnancyEpisodeAfterSubmit(
      formTypes: formTypes,
      payloads: payloads,
      assignedPncVisitNo: assignedPncVisitNo,
      newOutcomeEpisode: await _startsNewOutcomeEpisode(formTypes, localId),
    );
  }

  /// Records this visit's pregnancy outcome on a new, closed episode, so
  /// the submit's payloads carry its id. Nothing is carried over from the
  /// previous episode: its LMP/EDD, visit counts and risk facts belong to
  /// the earlier pregnancy. A retry of the same submit reuses the episode
  /// the earlier attempt created.
  Future<PregnancyEpisodeRow> _closeNewOutcomeEpisode(String localId) async {
    final earlier = _newOutcomeEpisodeId == null
        ? null
        : await _pregnancyEpisodeDao.byId(_newOutcomeEpisodeId!);
    if (earlier != null) return earlier;
    final created = await _closeNewOutcomeEpisodeOnce(localId);
    _newOutcomeEpisodeId = created.id;
    return created;
  }

  Future<PregnancyEpisodeRow> _closeNewOutcomeEpisodeOnce(
    String localId,
  ) async {
    final poSnapshot = PregnancyOutcomeSnapshotMapper.fromPoData(
      patientId: localId,
      data: _data,
    );
    return _pregnancyEpisodeDao.closeEpisode(
      patientId: localId,
      deliveryDateMillis:
          poSnapshot.deliveryDateMillis ??
          DateTime.now().millisecondsSinceEpoch,
      obstetricPatch: poSnapshot,
      newEpisode: true,
    );
  }

  /// The `eyeCare` card body of a programme payload — the standalone eye care
  /// details and the NCD details both nest it under the same key.
  static Map<String, dynamic>? _eyeCareCardOf(
    List<ProgrammePayload> payloads,
    String assessmentType,
  ) {
    for (final payload in payloads) {
      if (payload.assessmentType != assessmentType) continue;
      final card = payload.details['eyeCare'];
      if (card is Map<String, dynamic>) return card;
    }
    return null;
  }

  /// Inner Eye Problems card from a CATARACT programme payload
  /// (`details.cataract` before the outer menu wrap is applied at sync).
  static Map<String, dynamic>? _cataractCardOf(
    List<ProgrammePayload> payloads,
  ) {
    for (final payload in payloads) {
      if (payload.assessmentType != 'CATARACT') continue;
      final card = payload.details['cataract'];
      if (card is Map<String, dynamic>) return card;
    }
    return null;
  }

  /// Multi-select fields Spice sends as option `value` codes (e.g.
  /// `"shortnessOfBreath"`) rather than the numeric option ids the widgets
  /// store. Translation happens only on the way to the payload so form
  /// visibility rules keyed on option ids/names keep working.
  static const Set<String> _wireOptionValueFields = {
    'ncdSymptoms',
    'dangerSignsExperienced12',
    'dangerSignsExperienced13To27',
    'dangerSignsExperienced28To40',
    'postpartumDangerSigns',
  };

  CanonicalVisitData _withWireOptionValues(CanonicalVisitData data) {
    var out = data;
    for (final fieldId in _wireOptionValueFields) {
      final raw = data.getValue(fieldId);
      if (raw is! List || raw.isEmpty) continue;
      final options = _fieldDefs[fieldId]?.options ?? const <FieldOption>[];
      if (options.isEmpty) continue;
      final mapped = raw.map((entry) {
        final id = FieldOption.coerceId(entry);
        for (final option in options) {
          if (option.id == id) return option.wireValue;
        }
        return entry;
      }).toList();
      out = out.setValue(fieldId, mapped);
    }
    return out;
  }

  /// Non-empty NCD symptom ids/names for referral (Spice getSymptomsList).
  static List<String> _ncdSymptomIds(Object? raw) {
    if (raw is! List || raw.isEmpty) return const [];
    final out = <String>[];
    for (final item in raw) {
      if (item is Map) {
        final name = item['name']?.toString() ?? item['id']?.toString();
        if (name != null && name.isNotEmpty) out.add(name);
      } else {
        final s = item.toString().trim();
        if (s.isNotEmpty &&
            s.toLowerCase() != 'none' &&
            s.toLowerCase() != 'nosymptoms') {
          out.add(s);
        }
      }
    }
    return out;
  }

  /// NCD symptom option `value` codes — same as sync `symptomsLog.ncdSymptoms`
  /// (e.g. `shortnessOfBreath`), not numeric widget ids (`"1"`).
  List<String> _ncdSymptomWireValues(Object? raw) {
    if (raw is! List || raw.isEmpty) return const [];
    final options = _fieldDefs['ncdSymptoms']?.options ?? const <FieldOption>[];
    final out = <String>[];
    for (final item in raw) {
      final id = FieldOption.coerceId(item);
      if (id == null || id.isEmpty) continue;
      final lower = id.toLowerCase();
      if (lower == 'none' || lower == 'nosymptoms') continue;
      String? wire;
      for (final option in options) {
        if (option.id == id || option.wireValue == id || option.name == id) {
          wire = option.wireValue;
          break;
        }
      }
      final token = (wire ?? id).trim();
      if (token.isNotEmpty && !out.contains(token)) out.add(token);
    }
    return out;
  }

  /// English option `name` for NABA (ids like `"3"` → `"Severe vomiting"`).
  /// Falls back to the stored token if the field library has no match.
  List<String> _optionNamesForField(String fieldId, Object? raw) {
    if (raw is! List || raw.isEmpty) return const [];
    final options = _fieldDefs[fieldId]?.options ?? const <FieldOption>[];
    final out = <String>[];
    for (final item in raw) {
      final token = item is Map
          ? (item['value'] ?? item['id'] ?? item['name'])
          : item;
      if (token == null) continue;
      final option = FieldOption.find(token, options);
      final name = (option != null && option.name.trim().isNotEmpty)
          ? option.name.trim()
          : token.toString().trim();
      if (name.isNotEmpty && !out.contains(name)) out.add(name);
    }
    return out;
  }

  /// Local `patients.id` for [_patientId]. Snapshot + programmes are keyed by
  /// the member PK; the visit route often carries `members.patient_id`.
  Future<String> _localPatientId() async {
    if (_patientId.isEmpty) return _patientId;
    try {
      final patient = await _patientDao.byAnyId(_patientId);
      return patient?.id ?? _patientId;
    } catch (_) {
      return _patientId;
    }
  }

  /// Pregnancy snapshot under the local PK, with memberId as a secondary key.
  Future<PregnancySnapshotRow?> pregnancySnapshot() =>
      _pregnancySnapshotForPatient();

  /// The PNC pregnancy-history inputs at submit, read now rather than
  /// relying on the screen's async load having finished.
  ///
  /// - Read succeeds: `ancVisits` is the mother's ANC count, null when she
  ///   has no record (read as none, as Spice's `ancVisitNo ?: 0`).
  /// - Read throws: `unknown` — not "no ANC visits". The mapper then drops
  ///   values pre-filled from her record but keeps the [enteredKeys] the
  ///   SK typed or changed on the card. The failure is reported, so a
  ///   persistent one is visible in release builds too.
  @visibleForTesting
  Future<({int? ancVisits, bool unknown, Set<String> enteredKeys})>
      readPncHistoryForSubmit() async {
    try {
      final snap = await _pregnancySnapshotForPatient();
      return (
        ancVisits: snap?.ancVisitNo,
        unknown: false,
        enteredKeys: const <String>{},
      );
    } catch (e, st) {
      ConsoleLog.warn(
        '[PncHistory] snapshot read failed (${e.runtimeType})',
      );
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: e,
          stack: st,
          library: 'unified_form_notifier',
          context: ErrorDescription('reading the PNC pregnancy history'),
          silent: !kDebugMode,
        ),
      );
      return (
        ancVisits: null,
        unknown: true,
        enteredKeys: {
          for (final k in const ['parity', 'livingChildren'])
            if (_data.getValue(k) != null &&
                _capturedThisVisit.contains(_fieldSources[k]))
              k,
        },
      );
    }
  }

  /// Sources of a value captured during this visit (typed, spoken or
  /// scanned). Anything else — pre-filled from her record, derived, AI
  /// rejected, or with no source (e.g. a draft saved before sources were
  /// recorded) — is not counted as entered.
  static const _capturedThisVisit = {
    FieldSource.manual,
    FieldSource.aiAccepted,
    FieldSource.aiModified,
    FieldSource.aiPending,
    FieldSource.scanAccepted,
    FieldSource.scanModified,
    FieldSource.scanPending,
  };

  /// Pregnancy snapshot under the local PK, with memberId as a secondary key.
  Future<PregnancySnapshotRow?> _pregnancySnapshotForPatient() async {
    final localId = await _localPatientId();
    return _pregnancySnapshotDao.byPatientOrMember(
      localId,
      memberId: _memberId,
    );
  }

  /// Member DOB for the PW age-risk rules. Falls back to the stored age when
  /// no birth date was synced; returns null when neither is known, which makes
  /// [PwRiskFactors] skip the age rules rather than guess.
  Future<DateTime?> _patientDateOfBirth() async =>
      (await _patientDobAndGender()).dob;

  /// The member's date of birth (see [_patientDateOfBirth]) and stored
  /// gender, from one read of the patient record. A failed read gives
  /// neither, so NCD's CVD risk is left out rather than scored on the male
  /// chart by default.
  Future<({DateTime? dob, String? gender})> _patientDobAndGender() async {
    if (_patientId.isEmpty) return (dob: null, gender: null);
    try {
      final patient = await _patientDao.byAnyId(_patientId);
      if (patient == null) return (dob: null, gender: null);
      return (dob: _dobOf(patient), gender: patient.gender);
    } catch (e) {
      debugPrint('[UnifiedForm] patient lookup failed: $e');
      return (dob: null, gender: null);
    }
  }

  static DateTime? _dobOf(Patient patient) {
    final dob = patient.dob;
    if (dob != null && dob.isNotEmpty) {
      final parsed = DateTime.tryParse(dob);
      if (parsed != null) return parsed;
    }
    final age = patient.age;
    if (age != null && age > 0) {
      final now = DateTime.now();
      return DateTime(now.year - age, now.month, now.day);
    }
    return null;
  }

  /// Spice's bundled CVD chart; null (no score) if it fails to load.
  static Future<List<CvdRiskModel>?> _cvdRiskTable() async {
    try {
      return await CvdRiskCalculator.loadTable();
    } catch (e) {
      debugPrint('[UnifiedForm] CVD risk chart not loaded: $e');
      return null;
    }
  }

  /// Creates a local [Referral] for CCE when this visit was referred.
  /// Idempotent on `ref-assess-{assessmentId}` so re-submit does not duplicate.
  Future<void> _ensureLocalReferral({
    required String assessmentId,
    required List<String> reasons,
    String? assessmentType,
  }) async {
    final repo = _referralRepo;
    if (repo == null || _patientId.isEmpty) return;
    final referralId = 'ref-assess-$assessmentId';
    try {
      final existing = await repo.byId(referralId);
      if (existing != null) return;
      final label = reasons.where((r) => r.trim().isNotEmpty).join(', ');
      await repo.create(
        id: referralId,
        patientId: _patientId,
        slaTier: SlaTier.inferFromReason(label.isEmpty ? null : label),
        householdId: _householdId,
        villageId: _villageId,
        diagnosisCode: assessmentType,
        diagnosisLabel: label.isEmpty ? null : label,
        facilityName: _lastReferralFacility,
      );
      debugPrint('[Referral] CCE local create id=$referralId reasons=$label');
    } catch (e) {
      // Non-fatal — assessment is already saved; CCE can catch up on next sync.
      debugPrint('[Referral] CCE local create failed: $e');
    }
  }

  double? _asDoubleField(String k) {
    final v = _data.getValue(k);
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v);
    return null;
  }

  /// Runs clinical evaluators against current form data and returns
  /// Flat form values that UHIS nests under `healthRiskScreening`.
  Map<String, dynamic>? _pwRiskScreeningFromData() {
    final obstetric = _data.getValue('obstetricComplications');
    final medical = _data.getValue('medicalComplications');
    final conditions = _data.getValue('currentMedicalConditions');
    if (obstetric == null && medical == null && conditions == null) {
      return null;
    }
    return {
      'obstetricComplications': ?obstetric,
      'medicalComplications': ?medical,
      'currentMedicalConditions': ?conditions,
    };
  }

  /// Per-assessment clinical inputs for NABA (`naba/generate`).
  ///
  /// Includes [_computeReferral] inputs for NCD/ANC/PNC/childhood, plus
  /// PWPROFILE / FAMILY_PLANNING form context (those programmes have no Step 2
  /// referral card, but NABA still needs the assessment details).
  List<NabaReferralAssessment> _buildNabaReferralAssessments({
    required List<String> formTypes,
    required bool isNcdFollowUp,
    bool ncdReferred = false,
  }) {
    final out = <NabaReferralAssessment>[];
    double? asDouble(String k) => _asDoubleField(k);

    final avgBp = UnifiedPayloadMapper.ncdAvgBp(_data);
    final sys =
        avgBp.systolic?.toDouble() ??
        asDouble('systolic') ??
        asDouble('bloodPressureSystolic');
    final dia =
        avgBp.diastolic?.toDouble() ??
        asDouble('diastolic') ??
        asDouble('bloodPressureDiastolic');
    final glucoseType = _data.getValue('glucoseType') as String?;
    final glVal =
        asDouble('glucoseValue') ??
        asDouble('glucose') ??
        asDouble('fastingBloodSugar') ??
        asDouble('randomBloodSugar');
    final tempF = asDouble('temperature');
    final tempC = tempF == null ? null : fahrenheitToCelsius(tempF);
    final pulse = asDouble('pulse')?.toInt();
    final hemoglobin = asDouble('hemoglobin');
    final oedema = (_data.getValue('oedema') ?? _data.getValue('edema'))
        ?.toString();

    Map<String, dynamic> compact(Map<String, dynamic> raw) {
      final m = <String, dynamic>{};
      raw.forEach((k, v) {
        if (v == null) return;
        if (v is String && v.isEmpty) return;
        if (v is List && v.isEmpty) return;
        m[k] = v;
      });
      return m;
    }

    List<String> stringList(Object? raw) {
      if (raw is! List) return const [];
      return raw
          .map((e) {
            if (e is Map) {
              return (e['value'] ?? e['id'] ?? e['name'])?.toString();
            }
            return e?.toString();
          })
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }

    final includeNcd =
        formTypes.contains('ncd') ||
        (formTypes.contains('cataract') &&
            _data.getValue('ncdServiceProvided')?.toString().toLowerCase() ==
                'yes');
    if (includeNcd) {
      out.add(
        NabaReferralAssessment(
          assessmentType: 'NCD',
          referred: ncdReferred,
          referralInputs: compact({
            'isFollowUpVisit': isNcdFollowUp,
            'systolic': sys,
            'diastolic': dia,
            'glucoseValue': glVal,
            'glucoseType': glucoseType,
            'hba1c': asDouble('hba1c'),
            'ncdSymptoms': _ncdSymptomWireValues(_data.getValue('ncdSymptoms')),
          }),
        ),
      );
    }

    if (formTypes.contains('pwProfile')) {
      out.add(
        NabaReferralAssessment(
          assessmentType: 'PWPROFILE',
          referralInputs: compact({
            'lmp': _data.getValue('lmp')?.toString(),
            'gravida': asDouble('gravida'),
            'parity': asDouble('parity'),
            'livingChildren': asDouble('livingChildren'),
            'ageOfLastChild': _data.getValue('ageOfLastChild')?.toString(),
            'pregnancyTest': _data.getValue('pregnancyTest')?.toString(),
            'obstetricComplications': stringList(
              _data.getValue('obstetricComplications'),
            ),
            'medicalComplications': stringList(
              _data.getValue('medicalComplications'),
            ),
            'currentMedicalConditions': stringList(
              _data.getValue('currentMedicalConditions'),
            ),
          }),
        ),
      );
    }

    // Same fields as UnifiedPayloadMapper._toFamilyPlanning (wire assessment).
    if (formTypes.contains('familyPlanning') ||
        formTypes.contains('family_planning')) {
      out.add(
        NabaReferralAssessment(
          assessmentType: 'FAMILY_PLANNING',
          referralInputs: compact({
            'numberOfLivingChildren': _data
                .getValue('numberOfLivingChildren')
                ?.toString(),
            'ageOfLastChild': UnifiedPayloadMapper.asDobWire(
              _data.getValue('ageOfLastChild'),
            ),
            'desireForChildrenInFuture':
                _data.getValue('desireForChildrenInFuture') ??
                _data.getValue('desireForChildren'),
            'familyPlanningMethods': stringList(
              _data.getValue('familyPlanningMethods'),
            ),
          }),
        ),
      );
    }

    if (formTypes.contains('anc')) {
      out.add(
        NabaReferralAssessment(
          assessmentType: 'ANC',
          referralInputs: compact({
            'bloodPressureSystolic': sys?.toInt(),
            'bloodPressureDiastolic': dia?.toInt(),
            'fundalHeight': asDouble('fundalHeight'),
            'oedema': oedema,
            'weight': asDouble('weight'),
            'height': asDouble('height'),
            'hemoglobin': hemoglobin,
            'urinaryAlbumin': _data.getValue('urinaryAlbumin')?.toString(),
            'urinaryBilirubin': _data.getValue('urinaryBilirubin')?.toString(),
            'urinarySugar': _data.getValue('urinarySugar')?.toString(),
            'bloodSugarFasting': glucoseType == 'fbs' ? glVal : null,
            'bloodSugarRandom': glucoseType != 'fbs' ? glVal : null,
            'glucoseType': glucoseType,
            'dangerSignsExperienced12': _optionNamesForField(
              'dangerSignsExperienced12',
              _data.getValue('dangerSignsExperienced12'),
            ),
            'dangerSignsExperienced13To27': _optionNamesForField(
              'dangerSignsExperienced13To27',
              _data.getValue('dangerSignsExperienced13To27'),
            ),
            'dangerSignsExperienced28To40': _optionNamesForField(
              'dangerSignsExperienced28To40',
              _data.getValue('dangerSignsExperienced28To40'),
            ),
            // _gestationalWeeks first: an LMP entered on this form is stored
            // only as the display string `gestationalWeek` ("14 weeks 3 days"),
            // so neither field id below ever carries it.
            'gestationalWeeks':
                _gestationalWeeks ??
                asDouble('gestationalAge')?.toInt() ??
                asDouble('gestationalWeeks')?.toInt(),
            'temperatureFahrenheit': tempF,
            'temperatureCelsius': tempC,
            'pulse': pulse,
            'ttTdCompleted': _data.getValue('ttTdCompleted')?.toString(),
            'ultrasound': _data.getValue('ultrasound')?.toString(),
            'ancFromMedicalDoctor': _data
                .getValue('ancFromMedicalDoctor')
                ?.toString(),
            'facilityIdentifiedForDelivery': _data
                .getValue('facilityIdentifiedForDelivery')
                ?.toString(),
            'ifaTotalConsumed':
                asDouble('ifaTotalConsumed')?.toInt() ??
                asDouble('ifaTabletsConsumed')?.toInt(),
            'calciumTotalConsumed':
                asDouble('calciumTotalConsumed')?.toInt() ??
                asDouble('calciumTabletsConsumed')?.toInt(),
            'ancVisitNumber':
                _data.getValue('ancVisitNumber') ?? _data.getValue('visitNo'),
          }),
        ),
      );
    }

    if (formTypes.contains('pncMother')) {
      final willEmitPnc =
          !formTypes.contains('pregnancyOutcome') ||
          _data.getValue('deliveryOutcomeType')?.toString() == 'liveBirth';
      if (willEmitPnc) {
        out.add(
          NabaReferralAssessment(
            assessmentType: 'PNC_MOTHER',
            referralInputs: compact({
              'postpartumDangerSigns': stringList(
                _data.getValue('postpartumDangerSigns'),
              ),
              'systolic': sys,
              'diastolic': dia,
              'temperatureFahrenheit': tempF,
              'temperatureCelsius': tempC,
              'pulse': pulse,
              'hemoglobin': hemoglobin,
              'bloodSugarFasting': glucoseType == 'fbs' ? glVal : null,
              'bloodSugarRandom': glucoseType != 'fbs' ? glVal : null,
              'glucoseType': glucoseType,
              'urinaryBilirubin': _data
                  .getValue('urinaryBilirubin')
                  ?.toString(),
              'urinaryAlbumin': _data.getValue('urinaryAlbumin')?.toString(),
              'oedema': oedema,
              'htnPatient': _data.getValue('htnPatient')?.toString(),
              'eclampsia': _data.getValue('eclampsia')?.toString(),
              'onTreatmentHtnEclampsia': _data
                  .getValue('onTreatmentHtnEclampsia')
                  ?.toString(),
              'dmPatient': _data.getValue('dmPatient')?.toString(),
              'gdmPatient': _data.getValue('gdmPatient')?.toString(),
              'onTreatmentDmGdm': _data
                  .getValue('onTreatmentDmGdm')
                  ?.toString(),
              'vitaminAConsumed': _data
                  .getValue('vitaminAConsumed')
                  ?.toString(),
              'daysSinceDelivery': _asInt(_data.getValue('daysSinceDelivery')),
              'ifaTabletsConsumed': _asInt(
                _data.getValue('ifaTabletsConsumed') ??
                    _data.getValue('ifaTotalConsumed'),
              ),
              'calciumTabletsConsumed': _asInt(
                _data.getValue('calciumTabletsConsumed') ??
                    _data.getValue('calciumTotalConsumed'),
              ),
              'familyPlanningMethods': _data
                  .getValue('familyPlanningMethods')
                  ?.toString(),
              'pncVisitNumber':
                  _data.getValue('pncVisitNumber') ?? _data.getValue('visitNo'),
              'deliveryOutcomeType': _data
                  .getValue('deliveryOutcomeType')
                  ?.toString(),
            }),
          ),
        );
      }
    }

    if (formTypes.contains('pncChild')) {
      out.add(
        NabaReferralAssessment(
          assessmentType: 'CHILDHOOD_VISIT',
          referralInputs: compact({
            'childReferral': _data.getValue('childReferral')?.toString(),
          }),
        ),
      );
    }

    if (formTypes.contains('pregnancyOutcome')) {
      out.add(
        NabaReferralAssessment(
          assessmentType: 'PREGNANCYOUTCOME',
          referralInputs: compact(
            UnifiedPayloadMapper.pregnancyOutcomeDetailsForNaba(_data),
          ),
        ),
      );
    }

    // Communicable Diseases: the answers ride to Step 3, which re-runs the
    // rules for its banner and facility picker (Spice summary screen).
    if (formTypes.contains('other_services')) {
      final answers = UnifiedPayloadMapper.otherServicesAnswers(_data);
      out.add(
        NabaReferralAssessment(
          assessmentType: 'OTHER_SERVICES',
          referralInputs: answers,
          referred: OtherServicesReferral.evaluate(
            answers,
            notReferredLabel: '',
          ).referred,
        ),
      );
    }

    return List<NabaReferralAssessment>.unmodifiable(out);
  }

  @visibleForTesting
  List<NabaReferralAssessment> buildNabaReferralAssessmentsForTesting({
    required bool isNcdFollowUp,
  }) => _buildNabaReferralAssessments(
    formTypes: _savedFormTypes,
    isNcdFollowUp: isNcdFollowUp,
  );

  /// The referral [submit] would compute, from the same save list.
  @visibleForTesting
  VisitReferral computeReferralForTesting({
    bool isNcdFollowUp = false,
    DateTime? memberDateOfBirth,
  }) => _computeReferral(
    formTypes: _savedFormTypes,
    isNcdFollowUp: isNcdFollowUp,
    memberDateOfBirth: memberDateOfBirth,
  );

  /// Today's ANC vitals snapshot from the in-progress form (for AI-trend).
  VisitVitals _todayAncVisitVitals() {
    double? asDouble(String k) => _asDoubleField(k);
    return VisitVitals(
      systolic:
          asDouble('systolic')?.toInt() ??
          asDouble('bloodPressureSystolic')?.toInt(),
      diastolic:
          asDouble('diastolic')?.toInt() ??
          asDouble('bloodPressureDiastolic')?.toInt(),
      weight: asDouble('weight'),
      urineProtein: () {
        final v = _data.getValue('urinaryAlbumin');
        if (v == null) return null;
        return v is String ? v : v.toString();
      }(),
    );
  }

  /// Runs every programme's referral rules for this visit and returns a
  /// [VisitReferral]. Called inside [submit] so each saved
  /// [LocalAssessmentEntity] carries its own programme's referral.
  /// [formTypes] is the submit's save list, so a too-early ANC raises
  /// nothing; [VisitReferral.referredBy] also files the local referral under
  /// the programme that raised it.
  VisitReferral _computeReferral({
    required List<String> formTypes,
    bool isNcdFollowUp = false,
    bool risingBpTrend = false,
    DateTime? memberDateOfBirth,
  }) {
    bool referred = false;
    final reasons = <String>[];
    final referredBy = <String>{};
    final reasonsByType = <String, List<String>>{};
    // Every reason belongs to the programme whose rule produced it.
    void addReasons(String type, Iterable<String> r) {
      reasons.addAll(r);
      (reasonsByType[type] ??= <String>[]).addAll(r);
    }

    double? asDouble(String k) => _asDoubleField(k);

    // The `temperature` field is captured in °F (field_library.json
    // `unitMeasurement: "°F"`), but every referral evaluator's fever
    // thresholds are in °C — convert before evaluating, or a normal 98.6°F
    // reading (>= 38.9 raw) reads as a false high fever on every visit.
    double? temperatureCelsius() {
      final f = asDouble('temperature');
      return f == null ? null : fahrenheitToCelsius(f);
    }

    final avgBp = UnifiedPayloadMapper.ncdAvgBp(_data);
    final sys =
        avgBp.systolic?.toDouble() ??
        asDouble('systolic') ??
        asDouble('bloodPressureSystolic');
    final dia =
        avgBp.diastolic?.toDouble() ??
        asDouble('diastolic') ??
        asDouble('bloodPressureDiastolic');
    final glucoseType = _data.getValue('glucoseType') as String?;
    final glVal =
        asDouble('glucoseValue') ??
        asDouble('glucose') ??
        asDouble('fastingBloodSugar') ??
        asDouble('randomBloodSugar');
    final isFbs = glucoseType == 'fbs';

    debugPrint(
      '[Referral] inputs: sys=$sys dia=$dia glVal=$glVal glucoseType=$glucoseType isFbs=$isFbs activeTypes=$formTypes',
    );

    if (formTypes.contains('ncd') ||
        (formTypes.contains('cataract') &&
            _data.getValue('ncdServiceProvided')?.toString().toLowerCase() ==
                'yes')) {
      final symptoms = _ncdSymptomIds(_data.getValue('ncdSymptoms'));
      final result = NcdReferralEvaluator.evaluateBdNcd(
        isFollowUpVisit: isNcdFollowUp,
        useNcdRiskAlgorithm: isNcdFollowUp,
        systolic: sys,
        diastolic: dia,
        glucoseMmol: glVal,
        glucoseType: glucoseType,
        hba1cPercent: asDouble('hba1c'),
        symptoms: symptoms,
      );
      debugPrint(
        '[Referral][NCD] followUp=$isNcdFollowUp required=${result.isReferralRequired} '
        'reasons=${result.referralReasons}',
      );
      if (result.isReferralRequired) {
        // A cataract visit carries its NCD answers in the CATARACT payload.
        final owner = formTypes.contains('ncd') ? 'NCD' : 'CATARACT';
        referred = true;
        addReasons(owner, result.referralReasons);
        referredBy.add(owner);
      }
    }

    if (formTypes.contains('anc')) {
      // Spice calculateRMNCHReferralResult: refer when summary has high-risk
      // and/or gaps; referredReasons use LABEL_* + " - ANC Visit N".
      final ancAssessment = AncAssessment(
        medicalHistoryPhysicalExamination: MedicalHistoryPhysicalExamination(
          bloodPressureSystolic: sys?.toInt(),
          bloodPressureDiastolic: dia?.toInt(),
          fundalHeight: asDouble('fundalHeight'),
          oedema:
              (_data.getValue('oedema') ?? _data.getValue('edema')) as String?,
          weight: asDouble('weight'),
          height: asDouble('height'),
        ),
        pointOfCareInvestigations: PointOfCareInvestigations(
          hemoglobin: asDouble('hemoglobin'),
          urinaryAlbumin: _data.getValue('urinaryAlbumin') as String?,
          urinaryBilirubin: _data.getValue('urinaryBilirubin') as String?,
          urinarySugar: _data.getValue('urinarySugar') as String?,
          bloodSugarFasting: isFbs ? glVal : null,
          bloodSugarRandom: !isFbs ? glVal : null,
        ),
        dangerSignsRiskIdentification: DangerSignsRiskIdentification(
          dangerSignsExperienced12: AncSpiceRules.dangerSignTokens(
            _data.getValue('dangerSignsExperienced12'),
          ),
          dangerSignsExperienced13To27: AncSpiceRules.dangerSignTokens(
            _data.getValue('dangerSignsExperienced13To27'),
          ),
          dangerSignsExperienced28To40: AncSpiceRules.dangerSignTokens(
            _data.getValue('dangerSignsExperienced28To40'),
          ),
        ),
      );
      final ga = ancGestationalAgeWeeks;
      final chronic = AncSpiceRules.chronicIllness(
        existingIllness: _data.getValue('pregnantWomanExistingIllness'),
        onTreatment: _data.getValue('pregnantWomanOnTreatment'),
      );
      // Pre-filled from the PW profile on every visit, but the ANC form
      // shows it only on visit 1 with gravida > 1 — read it only then.
      bool shown(String id) => FieldVisibilityRules.isAncFieldShown(
        id,
        _data,
        gestationalAgeWeeks: ga,
        ancVisitNumber: _ancVisitNumber,
      );
      final history = AncSpiceRules.pregnancyHistory(
        shown('previousPregnancyComplications')
            ? _data.getValue('previousPregnancyComplications')
            : null,
      );
      final risk = AncSpiceRules.highRiskPregnancyInputs(
        dateOfBirth: memberDateOfBirth,
        parity: _data.getValue('parity'),
        ageOfLastChild: _data.getValue('ageOfLastChild'),
      );
      final result = AncReferralEvaluator.evaluate(
        ancAssessment,
        temperatureCelsius: temperatureCelsius(),
        pulseBpm: asDouble('pulse')?.toInt(),
        gestationalAgeWeeks: ga,
        patientAgeYears: risk.ageYears,
        parityCount: risk.parity,
        yearsFromLastBirth: risk.yearsFromLastBirth,
        chronicIllnessUntreated: chronic.untreated,
        chronicIllnessTreated: chronic.treated,
        historyOfConvulsions: history.convulsions,
        historyOfPph: history.pph,
        historyOfSevereAnaemia: history.severeAnaemia,
        historyOfGdm: history.gdm,
        risingBpTrend: risingBpTrend,
      );
      final gaps = AncReferralEvaluator.evaluateGaps(
        gestationalAgeWeeks: ga,
        ttTdCompleted: _data.getValue('ttTdCompleted') as String?,
        ultrasound: _data.getValue('ultrasound') as String?,
        ancFromMedicalDoctor: _data.getValue('ancFromMedicalDoctor') as String?,
        facilityIdentifiedForDelivery:
            _data.getValue('facilityIdentifiedForDelivery') as String?,
        ifaTotalConsumed:
            asDouble('ifaTotalConsumed')?.toInt() ??
            asDouble('ifaTabletsConsumed')?.toInt(),
        calciumTotalConsumed:
            asDouble('calciumTotalConsumed')?.toInt() ??
            asDouble('calciumTabletsConsumed')?.toInt(),
        previousAncVisits: _previousAncVisits,
        ifaShown: shown('ifaTotalConsumed'),
        calciumShown: shown('calciumTotalConsumed'),
      );
      final hasHighRisk = result.isReferralRequired;
      final hasGaps = gaps.hasGaps;
      debugPrint(
        '[Referral][ANC] highRisk=$hasHighRisk gaps=$hasGaps '
        'risingBpTrend=$risingBpTrend '
        'emergency=${result.emergencyConditions} '
        'nonEmergency=${result.nonEmergencyConditions} gapsList=${gaps.gaps}',
      );
      if (hasHighRisk || hasGaps) {
        referred = true;
        referredBy.add('ANC');
      }
      addReasons(
        'ANC',
        AncStatus.referredReasons(
          hasHighRisk: hasHighRisk,
          hasGaps: hasGaps,
          visitNo:
              _data.getValue('ancVisitNumber') ?? _data.getValue('visitNo'),
        ),
      );
      // Surface the AI-trend wire reason for timeline / detail localization
      // (Spice LABEL_* reasons stay first; this is an extra display token).
      if (risingBpTrend && !reasons.contains(kAncRisingBpTrendCondition)) {
        addReasons('ANC', const [kAncRisingBpTrendCondition]);
      }
    }

    if (formTypes.contains('pncMother')) {
      // Combined delivery visit: PNC referral only applies on live birth
      // (same gate as payload emit). Abortion/maternal death skip PNC.
      final willEmitPnc =
          !formTypes.contains('pregnancyOutcome') ||
          _data.getValue('deliveryOutcomeType')?.toString() == 'liveBirth';
      if (willEmitPnc) {
        // Spice refers on the motherRisks / pncGaps it sends, so read them
        // from the payload itself: referral and payload always agree.
        final pnc = UnifiedPayloadMapper.pncMotherDetails(
          _withWireOptionValues(_data),
          // Same default as decompose: a delivery visit is PNC visit 1.
          defaultVisitNo: formTypes.contains('pregnancyOutcome') ? 1 : null,
        );
        final hasHighRisk = pnc.containsKey('motherRisks');
        final hasGaps = pnc.containsKey('pncGaps');
        debugPrint(
          '[Referral][PNC] highRisk=$hasHighRisk gaps=$hasGaps '
          'risks=${pnc['motherRisks']} gapsList=${pnc['pncGaps']}',
        );
        if (hasHighRisk || hasGaps) {
          referred = true;
          referredBy.add('PNC_MOTHER');
        }
        // Spice labels only — detailed risks travel in motherRisks / pncGaps.
        addReasons(
          'PNC_MOTHER',
          PncStatus.referredReasons(
            hasHighRisk: hasHighRisk,
            hasGaps: hasGaps,
            visitNo: pnc['visitNo'],
          ),
        );
      }
    }

    // Communicable Diseases: Spice OtherServicesReferralEvaluator. Reasons
    // are English; "Not Referred" (UI language) when no rule matched, kept
    // off the visit-level reasons like the childhood visit's.
    if (formTypes.contains('other_services')) {
      final os = OtherServicesReferral.evaluate(
        _data.values,
        notReferredLabel: OtherServicesStrings.notReferred,
      );
      if (os.referred) {
        referred = true;
        referredBy.add('OTHER_SERVICES');
        addReasons('OTHER_SERVICES', os.reasons);
      } else {
        (reasonsByType['OTHER_SERVICES'] ??= <String>[]).addAll(os.reasons);
      }
    }

    // Childhood visit: SK-selected childReferral (Spice anyIllness → referral).
    if (formTypes.contains('pncChild')) {
      final childRef = _data
          .getValue('childReferral')
          ?.toString()
          .trim()
          .toLowerCase();
      final childReferred = childRef == 'yes';
      if (childReferred) {
        referred = true;
        referredBy.add('CHILDHOOD_VISIT');
      }
      final childReasons = ChildhoodVisit.referredReasons(
        referred: childReferred,
        visitNo: _data.getValue('childVisitNumber'),
      );
      if (childReferred) {
        addReasons('CHILDHOOD_VISIT', childReasons);
      } else {
        // Not referred: Spice still stamps "Childhood Visit  N" on the row's
        // referredReasons, but it is not a referral reason for the visit, so
        // it stays out of the Step 3 card and the local referral record.
        (reasonsByType['CHILDHOOD_VISIT'] ??= <String>[]).addAll(childReasons);
      }
    }

    debugPrint('[Referral] RESULT: isReferred=$referred  reasons=$reasons');
    return VisitReferral(
      referred: referred,
      reasons: List<String>.unmodifiable(reasons),
      referredBy: Set<String>.unmodifiable(referredBy),
      reasonsByType: Map<String, List<String>>.unmodifiable({
        for (final e in reasonsByType.entries)
          e.key: List<String>.unmodifiable(e.value),
      }),
    );
  }

  /// Debounced — schedules [_persistDraftNow], coalescing rapid keystrokes
  /// into a single DB write. See [_saveDraftTimer].
  void _saveDraft() {
    _saveDraftTimer?.cancel();
    _saveDraftTimer = Timer(
      const Duration(milliseconds: 400),
      _persistDraftNow,
    );
  }

  void _persistDraftNow() {
    _saveDraftTimer = null;
    final row = AssessmentDraftRow(
      encounterId: _encounterId,
      patientId: _patientId,
      memberId: _memberId,
      activatedProgrammes: jsonEncode(_activeFormTypes),
      fieldValues: jsonEncode(_data.values),
      sectionStatus: '{}',
      fieldSources: jsonEncode({
        'sources': _fieldSources.map((k, v) => MapEntry(k, v.name)),
        'segments': _fieldSourceSegments,
        // Rides the same blob so no schema change is needed. Without this a
        // notifier rebuild mid-visit (changing programme selection disposes
        // the form) reset the disagreement count to zero, while corrections
        // survived — quietly understating how often AI was overruled.
        'aiOverridden': _aiOverriddenFieldIds.toList(),
      }),
    );
    _draftDao.saveDraft(row).catchError((e) {
      debugPrint('[UnifiedForm] autosave error: $e');
    });
  }

  @override
  void dispose() {
    // Flush any pending debounced save so the last keystroke before
    // navigating away isn't lost — don't just cancel it.
    if (_saveDraftTimer != null) {
      _saveDraftTimer!.cancel();
      _persistDraftNow();
    }
    super.dispose();
  }
}

/// Referral computed for one visit by [UnifiedFormNotifier]'s referral rules.
///
/// [referred] / [reasons] are the visit's (Step 3, NABA, the local referral
/// alert); each saved assessment carries only its own programme's part —
/// [referredBy] and [reasonsByType], keyed by assessment type
/// (`NCD` / `CATARACT`, `ANC`, `PNC_MOTHER`, `CHILDHOOD_VISIT`).
class VisitReferral {
  const VisitReferral({
    required this.referred,
    required this.reasons,
    required this.referredBy,
    required this.reasonsByType,
  });

  final bool referred;
  final List<String> reasons;

  /// Assessment types whose rules raised the referral.
  final Set<String> referredBy;

  /// Reasons each assessment type produced — sent even when not referred
  /// (Android's ANC / PNC visit label, e.g. `"ANC Visit  2"`).
  final Map<String, List<String>> reasonsByType;
}
