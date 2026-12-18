/// UHIS Spice's PNC mother risk and gap rules, and the labels Spice sends
/// in `pncMother.motherRisks` and `pncMother.pncGaps`.
///
/// Sources: Spice PNCAssessmentEvaluator, PNCReferralEnum and
/// AssessmentRMNCHFragment.evaluateAndAddPncSummaryData. The rules read
/// the `maternalHealthAssessment` map as it goes on the wire (Spice option
/// codes such as `heavyBleeding`, `present`, `yes`), so the risks always
/// agree with the answers sent beside them. Labels are `"English::Bengali"`
/// exactly as Spice writes them.
library;

import 'assessment_thresholds.dart';

/// Spice TEMP_FEVER_MAX_THRESHOLD: fever is 100 ≤ t < 101.9 °F
/// (PNCAssessmentEvaluator, `in TEMP_FEVER_MIN..<TEMP_FEVER_MAX`), and high
/// fever is t ≥ 102 (TEMP_HIGH_FEVER_THRESHOLD). So 101.9 ≤ t < 102 gets
/// neither, in Spice too: 101.9 °F, a value the form accepts, raises no
/// fever risk. Kept for parity; flagged to the clinical leads (PR #814).
const double _tempFeverMaxF = 101.9;

/// Outcome of [PncSpiceRules.evaluate].
class PncSpiceResult {
  const PncSpiceResult({
    required this.urgent,
    required this.nonUrgent,
    required this.gaps,
    required this.anemiaLevel,
    required this.highBloodSugar,
  });

  final List<String> urgent;
  final List<String> nonUrgent;
  final List<String> gaps;

  /// Spice AnemiaLevel name: `Severe`, `Moderate`, `Mild` or `None`.
  final String anemiaLevel;
  final bool highBloodSugar;

  /// Spice `motherRisks`: `URGENT` / `NON_URGENT` lists, each only when
  /// non-empty. Empty when neither has a label.
  Map<String, List<String>> get motherRisks => {
        if (urgent.isNotEmpty) 'URGENT': urgent,
        if (nonUrgent.isNotEmpty) 'NON_URGENT': nonUrgent,
      };

  bool get hasHighRisk => urgent.isNotEmpty || nonUrgent.isNotEmpty;
  bool get hasGaps => gaps.isNotEmpty;
}

abstract final class PncSpiceRules {
  PncSpiceRules._();

  // Danger-sign codes (Spice PostpartumDangerSigns).
  static const String heavyBleeding = 'heavyBleeding';
  static const String foulSmellingDischarge = 'foulSmellingDischarge';
  static const String severeAbdominalPain = 'severeAbdominalPain';
  static const String severeHeadache = 'severeHeadacheVisionConvulsions';
  static const String perinealWoundDischarge = 'perinealWoundDischarge';
  static const String breastPainSwellingFever = 'breastPainSwellingFever';
  static const String other = 'other';

  // Urgent labels (Spice PNCUrgentReferrals).
  static const String urgentHeavyBleeding =
      'Heavy bleeding::অতিরিক্ত রক্তপাত';
  static const String urgentAbdominalPain =
      'Severe abdominal pain::তীব্র পেটে ব্যথা';
  static const String urgentHeadache =
      'Severe headache/visual issues/convulsions'
      '::তীব্র মাথাব্যথা/দৃষ্টি সমস্যা/খিঁচুনি';
  static const String urgentFoulDischarge =
      'Foul-smelling discharge::দুর্গন্ধযুক্ত স্রাব';
  // Spice has two spaces before পুঁজ; kept so the label matches.
  static const String urgentPerineum =
      'Perineum tear / Discharge from wound area'
      '::পেরিনিয়াম ছিঁড়ে যাওয়া / ক্ষতস্থান থেকে  পুঁজ বা পানি পড়া';
  static const String urgentHighBp = 'High BP::উচ্চ রক্তচাপ';
  static const String urgentHtnNotOnTreatment =
      'Not on treatment for HTN or Pre-eclampsia /Eclampsia'
      '::উচ্চ রক্তচাপ বা প্রি-এক্লাম্পসিয়া/এক্লাম্পসিয়ার চিকিৎসা নিচ্ছেন না';
  static const String urgentEdema = 'Edema::ইডিমা';
  static const String urgentUrineAlbumin =
      'Urine Albumin::প্রস্রাবে অ্যালবুমিন';
  static const String urgentHighFever = 'High Fever::তীব্র জ্বর';
  static const String urgentAbnormalPulse =
      'Abnormal Pulse::অস্বাভাবিক নাড়ির গতি';
  static const String urgentSevereAnemia =
      'Severe Anemia::মারাত্মক রক্তসল্পতা';
  static const String urgentHighBloodSugar =
      'High Blood sugar::রক্তে চিনির মাত্রা বেশি';
  static const String urgentDmNotOnTreatment =
      'Known DM/GDM patient not on treatment'
      '::ডায়াবেটিস / গর্ভকালীন ডায়াবেটিস আছে কিন্তু চিকিৎসাধীন নন';
  static const String urgentJaundice = 'Suspected Jaundice::সম্ভাব্য জন্ডিস';

  // Non-urgent labels (Spice PNCNonUrgentReferrals).
  static const String moderateAnemia = 'Moderate Anemia::মাঝারি রক্তসল্পতা';
  static const String mildAnemia = 'Mild Anemia::মৃদু রক্তসল্পতা';
  static const String breastIssues =
      'Cracked nipples / painful / swollen breasts with or without fever'
      '::নিপল ফেটে যাওয়া / স্তনে ব্যথা বা ফোলা এবং সাথে জ্বর থাকা বা না থাকা';
  static const String fever = 'Fever::জ্বর';
  static const String htnOnTreatment =
      'On treatment for HTN or Pre-eclampsia / Eclampsia'
      '::উচ্চ রক্তচাপ বা প্রি-এক্লাম্পসিয়া/এক্লাম্পসিয়ার চিকিৎসা নিচ্ছেন';
  static const String dmOnTreatment =
      'On treatment for DM/GDM'
      '::ডায়াবেটিস বা গর্ভকালীন ডায়াবেটিসের চিকিৎসাধীন আছেন';
  static const String otherDangerSigns =
      'Other Danger Signs::অন্যান্য বিপদ চিহ্ন';

  // Gap labels (Spice PNCGaps / PNCSupplementation).
  static const String contraceptionGap =
      'Not using postpartum contraception'
      '::প্রসব-পরবর্তী পরিবার পরিকল্পনা নিচ্ছেন না';

  /// Runs every Spice PNC rule on the wire-shaped [maternal] map.
  /// [daysSinceDelivery] and [familyPlanningMethod] come from outside the
  /// map, as in Spice (`pncMap.daysSinceDelivery` and
  /// `postpartumContraception.familyPlanningMethods`).
  static PncSpiceResult evaluate(
    Map<String, dynamic> maternal, {
    int? daysSinceDelivery,
    Object? familyPlanningMethod,
  }) =>
      PncSpiceResult(
        urgent: urgent(maternal),
        nonUrgent: nonUrgent(maternal),
        gaps: gaps(
          maternal,
          daysSinceDelivery: daysSinceDelivery,
          familyPlanningMethod: familyPlanningMethod,
        ),
        anemiaLevel: anemiaLevel(maternal),
        highBloodSugar: isHighBloodSugar(maternal),
      );

  /// Spice getUrgentReferral, in Spice's order.
  static List<String> urgent(Map<String, dynamic> m) {
    final out = <String>[];
    final signs = dangerSigns(m['postpartumDangerSigns']);
    if (signs.contains(heavyBleeding)) out.add(urgentHeavyBleeding);
    if (signs.contains(severeAbdominalPain)) out.add(urgentAbdominalPain);
    if (signs.contains(severeHeadache)) out.add(urgentHeadache);
    if (signs.contains(foulSmellingDischarge)) out.add(urgentFoulDischarge);
    if (signs.contains(perinealWoundDischarge)) out.add(urgentPerineum);

    final bpHigh = isHighBp(m);
    final htnOrEclampsia = _is(m['htnPatient'], 'yes') ||
        _is(m['eclampsia'], 'yes');
    final edema = _is(m['edema'], 'present');
    final albumin = _is(m['urinaryAlbumin'], 'present');

    if (bpHigh) out.add(urgentHighBp);
    if (htnOrEclampsia && !_is(m['onTreatmentHtnEclampsia'], 'yes')) {
      out.add(urgentHtnNotOnTreatment);
    }
    if (edema && (bpHigh || albumin)) out.add(urgentEdema);
    if (albumin && (bpHigh || edema)) out.add(urgentUrineAlbumin);

    final temp = _positive(m['temperature']);
    if (temp != null && temp >= tempHighFeverF) out.add(urgentHighFever);

    final pulse = _int(m['pulse']);
    if (pulse > 0 && (pulse < pulseLow || pulse > pulseHigh)) {
      out.add(urgentAbnormalPulse);
    }

    final hb = measuredHemoglobin(m['hemoglobin']);
    if (hb != null && hb < hbSevereAnaemia) out.add(urgentSevereAnemia);

    if (isHighBloodSugar(m)) out.add(urgentHighBloodSugar);

    final dmOrGdm = _is(m['dmPatient'], 'yes') || _is(m['gdmPatient'], 'yes');
    if (dmOrGdm && !_is(m['onTreatmentDmGdm'], 'yes')) {
      out.add(urgentDmNotOnTreatment);
    }

    if (_is(m['urinaryBilirubin'], 'present')) out.add(urgentJaundice);
    return out;
  }

  /// Spice getNonUrgentReferral, in Spice's order.
  static List<String> nonUrgent(Map<String, dynamic> m) {
    final out = <String>[];
    final hb = measuredHemoglobin(m['hemoglobin']);
    // Spice: 8..10 inclusive is moderate, then 10 < hb < 11 is mild.
    // anemiaLevel below is strict (< 10 → Moderate), so at exactly 10.0
    // Spice sends Moderate Anemia here and pncIllness.anemia "Mild".
    // Both copy Spice (getNonUrgentReferral vs getAnemiaLevel).
    if (hb != null && hb >= hbSevereAnaemia && hb <= hbModerateAnaemia) {
      out.add(moderateAnemia);
    }
    if (hb != null && hb > hbModerateAnaemia && hb < hbMildAnaemia) {
      out.add(mildAnemia);
    }

    final signs = dangerSigns(m['postpartumDangerSigns']);
    if (signs.contains(breastPainSwellingFever)) out.add(breastIssues);

    final temp = _positive(m['temperature']);
    if (temp != null && temp >= tempMildFeverMinF && temp < _tempFeverMaxF) {
      out.add(fever);
    }

    final htnOrEclampsia = _is(m['htnPatient'], 'yes') ||
        _is(m['eclampsia'], 'yes');
    if (htnOrEclampsia && _is(m['onTreatmentHtnEclampsia'], 'yes')) {
      out.add(htnOnTreatment);
    }
    final dmOrGdm = _is(m['dmPatient'], 'yes') || _is(m['gdmPatient'], 'yes');
    if (dmOrGdm && _is(m['onTreatmentDmGdm'], 'yes')) out.add(dmOnTreatment);

    if (signs.contains(other)) out.add(otherDangerSigns);
    return out;
  }

  /// Spice getPncGaps. As in Spice, a missing Vitamin A answer counts as
  /// "not consumed", and a missing tablet count or day count reads as 0.
  static List<String> gaps(
    Map<String, dynamic> m, {
    int? daysSinceDelivery,
    Object? familyPlanningMethod,
  }) {
    final out = <String>[];
    final en = <String>[];
    final bn = <String>[];
    if (!_is(m['vitaminAConsumed'], 'yes')) {
      en.add('Vitamin A');
      bn.add('ভিটামিন এ');
    }
    final days = daysSinceDelivery ?? 0;
    if (_int(m['ifaTabletsConsumed']) < days) {
      en.add('IFA');
      bn.add('আয়রন');
    }
    if (_int(m['calciumTabletsConsumed']) < days) {
      en.add('Calcium');
      bn.add('ক্যালসিয়াম');
    }
    if (en.isNotEmpty) {
      out.add('Supplementation (${en.join(', ')})'
          '::পরিপূরক (${bn.join(', ')})');
    }
    if (_is(familyPlanningMethod, 'none')) out.add(contraceptionGap);
    return out;
  }

  /// Spice getAnemiaLevel (0 = not tested). Strict bounds, unlike
  /// [nonUrgent]'s inclusive 8..10: Hb 10.0 is Mild here (as in Spice).
  static String anemiaLevel(Map<String, dynamic> m) {
    final hb = measuredHemoglobin(m['hemoglobin']);
    if (hb == null) return 'None';
    if (hb < hbSevereAnaemia) return 'Severe';
    if (hb < hbModerateAnaemia) return 'Moderate';
    if (hb < hbMildAnaemia) return 'Mild';
    return 'None';
  }

  /// Spice isHighBloodSugar: fasting ≥ 7.0 or random ≥ 11.1 mmol/L.
  static bool isHighBloodSugar(Map<String, dynamic> m) {
    final fasting = _positive(m['fastingBloodSugar']);
    final random = _positive(m['randomBloodSugar']);
    return (fasting != null && fasting >= pncFbsHighMmol) ||
        (random != null && random >= pncRbsHighMmol);
  }

  /// Spice isHighBp: ≥ 140 systolic or ≥ 90 diastolic; never when both
  /// are missing or 0.
  static bool isHighBp(Map<String, dynamic> m) {
    final sys = _int(m['systolic']);
    final dia = _int(m['diastolic']);
    if (sys <= 0 && dia <= 0) return false;
    return sys >= bpHighSystolic || dia >= bpHighDiastolic;
  }

  /// Danger-sign codes from a list of codes or `{value}` / `{id}` maps.
  static Set<String> dangerSigns(Object? raw) {
    if (raw is! List) return const {};
    return {
      for (final e in raw)
        if ((e is Map ? (e['value'] ?? e['id']) : e)?.toString().trim()
            case final String s
            when s.isNotEmpty)
          s,
    };
  }

  /// Spice isValueEquals: a case-insensitive string match.
  static bool _is(Object? value, String target) =>
      value is String && value.trim().toLowerCase() == target;

  /// A number above 0, else null (Spice `takeIf { it > 0 }`).
  static double? _positive(Object? raw) {
    final v = raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
    return v != null && v > 0 ? v : null;
  }

  /// Whole number, or 0 when missing (Spice getInteger).
  static int _int(Object? raw) {
    if (raw is num) return raw.toInt();
    return num.tryParse(raw?.toString().trim() ?? '')?.toInt() ?? 0;
  }
}
