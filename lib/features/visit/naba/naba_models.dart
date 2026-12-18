/// Dart models for the AI Next Best Action (NABA) service.
///
/// Mirrors the NABA response of `spice_next_ai.api.naba.generate` (Frappe),
/// which is the ai-scribe-service `NabaResponse` plus `citations` and
/// `visuals`.
///
/// Every [NabaResponse] carries a mandatory [RationalePayload] (architecture.md §5.2).
/// The response is a *proposal* — FHIR resources are written only after the SK accepts.
library;

// ── Inbound sub-models ────────────────────────────────────────────────────────

class NabaLabResult {
  const NabaLabResult({
    required this.name,
    required this.value,
    required this.unit,
    this.referenceRange,
    this.abnormal = false,
    this.loincCode,
  });

  final String name;
  final String value;
  final String unit;
  final String? referenceRange;
  final bool abnormal;
  final String? loincCode;

  Map<String, dynamic> toJson() => {
    'name': name,
    'value': value,
    'unit': unit,
    if (referenceRange != null) 'referenceRange': referenceRange,
    'abnormal': abnormal,
    if (loincCode != null) 'loincCode': loincCode,
  };
}

class NabaVitalSnapshot {
  const NabaVitalSnapshot({
    this.bloodPressureSystolic,
    this.bloodPressureDiastolic,
    this.weight,
    this.temperature,
    this.glucoseFasting,
    this.glucoseRandom,
    this.glucoseUnit,
    this.spO2,
    this.heartRate,
    this.bmi,
  });

  final int? bloodPressureSystolic;
  final int? bloodPressureDiastolic;
  final double? weight;
  final double? temperature;
  final double? glucoseFasting;
  final double? glucoseRandom;
  final String? glucoseUnit;
  final int? spO2;
  final int? heartRate;
  final double? bmi;

  Map<String, dynamic> toJson() => {
    if (bloodPressureSystolic != null)
      'bloodPressureSystolic': bloodPressureSystolic,
    if (bloodPressureDiastolic != null)
      'bloodPressureDiastolic': bloodPressureDiastolic,
    if (weight != null) 'weight': weight,
    if (temperature != null) 'temperature': temperature,
    if (glucoseFasting != null) 'glucoseFasting': glucoseFasting,
    if (glucoseRandom != null) 'glucoseRandom': glucoseRandom,
    if (glucoseUnit != null) 'glucoseUnit': glucoseUnit,
    if (spO2 != null) 'spO2': spO2,
    if (heartRate != null) 'heartRate': heartRate,
    if (bmi != null) 'bmi': bmi,
  };
}

/// One earlier encounter, as the backend's `PriorVisitSummary`.
///
/// [date] is an ISO-8601 string, never an epoch int: the server declares it
/// `date: str` and Pydantic does not coerce int to str, so a number 422s the
/// whole request.
class NabaPriorVisit {
  const NabaPriorVisit({
    required this.date,
    this.programme,
    this.keyFindings = const [],
    this.actionsTaken = const [],
    this.vitals,
  });

  final String date;
  final String? programme;
  final List<String> keyFindings;
  final List<String> actionsTaken;

  /// What was measured at that visit, for trend and repeat-reading reasoning.
  ///
  /// Reuses [NabaVitalSnapshot] rather than declaring its own shape: its field
  /// names and types already match the server's `VitalSnapshot`, and every one
  /// is null-guarded in `toJson`, so a value that could not be parsed is
  /// omitted rather than sent as an empty string — which would 422.
  final NabaVitalSnapshot? vitals;

  Map<String, dynamic> toJson() => {
    'date': date,
    if (programme != null) 'programme': programme,
    'keyFindings': keyFindings,
    'actionsTaken': actionsTaken,
    if (vitals != null) 'vitals': vitals!.toJson(),
  };
}

/// One assessment's clinical inputs for NABA.
///
/// For referral programmes, mirrors Flutter `_computeReferral` inputs so the
/// backend can recompute the same rules. For `PWPROFILE` / `FAMILY_PLANNING`,
/// carries form context (those flows have no Step 2 referral card).
class NabaReferralAssessment {
  const NabaReferralAssessment({
    required this.assessmentType,
    required this.referralInputs,
    this.referred = false,
  });

  /// This assessment's own referral (NCD: Spice dates a referred NCD
  /// visit +5 days). Local only: not sent to NABA.
  final bool referred;

  /// Wire assessment type: `ANC`, `NCD`, `PNC_MOTHER`, `CHILDHOOD_VISIT`,
  /// `PREGNANCYOUTCOME`, `CHILD_IMMUNIZATION`, `PWPROFILE`,
  /// `FAMILY_PLANNING`, …
  final String assessmentType;

  /// Clinical fields for this assessment type (referral inputs, or form
  /// context for PW / FP).
  final Map<String, dynamic> referralInputs;

  Map<String, dynamic> toJson() => {
    'assessmentType': assessmentType,
    'referralInputs': referralInputs,
  };
}

/// LMPs further back than this are a data-entry error, not a pregnancy
/// (same bound as the backend's `_MAX_GESTATIONAL_WEEKS`).
const int _maxNabaGestationalWeeks = 45;

/// [weeks] when it is a plausible gestational age (0..45), else null. The one
/// bound every NABA gestational-age input passes through.
int? plausibleGestationalWeeks(int? weeks) =>
    weeks != null && weeks >= 0 && weeks <= _maxNabaGestationalWeeks
    ? weeks
    : null;

/// Whole weeks from [lmp] to now, null for an LMP in the future. Days are
/// checked first: ~/ truncates, so an LMP up to 6 days ahead would otherwise
/// pass as week 0.
int? _weeksSinceLmp(DateTime lmp) {
  final days = DateTime.now().difference(lmp).inDays;
  return days >= 0 ? days ~/ 7 : null;
}

/// Top-level [NabaRequest.gestationalWeeks]: visit snapshot first, then the
/// Step 2 ANC assessment, then the LMP entered on this visit's PW profile
/// (a pregnancy registered today has no snapshot yet), then LMP
/// back-calculation from the snapshot. Every candidate must be plausible
/// ([plausibleGestationalWeeks]) or the next source is tried.
int? resolveNabaGestationalWeeks({
  int? visitGestationalWeeks,
  int? lmpMs,
  List<NabaReferralAssessment> assessments = const [],
}) {
  final visit = plausibleGestationalWeeks(visitGestationalWeeks);
  if (visit != null) return visit;
  for (final a in assessments) {
    if (a.assessmentType != 'ANC') continue;
    final raw = a.referralInputs['gestationalWeeks'];
    final weeks = plausibleGestationalWeeks(raw is num ? raw.toInt() : null);
    if (weeks != null) return weeks;
  }
  for (final a in assessments) {
    if (a.assessmentType != 'PWPROFILE') continue;
    final lmp = DateTime.tryParse(a.referralInputs['lmp']?.toString() ?? '');
    if (lmp == null) continue;
    final weeks = plausibleGestationalWeeks(_weeksSinceLmp(lmp));
    if (weeks != null) return weeks;
  }
  if (lmpMs != null) {
    return plausibleGestationalWeeks(
      _weeksSinceLmp(DateTime.fromMillisecondsSinceEpoch(lmpMs)),
    );
  }
  return null;
}

/// ANC visits always declare pregnancy for the NABA backend prompt context.
bool resolveNabaIsPregnant(List<String> activeProgrammes) {
  return activeProgrammes.any((p) => p.toUpperCase() == 'ANC');
}

// ── Primary request ───────────────────────────────────────────────────────────

class NabaRequest {
  const NabaRequest({
    required this.requestId,
    required this.patientId,
    this.visitUuid,
    this.appLanguage = 'bn',
    this.visitType = 'routine',
    this.aiScribeConfidence = 1.0,
    this.clinicalRuleIds = const [],
    this.ageYears,
    this.sex,
    this.activeProgrammes = const [],
    this.gestationalWeeks,
    this.isPregnant,
    this.aiDetectedSymptoms = const [],
    this.manuallySelectedSymptoms = const [],
    this.scribeTranscriptExcerpt,
    this.currentVitals,
    this.labResults = const [],
    this.currentMedications = const [],
    this.medicationAdherence,
    this.priorVisits = const [],
    this.openFollowUps = const [],
    this.riskIndicators = const [],
    this.assessments = const [],
    this.isReferred = false,
    this.referredReasons = const [],
    this.referralReason,
  });

  final String requestId;
  final String patientId;

  /// Per-visit telemetry correlator (same as visit-content / value-audit /
  /// `visit_completed`). Distinct from [requestId], which is the encounter id.
  final String? visitUuid;

  /// SK's app locale (`bn` / `en`). The backend appends an output-language
  /// instruction keyed off this, so clinical copy — including the referral
  /// banner's reason — comes back in the SK's language instead of English.
  final String appLanguage;
  final String visitType;
  final double aiScribeConfidence;
  final List<String> clinicalRuleIds;
  final int? ageYears;
  final String? sex;
  final List<String> activeProgrammes;
  final int? gestationalWeeks;
  final bool? isPregnant;
  final List<String> aiDetectedSymptoms;
  final List<String> manuallySelectedSymptoms;
  final String? scribeTranscriptExcerpt;
  final NabaVitalSnapshot? currentVitals;
  final List<NabaLabResult> labResults;
  final List<String> currentMedications;
  final String? medicationAdherence;
  final List<NabaPriorVisit> priorVisits;
  final List<Map<String, dynamic>> openFollowUps;
  final List<String> riskIndicators;

  /// Per-assessment referral inputs (same fields Flutter uses clinically).
  final List<NabaReferralAssessment> assessments;

  /// Step 2 clinical referral flag (same gate as the Step 3 referral card).
  final bool isReferred;

  /// Step 2 wire reasons shown on the offline referral card (bullets).
  final List<String> referredReasons;

  /// Joined referral-card body text (offline card copy / clinical fallback).
  final String? referralReason;

  Map<String, dynamic> toJson() => {
    'requestId': requestId,
    'patientId': patientId,
    if (visitUuid != null && visitUuid!.isNotEmpty) 'visitUuid': visitUuid,
    'appLanguage': appLanguage,
    'visitType': visitType,
    'aiScribeConfidence': aiScribeConfidence,
    'clinicalRuleIds': clinicalRuleIds,
    if (ageYears != null) 'ageYears': ageYears,
    if (sex != null) 'sex': sex,
    'activeProgrammes': activeProgrammes,
    if (gestationalWeeks != null) 'gestationalWeeks': gestationalWeeks,
    if (isPregnant != null) 'isPregnant': isPregnant,
    'aiDetectedSymptoms': aiDetectedSymptoms,
    'manuallySelectedSymptoms': manuallySelectedSymptoms,
    if (scribeTranscriptExcerpt != null)
      'scribeTranscriptExcerpt': scribeTranscriptExcerpt,
    if (currentVitals != null) 'currentVitals': currentVitals!.toJson(),
    if (labResults.isNotEmpty)
      'labResults': labResults.map((l) => l.toJson()).toList(),
    'currentMedications': currentMedications,
    if (medicationAdherence != null) 'medicationAdherence': medicationAdherence,
    'priorVisits': priorVisits.map((v) => v.toJson()).toList(),
    'openFollowUps': openFollowUps,
    'riskIndicators': riskIndicators,
    if (assessments.isNotEmpty)
      'assessments': assessments.map((a) => a.toJson()).toList(),
    'isReferred': isReferred,
    'referredReasons': referredReasons,
    if (referralReason != null && referralReason!.isNotEmpty)
      'referralReason': referralReason,
  };
}

// ── Outbound sub-models ───────────────────────────────────────────────────────

class NabaRationale {
  const NabaRationale({
    required this.guidelineIds,
    this.guidelineNote,
    required this.sourceObservations,
    this.observationNote,
    required this.modelVersion,
    required this.confidence,
    required this.humanReviewRequired,
  });

  final List<String> guidelineIds;
  final String? guidelineNote;
  final List<String> sourceObservations;
  final String? observationNote;
  final String modelVersion;
  final double confidence;
  final bool humanReviewRequired;

  factory NabaRationale.fromJson(Map<String, dynamic> j) => NabaRationale(
    guidelineIds: List<String>.from(j['guidelineIds'] ?? []),
    guidelineNote: j['guidelineNote'] as String?,
    sourceObservations: List<String>.from(j['sourceObservations'] ?? []),
    observationNote: j['observationNote'] as String?,
    modelVersion: j['modelVersion'] as String? ?? '',
    confidence: (j['confidence'] as num?)?.toDouble() ?? 0.0,
    humanReviewRequired: j['humanReviewRequired'] as bool? ?? false,
  );
}

class NabaVisitSummary {
  const NabaVisitSummary({required this.title, required this.summary});
  final String title;
  final String summary;
  factory NabaVisitSummary.fromJson(Map<String, dynamic> j) => NabaVisitSummary(
    title: j['title'] as String? ?? '',
    summary: j['summary'] as String? ?? '',
  );
}

class NabaClinicalFinding {
  const NabaClinicalFinding({
    required this.severity,
    required this.finding,
    required this.reason,
    required this.confidence,
    this.guidelineId,
    this.conflict = false,
  });

  final String severity; // 'High' | 'Medium' | 'Low'
  final String finding;
  final String reason;
  final double confidence;
  final String? guidelineId;
  final bool conflict;

  factory NabaClinicalFinding.fromJson(Map<String, dynamic> j) =>
      NabaClinicalFinding(
        severity: j['severity'] as String? ?? 'Low',
        finding: j['finding'] as String? ?? '',
        reason: j['reason'] as String? ?? '',
        confidence: (j['confidence'] as num?)?.toDouble() ?? 0.0,
        guidelineId: j['guidelineId'] as String?,
        conflict: j['conflict'] as bool? ?? false,
      );
}

class NabaNextAction {
  const NabaNextAction({
    required this.priority,
    required this.action,
    required this.urgency,
    this.programme,
  });

  final int priority;
  final String action;
  final String urgency; // 'Now' | 'Today' | 'This week' | 'Routine'
  final String? programme;

  factory NabaNextAction.fromJson(Map<String, dynamic> j) => NabaNextAction(
    priority: (j['priority'] as num?)?.toInt() ?? 0,
    action: j['action'] as String? ?? '',
    urgency: j['urgency'] as String? ?? 'Routine',
    programme: j['programme'] as String?,
  );
}

class NabaReferralRecommendation {
  const NabaReferralRecommendation({
    required this.required_,
    this.destination,
    this.urgency,
    this.reason,
    this.guidelineId,
  });

  final bool required_;
  final String? destination;
  final String? urgency;
  final String? reason;
  final String? guidelineId;

  factory NabaReferralRecommendation.fromJson(Map<String, dynamic> j) =>
      NabaReferralRecommendation(
        required_: j['required'] as bool? ?? false,
        destination: j['destination'] as String?,
        urgency: j['urgency'] as String?,
        reason: j['reason'] as String?,
        guidelineId: j['guidelineId'] as String?,
      );
}

class NabaFollowUpItem {
  const NabaFollowUpItem({
    required this.activity,
    required this.timeline,
    this.programme,
    this.resolvedDate,
  });

  final String activity;
  final String timeline;
  final String? programme;

  /// Exact date to pre-fill in the follow-up date picker, when already known
  /// precisely (e.g. EPI's next milestone date) — checked first by
  /// `_FollowUpDateRowState.resolveDate()`/`_initialDate()` ahead of the
  /// programme-day-offset / timeline-regex heuristics used for every other
  /// programme. Never populated by [fromJson] — the backend NABA response has
  /// no equivalent field, so AI-path items always fall back to timeline-based
  /// resolution unchanged.
  final DateTime? resolvedDate;

  factory NabaFollowUpItem.fromJson(Map<String, dynamic> j) => NabaFollowUpItem(
    activity: j['activity'] as String? ?? '',
    timeline: j['timeline'] as String? ?? '',
    programme: j['programme'] as String?,
  );
}

// ── Primary response ──────────────────────────────────────────────────────────

/// One guideline image as listed in a NABA response's `visuals` block.
class NabaVisualImage {
  const NabaVisualImage({
    required this.visualKey,
    required this.order,
    required this.sha256,
    required this.imagePath,
  });

  /// Stable server key, e.g. `anc-1-1-01`.
  final String visualKey;

  /// Position within its guideline pointer (1 = first).
  final int order;

  /// SHA-256 of the SVG bytes — also the server's ETag and the cache key.
  final String sha256;

  /// Server path to `GET` the SVG (relative to the Frappe base URL).
  final String imagePath;

  /// Null when a required field is missing or blank.
  static NabaVisualImage? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['visualKey'];
    final sha = raw['sha256'];
    final path = raw['imagePath'];
    if (key is! String || key.isEmpty) return null;
    if (sha is! String || sha.isEmpty) return null;
    if (path is! String || path.isEmpty) return null;
    final order = raw['order'];
    return NabaVisualImage(
      visualKey: key,
      order: order is num ? order.toInt() : 0,
      sha256: sha,
      imagePath: path,
    );
  }
}

/// A guideline pointer's captions and images (`visuals[pointerId]`).
class NabaGuidelineVisual {
  const NabaGuidelineVisual({
    required this.captionEn,
    required this.captionBn,
    required this.captionBnMachine,
    required this.images,
  });

  final String captionEn;
  final String captionBn;

  /// True when [captionBn] is machine-translated and not yet clinically
  /// reviewed. Shown as-is (product decision).
  final bool captionBnMachine;

  /// Sorted by [NabaVisualImage.order], ascending.
  final List<NabaVisualImage> images;

  /// Caption in the app's language; empty when none is stored for it.
  String captionFor({required bool bangla}) =>
      (bangla ? captionBn : captionEn).trim();

  static NabaGuidelineVisual? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final rawImages = raw['images'];
    final images = <NabaVisualImage>[
      if (rawImages is List)
        for (final i in rawImages) ?NabaVisualImage.tryParse(i),
    ]..sort((a, b) => a.order.compareTo(b.order));
    final en = raw['captionEn'];
    final bn = raw['captionBn'];
    return NabaGuidelineVisual(
      captionEn: en is String ? en : '',
      captionBn: bn is String ? bn : '',
      captionBnMachine: raw['captionBnMachine'] == true,
      images: List.unmodifiable(images),
    );
  }
}

/// Parses the `visuals` block; anything malformed is dropped, never thrown.
Map<String, NabaGuidelineVisual> parseNabaVisuals(Object? raw) {
  if (raw is! Map) return const {};
  final out = <String, NabaGuidelineVisual>{};
  raw.forEach((key, value) {
    if (key is! String) return;
    final visual = NabaGuidelineVisual.tryParse(value);
    if (visual != null) out[key] = visual;
  });
  return Map.unmodifiable(out);
}

/// Parses the `citations` block: field name → one id list per item.
Map<String, List<List<String>>> parseNabaCitations(Object? raw) {
  if (raw is! Map) return const {};
  final out = <String, List<List<String>>>{};
  raw.forEach((field, rows) {
    if (field is! String || rows is! List) return;
    out[field] = List.unmodifiable([
      for (final row in rows)
        List<String>.unmodifiable(
          row is List ? row.whereType<String>() : const <String>[],
        ),
    ]);
  });
  return Map.unmodifiable(out);
}

/// `modelVersion` values the app itself produces (the server sends its own).
abstract final class NabaModelVersion {
  /// Today's local rule-based care plan.
  static const String ruleBasedFallback = 'rule-based-fallback';

  /// A care plan composed on the device from the downloaded guideline packs.
  static const String offlineGuideline = 'offline-guideline-v1';
}

/// Which guideline pack version produced a response (server `GuidelinePackRef`).
class NabaGuidelinePackRef {
  const NabaGuidelinePackRef({
    required this.programme,
    required this.packVersion,
    this.pointerCount = 0,
    this.fullPointerCount = 0,
    this.packHash,
    this.fetchedAt,
  });

  final String programme;
  final String packVersion;
  final int pointerCount;
  final int fullPointerCount;
  final String? packHash;

  /// When this device downloaded the pack (offline plans only; never parsed
  /// from or sent over the wire).
  final DateTime? fetchedAt;

  /// Null when [raw] is not a map with a string programme and packVersion.
  static NabaGuidelinePackRef? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final programme = raw['programme'];
    final packVersion = raw['packVersion'];
    if (programme is! String || packVersion is! String) return null;
    final count = raw['pointerCount'];
    final full = raw['fullPointerCount'];
    final hash = raw['packHash'];
    return NabaGuidelinePackRef(
      programme: programme,
      packVersion: packVersion,
      pointerCount: count is int ? count : 0,
      fullPointerCount: full is int ? full : 0,
      packHash: hash is String ? hash : null,
    );
  }
}

/// The stage-specific counselling a visit was required to convey (server
/// `TrimesterChecklist`).
class NabaTrimesterChecklist {
  const NabaTrimesterChecklist({
    required this.gestationalWeeks,
    required this.trimester,
    this.pointerIds = const [],
    this.backfilledCounselling = const [],
    this.backfilledWhatsapp = const [],
  });

  final int gestationalWeeks;
  final int trimester;
  final List<String> pointerIds;
  final List<String> backfilledCounselling;
  final List<String> backfilledWhatsapp;

  /// Null when [raw] is not a map with integer weeks and trimester.
  static NabaTrimesterChecklist? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final weeks = raw['gestationalWeeks'];
    final trimester = raw['trimester'];
    if (weeks is! int || trimester is! int) return null;
    List<String> ids(Object? v) =>
        v is List ? List.unmodifiable(v.whereType<String>()) : const [];
    return NabaTrimesterChecklist(
      gestationalWeeks: weeks,
      trimester: trimester,
      pointerIds: ids(raw['pointerIds']),
      backfilledCounselling: ids(raw['backfilledCounselling']),
      backfilledWhatsapp: ids(raw['backfilledWhatsapp']),
    );
  }
}

List<NabaGuidelinePackRef> parseNabaGuidelinePacks(Object? raw) {
  if (raw is! List) return const [];
  return List.unmodifiable([
    for (final item in raw) ?NabaGuidelinePackRef.tryParse(item),
  ]);
}

class NabaResponse {
  const NabaResponse({
    required this.requestId,
    required this.modelVersion,
    required this.generatedAt,
    required this.rationale,
    required this.visitSummary,
    this.clinicalFindings = const [],
    this.nextActions = const [],
    this.dangerSigns = const [],
    this.followUp = const [],
    this.counselling = const [],
    this.familyCounselling = const [],
    this.medicationAdvice = const [],
    this.whatsappSummary,
    this.doctorHandover,
    this.referralRecommendation,
    this.contextTruncated = false,
    this.citations = const {},
    this.visuals = const {},
    this.guidelinePacks = const [],
    this.trimesterChecklist,
    this.provisional = false,
  });

  final String requestId;
  final String modelVersion;
  final String generatedAt;
  final NabaRationale rationale;
  final NabaVisitSummary visitSummary;
  final List<NabaClinicalFinding> clinicalFindings;
  final List<NabaNextAction> nextActions;
  final List<String> dangerSigns;
  final List<NabaFollowUpItem> followUp;
  final List<String> counselling;
  final List<String> familyCounselling;
  final List<String> medicationAdvice;
  final String? whatsappSummary;
  final String? doctorHandover;
  final NabaReferralRecommendation? referralRecommendation;
  final bool contextTruncated;

  /// Guideline pointer ids cited per response field, one list per item
  /// (e.g. `citations['counselling'][i]`). Empty for the rule-based fallback.
  final Map<String, List<List<String>>> citations;

  /// Guideline images keyed by pointer id — only cited pointers that have
  /// images. Empty when absent (rule-based fallback, older servers).
  final Map<String, NabaGuidelineVisual> visuals;

  /// The guideline pack versions the response was grounded in. Empty for the
  /// rule-based fallback and older servers.
  final List<NabaGuidelinePackRef> guidelinePacks;

  /// The stage-specific counselling the visit had to convey; null when the
  /// visit has none or its stage is unknown.
  final NabaTrimesterChecklist? trimesterChecklist;

  /// True for a response composed on the device that a server pass may later
  /// replace. Never sent by today's server.
  final bool provisional;

  /// True for any response produced on the device rather than by the server.
  bool get isOffline =>
      modelVersion == NabaModelVersion.ruleBasedFallback ||
      modelVersion == NabaModelVersion.offlineGuideline;

  factory NabaResponse.fromJson(Map<String, dynamic> j) => NabaResponse(
    requestId: j['requestId'] as String? ?? '',
    modelVersion: j['modelVersion'] as String? ?? '',
    generatedAt: j['generatedAt'] as String? ?? '',
    rationale: NabaRationale.fromJson(
      j['rationale'] as Map<String, dynamic>? ?? {},
    ),
    visitSummary: NabaVisitSummary.fromJson(
      j['visit_summary'] as Map<String, dynamic>? ?? {},
    ),
    clinicalFindings: (j['clinical_findings'] as List<dynamic>? ?? [])
        .map((e) => NabaClinicalFinding.fromJson(e as Map<String, dynamic>))
        .toList(),
    nextActions: (j['next_actions'] as List<dynamic>? ?? [])
        .map((e) => NabaNextAction.fromJson(e as Map<String, dynamic>))
        .toList(),
    dangerSigns: List<String>.from(j['danger_signs'] ?? []),
    followUp: (j['follow_up'] as List<dynamic>? ?? [])
        .map((e) => NabaFollowUpItem.fromJson(e as Map<String, dynamic>))
        .toList(),
    counselling: List<String>.from(j['counselling'] ?? []),
    familyCounselling: List<String>.from(j['family_counselling'] ?? []),
    medicationAdvice: List<String>.from(j['medication_advice'] ?? []),
    whatsappSummary: j['whatsapp_summary'] as String?,
    doctorHandover: j['doctor_handover'] as String?,
    referralRecommendation: j['referral_recommendation'] != null
        ? NabaReferralRecommendation.fromJson(
            j['referral_recommendation'] as Map<String, dynamic>,
          )
        : null,
    contextTruncated: j['contextTruncated'] as bool? ?? false,
    citations: parseNabaCitations(j['citations']),
    visuals: parseNabaVisuals(j['visuals']),
    guidelinePacks: parseNabaGuidelinePacks(j['guidelinePacks']),
    trimesterChecklist: NabaTrimesterChecklist.tryParse(
      j['trimesterChecklist'],
    ),
    provisional: j['provisional'] == true,
  );
}
