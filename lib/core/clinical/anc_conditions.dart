/// ANC referral and care-gap condition labels.
///
/// English on the wire: these are sent to the backend as `referredReasons` /
/// `gapsInAnc`, so the strings must not change without a backend change.
/// UI localisation happens elsewhere (see `ReferralStrings`).
library;

import 'assessment_thresholds.dart';

abstract final class AncConditions {
  // ── Emergency ──────────────────────────────────────────────────────────────
  static const dangerSigns = 'Danger signs present';
  static const suspectedPreEclampsia = 'Suspected pre-eclampsia';
  static const highFever = 'High fever (≥102°F)';
  static const abnormalFundalHeight = 'Abnormal fundal height';
  static const abnormalPulse = 'Abnormal pulse';
  static const severeAnaemia = 'Severe anaemia (Hb <8 g/dL)';
  static const urinaryBilirubin = 'Urinary bilirubin present';
  static const chronicIllnessUntreated = 'Chronic illness untreated';
  static const abnormalWeightGain = 'Abnormal weight gain';

  // ── Non-emergency ──────────────────────────────────────────────────────────
  static const highRiskAge = 'High-risk age (<18 or >35 years)';
  static const highParity = 'High parity (>3 births)';
  static const shortBirthSpacing = 'Birth spacing <2 years';
  static const moderateAnaemia = 'Moderate anaemia (Hb 8–10 g/dL)';
  static const mildAnaemia = 'Mild anaemia (Hb 10–11 g/dL)';
  static const suspectedDiabetes = 'Suspected diabetes';
  static const mildFever = 'Mild fever (100–101.9°F)';
  static const lowHeight = 'Low height (<145 cm)';
  static const lowWeight = 'Low weight (<45 kg)';
  static const chronicIllnessTreated = 'Chronic illness on treatment';
  /// The danger sign "Other" — non-urgent on Android, unlike the others.
  static const otherDangerSign = 'Other danger signs';
  static const highBloodPressure = 'High blood pressure';

  /// AI vitals trend auto-referral reason.
  static const risingBpTrend = 'Rising blood pressure trend across visits';
  static const historyConvulsions = 'H/O Convulsions';
  static const historyPph = 'H/O Postpartum haemorrhage';
  static const historySevereAnaemia = 'H/O Severe anaemia';
  static const historyGdm = 'H/O Gestational diabetes';

  // ── Gaps in ANC ────────────────────────────────────────────────────────────
  static const gapTtIncomplete = 'TT vaccination incomplete (>20 weeks)';
  static const gapUsgNotDone = 'USG not done (>36 weeks)';
  static const gapNoDoctorAnc = 'ANC with doctor not done (>36 weeks)';
  static const gapFewAncVisits = 'Less than 3 ANCs completed by 36 weeks';
  static const gapInadequateIfa =
      'Inadequate IFA consumption (<$ancTabletConsumptionMin tablets)';
  static const gapInadequateCalcium =
      'Inadequate Calcium consumption (<$ancTabletConsumptionMin tablets)';
  static const gapDeliveryFacilityNotIdentified =
      'Delivery facility not identified';
  static const gapPlannedHomeDelivery = 'Planned home delivery';
}
