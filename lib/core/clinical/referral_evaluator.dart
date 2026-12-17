/// Clinical referral evaluators — ANC, PNC, and NCD pathways.
///
/// All thresholds sourced from assessment_thresholds.dart (single source of
/// truth). These are pure functions — no Flutter dependencies.
library;

import 'anc_conditions.dart';
import 'anc_spice_labels.dart';
import 'assessment_thresholds.dart';
import '../../features/visit/models/anc_assessment.dart';
import '../risk/ncd_status.dart';

/// Wire / summary condition for ANC AI BP-trend auto-referral.
/// English on the wire; UI localizes via [ReferralStrings] / timeline narrative.
const String kAncRisingBpTrendCondition = AncConditions.risingBpTrend;

// ─── Result types ─────────────────────────────────────────────────────────────

/// NCD 4-band risk classification (matches Android NCDReferralColorEvaluator).
enum NcdRiskBand { green, yellowLow, yellowHigh, orange, red }

class NcdReferralResult {
  const NcdReferralResult({
    required this.band,
    this.referralReasons = const [],
  });

  final NcdRiskBand band;

  /// Spice wire values: [NcdStatus.reasonHighBp], [NcdStatus.reasonHighBg],
  /// [NcdStatus.reasonSymptoms] (`High BP` / `High BG` / `Symptoms`).
  final List<String> referralReasons;

  bool get isReferralRequired => band != NcdRiskBand.green;

  /// Hex color for UI risk banner — matches Android color assignments.
  String get hexColor => switch (band) {
        NcdRiskBand.red => '#FF0000',
        NcdRiskBand.orange => '#FF8C00',
        NcdRiskBand.yellowHigh => '#FFC000',
        NcdRiskBand.yellowLow => '#FFE066',
        NcdRiskBand.green => '#00B050',
      };
}

class AncReferralResult {
  const AncReferralResult({
    this.emergencyConditions = const [],
    this.nonEmergencyConditions = const [],
  });

  final List<String> emergencyConditions;
  final List<String> nonEmergencyConditions;

  bool get isEmergencyReferral => emergencyConditions.isNotEmpty;
  bool get isNonEmergencyReferral => nonEmergencyConditions.isNotEmpty;
  bool get isReferralRequired => isEmergencyReferral || isNonEmergencyReferral;
}

/// ANC care-gap summary (mirrors Android ANCAssessmentEvaluator.evaluateGapsInANC).
///
/// Carried in [AncSummary.gapsInAnc] and sent in the offline-sync payload
/// so the server can display gap flags without re-evaluating client logic.
class AncGapsResult {
  const AncGapsResult({this.gaps = const []});

  final List<String> gaps;
  bool get hasGaps => gaps.isNotEmpty;
}

/// PNC care-gap summary (mirrors Android PNCAssessmentEvaluator.evaluateGapsInPNC).
class PncGapsResult {
  const PncGapsResult({this.gaps = const []});
  final List<String> gaps;
  bool get hasGaps => gaps.isNotEmpty;
}

class PncReferralResult {
  const PncReferralResult({
    this.urgentConditions = const [],
    this.nonUrgentConditions = const [],
  });

  final List<String> urgentConditions;
  final List<String> nonUrgentConditions;

  bool get isUrgentReferral => urgentConditions.isNotEmpty;
  bool get isNonUrgentReferral => nonUrgentConditions.isNotEmpty;
  bool get isReferralRequired => isUrgentReferral || isNonUrgentReferral;
}

// ─── NCD Referral Evaluator ───────────────────────────────────────────────────

/// Produces a 4-band risk result from a single NCD visit's BP and glucose.
///
/// Evaluates hypertension and diabetes independently; the worse band wins.
/// Equivalent to Android's NCDReferralColorEvaluator.
class NcdReferralEvaluator {
  NcdReferralEvaluator._();

  /// BD community NCD referral — mirrors
  /// `ReferralResultGenerator.computeReferralResultForBDNCD`.
  ///
  /// First visit (or follow-up without risk algorithm): fixed thresholds
  /// (symptoms always refer; BP ≥ 140/90; FBS ≥ 7.0 / RBS ≥ 11.1).
  /// Follow-up with [useNcdRiskAlgorithm]: color-band evaluator; facility
  /// always Upazila when referred.
  static NcdReferralResult evaluateBdNcd({
    required bool isFollowUpVisit,
    bool useNcdRiskAlgorithm = false,
    double? systolic,
    double? diastolic,
    double? glucoseMmol,
    String? glucoseType,
    double? fastingGlucoseMmol,
    double? randomGlucoseMmol,
    double? hba1cPercent,
    List<String> symptoms = const [],
  }) {
    final fbs = fastingGlucoseMmol ??
        ((glucoseType?.toLowerCase() == 'fbs' ||
                glucoseType?.toLowerCase() == 'fasting')
            ? glucoseMmol
            : null);
    final rbs = randomGlucoseMmol ??
        ((glucoseType?.toLowerCase() == 'rbs' ||
                glucoseType?.toLowerCase() == 'random')
            ? glucoseMmol
            : null);
    final unresolvedGlucose = (fbs == null && rbs == null) ? glucoseMmol : null;

    if (isFollowUpVisit && useNcdRiskAlgorithm) {
      return evaluate(
        systolic: systolic,
        diastolic: diastolic,
        fastingGlucoseMmol: fbs ?? unresolvedGlucose,
        randomGlucoseMmol: rbs,
        hba1cPercent: hba1cPercent,
        symptoms: symptoms,
      );
    }

    final reasons = <String>[];
    if (symptoms.isNotEmpty) {
      reasons.add(NcdStatus.reasonSymptoms);
    }
    if (systolic != null &&
        diastolic != null &&
        (systolic >= bpHighSystolic || diastolic >= bpHighDiastolic)) {
      reasons.add(NcdStatus.reasonHighBp);
    }
    if (_thresholdGlucoseReferral(
      fastingGlucoseMmol: fbs,
      randomGlucoseMmol: rbs,
      unresolvedGlucoseMmol: unresolvedGlucose,
      isFollowUpVisit: isFollowUpVisit,
    )) {
      reasons.add(NcdStatus.reasonHighBg);
    }

    if (reasons.isEmpty) {
      return const NcdReferralResult(band: NcdRiskBand.green);
    }
    // Threshold path has no color band — yellowHigh is a neutral "referred".
    return NcdReferralResult(
      band: NcdRiskBand.yellowHigh,
      referralReasons: reasons,
    );
  }

  static bool _thresholdGlucoseReferral({
    double? fastingGlucoseMmol,
    double? randomGlucoseMmol,
    double? unresolvedGlucoseMmol,
    required bool isFollowUpVisit,
  }) {
    final fbsMax = isFollowUpVisit
        ? ncdFollowUpFbsReferralMmol
        : ncdFirstVisitFbsReferralMmol;
    final rbsMax = isFollowUpVisit
        ? ncdFollowUpRbsReferralMmol
        : ncdFirstVisitRbsReferralMmol;
    if (fastingGlucoseMmol != null && fastingGlucoseMmol >= fbsMax) {
      return true;
    }
    if (randomGlucoseMmol != null && randomGlucoseMmol >= rbsMax) {
      return true;
    }
    // Spice else-branch when type is neither fbs nor rbs.
    if (unresolvedGlucoseMmol != null) {
      return unresolvedGlucoseMmol >= fbsMax ||
          unresolvedGlucoseMmol >= rbsMax;
    }
    return false;
  }

  /// Follow-up / color-band path — Android `NCDReferralColorEvaluator`.
  ///
  /// Reason order matches Spice: Symptoms → High BP → High BG.
  static NcdReferralResult evaluate({
    double? systolic,
    double? diastolic,
    double? fastingGlucoseMmol,
    double? randomGlucoseMmol,
    double? hba1cPercent,
    List<String> symptoms = const [],
  }) {
    final bpBand = _bpBand(systolic, diastolic, symptoms);
    final bgBand = _bgBand(fastingGlucoseMmol, randomGlucoseMmol);
    final hba1cBand = _hba1cBand(hba1cPercent);
    final band = _worse(_worse(bpBand, bgBand), hba1cBand);

    // Spice ReferredReason wire strings — order: Symptoms, High BP, High BG.
    final reasons = <String>[];
    if (symptoms.isNotEmpty && band != NcdRiskBand.green) {
      reasons.add(NcdStatus.reasonSymptoms);
    }
    if (bpBand != NcdRiskBand.green) reasons.add(NcdStatus.reasonHighBp);
    if (bgBand != NcdRiskBand.green || hba1cBand != NcdRiskBand.green) {
      reasons.add(NcdStatus.reasonHighBg);
    }

    return NcdReferralResult(band: band, referralReasons: reasons);
  }

  static NcdRiskBand _bpBand(
      double? sys, double? dia, List<String> symptoms) {
    if (sys == null || dia == null) return NcdRiskBand.green;
    final crisis = sys >= bpCrisisSystolic ||
        dia >= bpCrisisDiastolic ||
        sys < bpHypotensionSystolic ||
        dia < bpHypotensionDiastolic;
    if (crisis) {
      return symptoms.isNotEmpty ? NcdRiskBand.red : NcdRiskBand.orange;
    }
    if (sys >= 160 || dia >= 100) return NcdRiskBand.yellowHigh;
    if (sys >= bpHighSystolic || dia >= bpHighDiastolic) return NcdRiskBand.yellowLow;
    return NcdRiskBand.green;
  }

  static NcdRiskBand _bgBand(double? fbs, double? rbs) {
    final bg = rbs ?? fbs;
    if (bg == null) return NcdRiskBand.green;
    if (bg > bgRedMmol) return NcdRiskBand.red;
    if (bg < bgHypoglycaemiaMmol) return NcdRiskBand.orange;
    if (bg >= bgOrangeLowMmol) return NcdRiskBand.orange;
    if (bg >= bgYellowHighMmol) return NcdRiskBand.yellowHigh;
    if (fbs != null && fbs >= fbsYellowLowMmol) return NcdRiskBand.yellowLow;
    // Bangladesh spec: RBS ≥ 11.1 mmol/L → CC referral (yellowHigh), not just monitor.
    if (rbs != null && rbs >= ncdUncontrolledRbs) return NcdRiskBand.yellowHigh;
    if (rbs != null && rbs > rbsGreenHighMmol) return NcdRiskBand.yellowLow;
    return NcdRiskBand.green;
  }

  static NcdRiskBand _hba1cBand(double? pct) {
    if (pct == null) return NcdRiskBand.green;
    if (pct >= hba1cCrisis) return NcdRiskBand.orange;
    if (pct >= hba1cUncontrolled) return NcdRiskBand.yellowHigh;
    if (pct >= hba1cDiabetesThreshold) return NcdRiskBand.yellowLow;
    return NcdRiskBand.green;
  }

  static NcdRiskBand _worse(NcdRiskBand a, NcdRiskBand b) {
    const order = [
      NcdRiskBand.green,
      NcdRiskBand.yellowLow,
      NcdRiskBand.yellowHigh,
      NcdRiskBand.orange,
      NcdRiskBand.red,
    ];
    return order.indexOf(a) >= order.indexOf(b) ? a : b;
  }
}

// ─── ANC Referral Evaluator ───────────────────────────────────────────────────

/// Full 14-condition ANC referral evaluation.
///
/// Takes an [AncAssessment] plus optional contextual parameters not stored in
/// the assessment model (age, parity, birth spacing, temperature, pulse).
/// Equivalent to Android's ANCAssessmentEvaluator.
class AncReferralEvaluator {
  AncReferralEvaluator._();

  static AncReferralResult evaluate(
    AncAssessment assessment, {
    int? patientAgeYears,
    int? parityCount,
    double? yearsFromLastBirth,
    double? temperatureCelsius,
    int? pulseBpm,
    /// Gestational age in weeks with the part week kept
    /// ([AncSpiceRules.gestationalAgeWeeks]); overrides the whole weeks on
    /// [assessment].
    double? gestationalAgeWeeks,
    /// Spice hasChronicIllnessNotOnTreatment / WithTreatment — see
    /// [AncSpiceRules.chronicIllness]; both can hold on one visit.
    bool chronicIllnessUntreated = false,
    bool chronicIllnessTreated = false,
    double? previousWeightKg,
    int? daysSinceLastVisit,
    bool? historyOfConvulsions,
    bool? historyOfPph,
    bool? historyOfSevereAnaemia,
    bool? historyOfGdm,
    /// Rising systolic/diastolic AI-trend (last 2 priors + today, ≥5/step).
    /// Set by the visit form from [VitalsTrendAnalyzer.hasRisingBpTrend].
    bool risingBpTrend = false,
  }) {
    final exam = assessment.medicalHistoryPhysicalExamination;
    final poci = assessment.pointOfCareInvestigations;

    final sys = exam?.bloodPressureSystolic?.toDouble();
    final dia = exam?.bloodPressureDiastolic?.toDouble();
    // Spice ignores 0 (not measured) for pulse, Hb, height and weight.
    double? measured(num? v) => v == null || v <= 0 ? null : v.toDouble();
    final hb = measured(poci?.hemoglobin);
    final fbs = poci?.bloodSugarFasting;
    final rbs = poci?.bloodSugarRandom;
    final urineAlbumin = poci?.urinaryAlbumin;
    final urineBilirubin = poci?.urinaryBilirubin;
    final urineSugar = poci?.urinarySugar;
    final edema = exam?.oedema;
    final fh = exam?.fundalHeight;
    final ga =
        gestationalAgeWeeks ?? assessment.gestationalWeeks?.toDouble();
    final pulse = measured(pulseBpm);
    final hasDangerSigns =
        assessment.dangerSignsRiskIdentification?.hasDangerSigns ?? false;
    final weight = measured(exam?.weight);
    final height = measured(exam?.height);

    final emergency = <String>[];
    final nonEmergency = <String>[];

    // ── Emergency conditions ──────────────────────────────────────────────────

    if (hasDangerSigns) emergency.add(AncConditions.dangerSigns);

    // Pre-eclampsia: BP ≥ 140/90 AND (albumin present OR edema present)
    final highBp = (sys != null && sys >= bpHighSystolic) ||
        (dia != null && dia >= bpHighDiastolic);
    final albuminPresent = _isPresent(urineAlbumin);
    final edemaPresent = _isPresent(edema);
    if (highBp && (albuminPresent || edemaPresent)) {
      emergency.add(AncConditions.suspectedPreEclampsia);
    }

    final tempF = temperatureCelsius == null
        ? null
        : fahrenheitFromCelsius(temperatureCelsius);

    // High fever ≥ 102°F (Spice compares in °F)
    if (tempF != null && tempF >= tempHighFeverF) {
      emergency.add(AncConditions.highFever);
    }

    // Fundal height more than 2 cm from GA — only at 24–36 weeks.
    if (AncSpiceRules.isFundalHeightAbnormal(fh, ga)) {
      emergency.add(AncConditions.abnormalFundalHeight);
    }

    // Abnormal pulse: outside 60–90 bpm
    if (pulse != null &&
        (pulse > pulseHigh.toInt() || pulse < pulseLow.toInt())) {
      emergency.add(AncConditions.abnormalPulse);
    }

    // Severe anaemia: Hb < 8 g/dL
    if (hb != null && hb < hbSevereAnaemia) {
      emergency.add(AncConditions.severeAnaemia);
    }

    // Urinary bilirubin present
    if (_isPresent(urineBilirubin)) {
      emergency.add(AncConditions.urinaryBilirubin);
    }

    // Chronic illness NOT on treatment
    if (chronicIllnessUntreated) {
      emergency.add(AncConditions.chronicIllnessUntreated);
    }

    // Abnormal weight gain: negative or > 2× expected (0.5 kg/week)
    if (weight != null && previousWeightKg != null &&
        daysSinceLastVisit != null && daysSinceLastVisit > 0) {
      final delta = weight - previousWeightKg;
      final expectedGain = (daysSinceLastVisit / 7.0) * 0.5;
      if (delta < 0 || delta > expectedGain * 2) {
        emergency.add(AncConditions.abnormalWeightGain);
      }
    }

    // ── Non-emergency conditions ──────────────────────────────────────────────

    // High-risk age: < 18 or > 35
    if (patientAgeYears != null &&
        (patientAgeYears < pregnancyAgeMin ||
            patientAgeYears > pregnancyAgeMax)) {
      nonEmergency.add(AncConditions.highRiskAge);
    }

    // High parity: > 3 births
    if (parityCount != null && parityCount > parityHighRisk) {
      nonEmergency.add(AncConditions.highParity);
    }

    // Short birth spacing: < 2 years
    if (yearsFromLastBirth != null &&
        yearsFromLastBirth < birthSpacingThresholdYears) {
      nonEmergency.add(AncConditions.shortBirthSpacing);
    }

    // Moderate anaemia: 8–10 g/dL
    if (hb != null && hb >= hbSevereAnaemia && hb < hbModerateAnaemia) {
      nonEmergency.add(AncConditions.moderateAnaemia);
    }

    // Mild anaemia: 10–11 g/dL
    if (hb != null && hb >= hbModerateAnaemia && hb < hbMildAnaemia) {
      nonEmergency.add(AncConditions.mildAnaemia);
    }

    // Suspected diabetes: urine sugar OR FBS ≥ 5.1 OR RBS ≥ 8.5 mmol/L
    final urineSugarPresent = _isPresent(urineSugar);
    final fbsDiabetes = fbs != null && fbs >= ancFbsDiabetesMmol;
    final rbsDiabetes = rbs != null && rbs >= ancRbsDiabetesMmol;
    if (urineSugarPresent || fbsDiabetes || rbsDiabetes) {
      nonEmergency.add(AncConditions.suspectedDiabetes);
    }

    // Mild fever: 100–101.9°F
    if (tempF != null && tempF >= tempMildFeverMinF && tempF < tempHighFeverF) {
      nonEmergency.add(AncConditions.mildFever);
    }

    // Spice: chronic illness on treatment is non-urgent.
    if (chronicIllnessTreated) {
      nonEmergency.add(AncConditions.chronicIllnessTreated);
    }

    // Spice: the danger sign "Other" is non-urgent (hasOtherSelected).
    if (assessment.dangerSignsRiskIdentification?.hasOtherDangerSign ??
        false) {
      nonEmergency.add(AncConditions.otherDangerSign);
    }

    // Low height or weight
    if (height != null && height < heightLowCm) {
      nonEmergency.add(AncConditions.lowHeight);
    }
    if (weight != null && weight < weightLowKg) {
      nonEmergency.add(AncConditions.lowWeight);
    }

    // High BP without pre-eclampsia criteria (non-emergency)
    if (highBp && !emergency.contains(AncConditions.suspectedPreEclampsia)) {
      nonEmergency.add(AncConditions.highBloodPressure);
    }

    // AI vitals trend: systolic/diastolic climbing ≥5 across last 2 priors +
    // today — refer even when today's reading is still below 140/90.
    if (risingBpTrend) {
      nonEmergency.add(AncConditions.risingBpTrend);
    }

    // H/O obstetric complications
    if (historyOfConvulsions == true) {
      nonEmergency.add(AncConditions.historyConvulsions);
    }
    if (historyOfPph == true) nonEmergency.add(AncConditions.historyPph);
    if (historyOfSevereAnaemia == true) {
      nonEmergency.add(AncConditions.historySevereAnaemia);
    }
    if (historyOfGdm == true) nonEmergency.add(AncConditions.historyGdm);

    return AncReferralResult(
      emergencyConditions: emergency,
      nonEmergencyConditions: nonEmergency,
    );
  }

  /// Evaluates 8 ANC care-gap conditions from the form data.
  ///
  /// Mirrors Android `ANCAssessmentEvaluator.evaluateGapsInANC()`.
  /// Returns [AncGapsResult] whose [AncGapsResult.gaps] list is written into
  /// `summary.gapsInAnc` in the offline-sync payload.
  ///
  /// IFA and calcium are judged only when the form shows their fields
  /// (Spice `isViewVisible`); a shown field left empty is a gap. Callers
  /// pass the form's own decision in [ifaShown] / [calciumShown]
  /// (FieldVisibilityRules.isAncFieldShown), so the two cannot disagree.
  /// [previousAncVisits] is the number of ANC visits saved before this one
  /// (Spice `pregnancyDetail.ancVisitNo`).
  static AncGapsResult evaluateGaps({
    double? gestationalAgeWeeks,
    String? ttTdCompleted,
    String? ultrasound,
    String? ancFromMedicalDoctor,
    int? ifaTotalConsumed,
    int? calciumTotalConsumed,
    String? facilityIdentifiedForDelivery,
    int? previousAncVisits,
    bool ifaShown = true,
    bool calciumShown = true,
  }) {
    final gaps = <String>[];
    final ga = gestationalAgeWeeks ?? 0.0;
    final gaKnown = gestationalAgeWeeks != null;

    // 1. TT/TD incomplete > 20 gestational weeks.
    if (ga > ancGestationalAgeWeek20) {
      final completed = ttTdCompleted?.toLowerCase();
      if (completed == null || completed.isEmpty || completed == 'no') {
        gaps.add(AncConditions.gapTtIncomplete);
      }
    }

    // 2. Ultrasound not done > 36 weeks.
    if (ultrasound != null &&
        ultrasound.toLowerCase() == 'notdone' &&
        gaKnown &&
        ga > ancGestationalAgeWeek36) {
      gaps.add(AncConditions.gapUsgNotDone);
    }

    // 3. No ANC from medical doctor > 36 weeks.
    if (ancFromMedicalDoctor != null &&
        ancFromMedicalDoctor.toLowerCase() == 'no' &&
        gaKnown &&
        ga > ancGestationalAgeWeek36) {
      gaps.add(AncConditions.gapNoDoctorAnc);
    }

    // 4. Fewer than 3 ANC visits completed by 36 weeks.
    if ((previousAncVisits ?? 0) < ancMinVisitsRequired &&
        gaKnown &&
        ga >= ancGestationalAgeWeek36) {
      gaps.add(AncConditions.gapFewAncVisits);
    }

    // 5. Inadequate IFA tablet consumption (< 30).
    if (ifaShown &&
        (ifaTotalConsumed == null ||
            ifaTotalConsumed < ancTabletConsumptionMin)) {
      gaps.add(AncConditions.gapInadequateIfa);
    }

    // 6. Inadequate Calcium tablet consumption (< 30).
    if (calciumShown &&
        (calciumTotalConsumed == null ||
            calciumTotalConsumed < ancTabletConsumptionMin)) {
      gaps.add(AncConditions.gapInadequateCalcium);
    }

    // 7. Delivery facility not yet identified, from 13 weeks.
    if (facilityIdentifiedForDelivery?.toLowerCase() == 'notidentified' &&
        gaKnown &&
        ga >= ancGestationalAgeWeek13) {
      gaps.add(AncConditions.gapDeliveryFacilityNotIdentified);
    }

    // 8. Planned home delivery.
    if (facilityIdentifiedForDelivery?.toLowerCase() == 'homedelivery') {
      gaps.add(AncConditions.gapPlannedHomeDelivery);
    }

    return AncGapsResult(gaps: gaps);
  }

  /// Spice VALUE_PRESENT: only `present` counts (`absent` / `NA` don't).
  static bool _isPresent(String? value) => AncSpiceRules.isPresent(value);
}

// ─── PNC Referral Evaluator ───────────────────────────────────────────────────

/// Full 9-condition urgent PNC referral evaluation.
///
/// Equivalent to Android's PNCAssessmentEvaluator.
class PncReferralEvaluator {
  PncReferralEvaluator._();

  static PncReferralResult evaluate({
    bool hasDangerSigns = false,
    List<String> dangerSignsList = const [],
    double? systolic,
    double? diastolic,
    double? temperatureCelsius,
    int? pulseBpm,
    double? hemoglobinGdL,
    double? fastingGlucoseMmol,
    double? randomGlucoseMmol,
    String? urinaryBilirubin,
    String? urinaryAlbumin,
    String? edema,
    bool? hasKnownHtnEclampsia,
    bool? onHtnTreatment,
    bool? hasKnownDmGdm,
    bool? onDmTreatment,
  }) {
    final urgent = <String>[];
    final nonUrgent = <String>[];
    // 0 = not tested (Spice PNCAssessmentEvaluator: `takeIf { it > 0 }`).
    final hb = measuredHemoglobin(hemoglobinGdL);

    // ── Urgent conditions ─────────────────────────────────────────────────────

    if (hasDangerSigns) urgent.add('Danger signs present');

    // High BP ≥ 140/90
    final highBp = (systolic != null && systolic >= bpHighSystolic) ||
        (diastolic != null && diastolic >= bpHighDiastolic);
    if (highBp) urgent.add('High blood pressure (≥140/90)');

    // Pre-eclampsia: edema + (BP ≥ 140/90 OR albumin present)
    final albuminPresent = _isPresent(urinaryAlbumin);
    final edemaPresent = _isPresent(edema);
    if (edemaPresent && (highBp || albuminPresent)) {
      urgent.add('Suspected pre-eclampsia');
    }

    final tempF = temperatureCelsius == null
        ? null
        : fahrenheitFromCelsius(temperatureCelsius);

    // High fever ≥ 102°F (Spice compares in °F)
    if (tempF != null && tempF >= tempHighFeverF) {
      urgent.add('High fever (≥102°F)');
    }

    // Abnormal pulse: outside 60–90 bpm
    if (pulseBpm != null &&
        (pulseBpm > pulseHigh.toInt() || pulseBpm < pulseLow.toInt())) {
      urgent.add('Abnormal pulse');
    }

    // Severe anaemia: Hb < 8 g/dL
    if (hb != null && hb < hbSevereAnaemia) {
      urgent.add('Severe anaemia (Hb <8 g/dL)');
    }

    // High blood sugar: FBS ≥ 7.0 or RBS ≥ 11.1 mmol/L (known DM/GDM thresholds)
    final highFbs =
        fastingGlucoseMmol != null && fastingGlucoseMmol >= pncFbsHighMmol;
    final highRbs =
        randomGlucoseMmol != null && randomGlucoseMmol >= pncRbsHighMmol;
    if (highFbs || highRbs) urgent.add('High blood sugar');

    // Urinary bilirubin present
    if (_isPresent(urinaryBilirubin)) urgent.add('Urinary bilirubin present');

    // Known HTN/eclampsia NOT on treatment
    if (hasKnownHtnEclampsia == true && onHtnTreatment == false) {
      urgent.add('Untreated hypertension/eclampsia');
    }

    // Known DM/GDM NOT on treatment
    if (hasKnownDmGdm == true && onDmTreatment == false) {
      urgent.add('Untreated diabetes/GDM');
    }

    // ── Non-urgent conditions ─────────────────────────────────────────────────

    // Moderate anaemia: 8–10 g/dL
    if (hb != null &&
        hb >= hbSevereAnaemia &&
        hb < hbModerateAnaemia) {
      nonUrgent.add('Moderate anaemia (Hb 8–10 g/dL)');
    }

    // Mild anaemia: 10–11 g/dL
    if (hb != null &&
        hb >= hbModerateAnaemia &&
        hb < hbMildAnaemia) {
      nonUrgent.add('Mild anaemia (Hb 10–11 g/dL)');
    }

    // Mild fever: 100–101.9°F
    if (tempF != null && tempF >= tempMildFeverMinF && tempF < tempHighFeverF) {
      nonUrgent.add('Mild fever (100–101.9°F)');
    }

    // Known HTN/eclampsia ON treatment
    if (hasKnownHtnEclampsia == true && onHtnTreatment == true) {
      nonUrgent.add('Hypertension on treatment');
    }

    // Known DM/GDM ON treatment
    if (hasKnownDmGdm == true && onDmTreatment == true) {
      nonUrgent.add('Diabetes on treatment');
    }

    // Suspected diabetes in women without known DM/GDM:
    // FBS ≥ 5.1 or RBS ≥ 8.5 mmol/L — Bangladesh UHIS Phase 1 spec, #3.
    if (hasKnownDmGdm != true) {
      final suspectedFbs = fastingGlucoseMmol != null &&
          fastingGlucoseMmol >= ancFbsDiabetesMmol;
      final suspectedRbs =
          randomGlucoseMmol != null && randomGlucoseMmol >= ancRbsDiabetesMmol;
      if (suspectedFbs || suspectedRbs) nonUrgent.add('Suspected diabetes (FBS≥5.1 or RBS≥8.5)');
    }

    return PncReferralResult(
      urgentConditions: urgent,
      nonUrgentConditions: nonUrgent,
    );
  }

  /// Evaluates PNC care-gap conditions from the form data.
  ///
  /// Mirrors Android `PNCAssessmentEvaluator.getPncGaps()`:
  /// - Vitamin A not `yes`
  /// - IFA / Calcium consumed &lt; [daysSinceDelivery] (skipped when days unknown)
  /// - Family planning method = `none`
  ///
  /// Wire strings use Android's `English::বাংলা` shape so offline-sync matches
  /// Spice; briefing rules match on English substrings.
  static PncGapsResult evaluateGaps({
    bool? vitaminAConsumed,
    int? daysSinceDelivery,
    int? ifaTabletsConsumed,
    int? calciumTabletsConsumed,
    String? familyPlanningMethod,
  }) {
    final gaps = <String>[];
    final supplementationEn = <String>[];
    final supplementationBn = <String>[];

    // 1. Vitamin A — Android: !equals(yes). Treat explicit false/no as gap;
    // null (unknown / briefing with no maternal block) must not invent a gap.
    if (vitaminAConsumed == false) {
      supplementationEn.add('Vitamin A');
      supplementationBn.add('ভিটামিন এ');
    }

    // 2–3. IFA / Calcium vs days since delivery (Android getInteger; null → 0
    // so a missing day count never opens an IFA/Ca gap by itself).
    if (daysSinceDelivery != null && daysSinceDelivery > 0) {
      if (ifaTabletsConsumed != null &&
          ifaTabletsConsumed < daysSinceDelivery) {
        supplementationEn.add('IFA');
        supplementationBn.add('আয়রন');
      }
      if (calciumTabletsConsumed != null &&
          calciumTabletsConsumed < daysSinceDelivery) {
        supplementationEn.add('Calcium');
        supplementationBn.add('ক্যালসিয়াম');
      }
    }

    if (supplementationEn.isNotEmpty) {
      gaps.add(
        'Supplementation (${supplementationEn.join(', ')})'
        '::পরিপূরক (${supplementationBn.join(', ')})',
      );
    }

    // 4. Not using postpartum contraception (any day when method is none).
    final method = familyPlanningMethod?.toLowerCase().trim() ?? '';
    if (method == 'none' || method == 'notused') {
      gaps.add(
        'Not using postpartum contraception'
        '::প্রসব-পরবর্তী পরিবার পরিকল্পনা নিচ্ছেন না',
      );
    }

    return PncGapsResult(gaps: gaps);
  }

  static bool _isPresent(String? value) {
    if (value == null) return false;
    final v = value.trim().toLowerCase();
    // Spice's "N/A" (`NA` / `na`) means not tested.
    return v.isNotEmpty &&
        v != 'absent' &&
        v != 'negative' &&
        v != 'none' &&
        v != 'no' &&
        v != 'na' &&
        v != 'n/a';
  }
}
