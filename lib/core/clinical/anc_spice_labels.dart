/// UHIS Spice's ANC risk rules that read form answers, and the labels Spice
/// sends in `anc.summary` (LEAP-287).
///
/// Sources: Spice ANCAssessmentEvaluator, ANCReferralEnum and
/// AssessmentRMNCHFragment.getDangerSignsValues. Labels are
/// `"English::Bengali"`, exactly as Spice writes them; the server and web
/// show them as sent.
library;

import 'dart:convert';

import '../i18n/app_locale.dart';
import '../risk/pw_risk_factors.dart';
import '../time/calendar_day.dart';
import 'anc_conditions.dart';
import 'assessment_thresholds.dart';

abstract final class AncSpiceRules {
  AncSpiceRules._();

  /// Spice VALUE_PRESENT: only `present` is abnormal — `absent` and `NA`
  /// (not tested) are not. Case-insensitive for rows saved as `Present`.
  static bool isPresent(Object? value) =>
      value?.toString().trim().toLowerCase() == 'present';

  /// Spice calculateGestationalAgeInWeeks: days since the LMP / 7, with
  /// the part week kept (36w3d is 36.43, past the 36-week fundal limit).
  /// Without an LMP, falls back to [wholeWeeks].
  static double? gestationalAgeWeeks({
    DateTime? lmp,
    int? wholeWeeks,
    DateTime? now,
  }) {
    if (lmp == null) return wholeWeeks?.toDouble();
    return CalendarDay.daysBetween(lmp, now ?? DateTime.now()) / 7;
  }

  /// Spice evaluateFundalHeightStatus: checked only at 24–36 weeks, a
  /// height of 0 is skipped, and more than 2 cm from GA is abnormal.
  static bool isFundalHeightAbnormal(num? fundalHeight, double? gaWeeks) =>
      fundalHeight != null &&
      fundalHeight != 0 &&
      gaWeeks != null &&
      gaWeeks >= ancGestationalAgeWeek24 &&
      gaWeeks <= ancGestationalAgeWeek36 &&
      (fundalHeight - gaWeeks).abs() > fundalHeightToleranceCm;

  /// Whether the fundal-height check applies at [gaWeeks] at all.
  static bool fundalHeightApplies(double? gaWeeks) =>
      gaWeeks != null &&
      gaWeeks >= ancGestationalAgeWeek24 &&
      gaWeeks <= ancGestationalAgeWeek36;

  /// Danger-sign answers as codes. Items may be plain codes or ids, or
  /// Spice-style `{id, name, value}` maps (read `value`, else `id`); a
  /// legacy `true` flag reads as one sign.
  static List<String> dangerSignTokens(Object? raw) => switch (raw) {
        final List<Object?> l => [
            for (final e in l)
              if ((e is Map ? (e['value'] ?? e['id']) : e)?.toString().trim()
                  case final t? when t.isNotEmpty)
                t,
          ],
        true || 'true' => const ['true'],
        _ => const [],
      };

  /// Spice ILLNESS_* — HTN is not a chronic illness for this rule.
  static const _chronicIllnesses = [
    'dm',
    'heartdisease',
    'tuberculosis',
    'asthma',
    'thyroiddisease',
    'kidneydisease',
  ];

  static List<String> _tokens(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if ((e is Map ? (e['value'] ?? e['id']) : e)?.toString().trim() ?? ''
            case final t when t.isNotEmpty && t.toLowerCase() != 'none')
          t.toLowerCase(),
    ];
  }

  /// Spice hasChronicIllnessNotOnTreatment / hasChronicIllnessWithTreatment,
  /// judged per illness, so both can hold (DM treated, thyroid not).
  static ({bool untreated, bool treated}) chronicIllness({
    required Object? existingIllness,
    required Object? onTreatment,
  }) {
    final existing = _tokens(existingIllness);
    final treatment = _tokens(onTreatment);
    var untreated = false;
    var treated = false;
    for (final illness in _chronicIllnesses) {
      if (!existing.any((e) => e.contains(illness))) continue;
      if (treatment.any((t) => t.contains(illness))) {
        treated = true;
      } else {
        untreated = true;
      }
    }
    return (untreated: untreated, treated: treated);
  }

  /// Inputs for Spice isHighRiskPregnancy (age <18 or >35, last child
  /// under 2, parity >3): the woman's age today, her parity and the last
  /// child's age in whole years. [ageOfLastChild] is the AgeOrDob value — a
  /// picked date or an age typed in years. The PW profile pre-fills both
  /// onto the ANC visit.
  static ({int? ageYears, int? parity, double? yearsFromLastBirth})
      highRiskPregnancyInputs({
    DateTime? dateOfBirth,
    Object? parity,
    Object? ageOfLastChild,
    DateTime? now,
  }) {
    final today = now ?? DateTime.now();
    int wholeYears(DateTime from) {
      var years = today.year - from.year;
      if (today.month < from.month ||
          (today.month == from.month && today.day < from.day)) {
        years -= 1;
      }
      return years;
    }

    // A small number is an age typed in years; anything else is a date
    // (ISO text or epoch milliseconds).
    final typed = num.tryParse(ageOfLastChild?.toString().trim() ?? '');
    final typedYears = typed != null && typed < _maxTypedYears ? typed : null;
    final lastChildDob =
        typedYears == null ? PwRiskFactors.asDate(ageOfLastChild) : null;
    return (
      ageYears: dateOfBirth == null ? null : wholeYears(dateOfBirth),
      parity: num.tryParse(parity?.toString().trim() ?? '')?.toInt(),
      yearsFromLastBirth: typedYears?.toDouble() ??
          (lastChildDob == null ? null : wholeYears(lastChildDob).toDouble()),
    );
  }

  static const _maxTypedYears = 150;

  /// Spice hasPregnancyRelatedMedicalComplications (COMPLICATION_* ids).
  static ({bool convulsions, bool pph, bool severeAnaemia, bool gdm})
      pregnancyHistory(Object? previousComplications) {
    final t = _tokens(previousComplications);
    return (
      convulsions: t.contains('convulsions'),
      pph: t.contains('postpartum_hemorrhage'),
      severeAnaemia: t.contains('severe_anemia'),
      gdm: t.contains('gestational_diabetes'),
    );
  }
}

abstract final class AncSpiceLabels {
  AncSpiceLabels._();

  static const dangerSignFieldIds = [
    'dangerSignsExperienced12',
    'dangerSignsExperienced13To27',
    'dangerSignsExperienced28To40',
  ];

  /// Spice ANCUrgentReferrals, in Spice's order; each with the Leapwell
  /// conditions it covers.
  static const _urgent = <(String, Set<String>)>[
    (
      'Suspected Pre-eclampsia::সম্ভাব্য প্রি-এক্লাম্পসিয়া',
      {AncConditions.suspectedPreEclampsia},
    ),
    ('High Fever::তীব্র জ্বর', {AncConditions.highFever}),
    (
      'Abnormal fundal height::অস্বাভাবিক জরায়ুর উচ্চতা',
      {AncConditions.abnormalFundalHeight},
    ),
    ('Abnormal Pulse::অস্বাভাবিক নাড়ির গতি', {AncConditions.abnormalPulse}),
    ('Severe Anemia::মারাত্মক রক্তশূন্যতা', {AncConditions.severeAnaemia}),
    (
      'Urinary Bilirubin present::প্রস্রাবে বিলিরুবিন পাওয়া গেছে',
      {AncConditions.urinaryBilirubin},
    ),
    (
      'PW not on treatment for existing chronic illnesses::'
          'দীর্ঘমেয়াদী রোগে চিকিৎসাবিহীন গর্ভবতী মা',
      {AncConditions.chronicIllnessUntreated},
    ),
  ];

  /// Spice ANCNonUrgentReferrals, in Spice's order.
  static const _nonUrgent = <(String, Set<String>)>[
    (
      'High risk PW due to age/birth spacing::'
          'বয়স/স্বল্প জন্মবিরতি কারণে উচ্চ ঝুঁকিপূর্ণ গর্ভবতী মা',
      {
        AncConditions.highRiskAge,
        AncConditions.highParity,
        AncConditions.shortBirthSpacing,
      },
    ),
    ('Moderate Anemia::মাঝারি রক্তসল্পতা', {AncConditions.moderateAnaemia}),
    ('Mild Anemia::মৃদু রক্তসল্পতা', {AncConditions.mildAnaemia}),
    (
      'Suspected/Existing Case of Diabetes::সম্ভাব্য/চিহ্নিত ডায়াবেটিস রোগী',
      {AncConditions.suspectedDiabetes},
    ),
    (
      'PW with existing chronic illnesses with treatment::'
          'দীর্ঘমেয়াদী রোগে চিকিৎসাধীন গর্ভবতী মা',
      {AncConditions.chronicIllnessTreated},
    ),
    ('Mild Fever::হালকা জ্বর', {AncConditions.mildFever}),
    (
      'H/O Preg related medical complications::গর্ভকালীন জটিলতার ইতিহাস',
      {
        AncConditions.historyConvulsions,
        AncConditions.historyPph,
        AncConditions.historySevereAnaemia,
        AncConditions.historyGdm,
      },
    ),
    ('Low Height::কম উচ্চতা', {AncConditions.lowHeight}),
    ('Low Weight::কম ওজন', {AncConditions.lowWeight}),
    (
      'Other Danger Signs::অন্যান্য বিপদ চিহ্ন',
      {AncConditions.otherDangerSign},
    ),
  ];

  /// Spice ANCGaps.
  static const _gaps = <String, String>{
    AncConditions.gapTtIncomplete:
        'TT vaccination incomplete::টিটি টিকার ডোজ সম্পন্ন হয়নি',
    AncConditions.gapUsgNotDone: 'USG not done >36 weeks::'
        'গর্ভাবস্থায় ৩৬ সপ্তাহের মধ্যেও আল্ট্রাসাউন্ড করা হয়নি',
    AncConditions.gapNoDoctorAnc: 'ANC with Doctor not done >36 weeks::'
        'গর্ভাবস্থায় ৩৬ সপ্তাহের মধ্যেও ডাক্তারের পরামর্শ নেওয়া হয়নি',
    AncConditions.gapFewAncVisits:
        'Less than 3 ANCs completed at end of 36 weeks::'
        'গর্ভাবস্থার ৩৬ সপ্তাহ শেষে ৩টি বা তার কম এএনসি সম্পন্ন হয়েছে',
    AncConditions.gapInadequateIfa: 'Inadequate /Non consumption IFA::'
        'আয়রনের বড়ি কম খাওয়া বা একদমই না খাওয়া',
    AncConditions.gapInadequateCalcium:
        'Inadequate /Non consumption Calcium::'
        'ক্যালসিয়ামের বড়ি কম খাওয়া বা একদমই না খাওয়া',
    AncConditions.gapDeliveryFacilityNotIdentified:
        'Facility not identified for institutional delivery::'
        'প্রাতিষ্ঠানিক প্রসবের জন্য স্বাস্থ্যকেন্দ্র চিহ্নিত করা হয়নি',
    AncConditions.gapPlannedHomeDelivery:
        'Planned for Home Delivery::ঘরে প্রসবের পরিকল্পনা করা হয়েছে',
  };

  /// Spice's danger-sign entries, by field and option code (`value`).
  static const _dangerSigns = <String, Map<String, String>>{
    'dangerSignsExperienced12': {
      'vaginalBleeding': 'Vaginal bleeding::মাসিকের রাস্তা দিয়ে রক্তপাত',
      'severeAbdominalPain': 'Severe abdominal pain::তীব্র পেট ব্যথা',
      'severeHeadaches':
          'Severe headaches/blurred vision/sudden swelling of face/ hands::'
          'তীব্র মাথাব্যথা / চোখে ঝাপসা দেখা / মুখ বা হাতে হঠাৎ ফুলে যাওয়া ( '
          'সম্ভাব্য প্রি-ইক্লাম্পসিয়া)',
      'severeVomiting': 'Severe vomiting::তীব্র বমি',
      'highFever':
          'High Fever/ Pain or burining while urinating::'
          'তীব্র জ্বর/ প্রস্রাবের সময় ব্যথা বা প্রস্রাবে জ্বালা-পোড়া অনুভূতি',
      'shortnessOfBreath': 'Shortness of breath/dizziness::শ্বাস নিতে কষ্ট',
    },
    'dangerSignsExperienced13To27': {
      'vaginalBleeding': 'Vaginal bleeding::মাসিকের রাস্তা দিয়ে রক্তপাত',
      'leakingFluid':
          'Leaking of fluid from vagina::'
          'মাসিকের রাস্তা দিয়ে পানি বা তরল কিছু বের হওয়া',
      'regularContractions':
          'Regular/painful contractions::'
          'তলপেটে অতিরিক্ত ব্যাথা/ পেট শক্ত হওয়া',
      'persistentHeadache':
          'Persistent headache or visual disturbances/  swelling of face/ '
          'hands::'
          'দীর্ঘসময় মাথাব্যথা, চোখে ঝাপসা দেখা, বা মুখ/হাত ফুলে যাওয়া',
      'epigastricPain':
          'Epigastric pain (severe pain below ribs)::'
          'বুকের পাঁজরের নিচে তীব্র ব্যথা',
      'highFever':
          'High fever/ Pain or burining while urinating::'
          'তীব্র জ্বর/ প্রস্রাবের সময় ব্যথা বা প্রস্রাবে জ্বালা-পোড়া অনুভূতি',
      'reducedFetalMovements':
          'Reduced fetal movements::'
          'বাচ্চার নড়াচড়া কমে যাওয়া',
    },
    'dangerSignsExperienced28To40': {
      'decreasedFetalMovements':
          'Decreased or absent fetal movements::'
          'বাচ্চার নড়াচড়া কমে যাওয়া বা বন্ধ হয়ে যাওয়া',
      'severeAbdominalPain':
          'Severe abdominal pain or regular, painful contractions::'
          'তলপেটে অতিরিক্ত ব্যাথা/ পেট শক্ত হওয়া',
      'vaginalBleeding': 'Vaginal bleeding::মাসিকের রাস্তা দিয়ে রক্তপাত',
      'leakingFluid':
          'Leaking of fluid from vagina::'
          'মাসিকের রাস্তা দিয়ে পানি বা তরল কিছু বের হওয়া',
      'severeHeadaches':
          'Severe headaches/ visual disturbances/ epigastric pain/ sudden '
          'swelling of face or hands::'
          ' তীব্র মাথাব্যথা/চোখে ঝাপসা/পাঁজরের নিচে ব্যথা/হঠাৎ মুখ বা হাত ফুলে '
          'যাওয়া',
      'fever':
          'Fever/ Foul semlling vaginal discharge::'
          'জ্বর/দুর্গন্ধযুক্ত মাসিকের রাস্তা দিয়ে স্রাব বের হওয়া',
      'fits': 'Fits/Convulsions:: খিঁচুনি',
    },
  };

  /// Leapwell rules Spice doesn't have (R1/R2 BP referrals, kept by
  /// decision), plus the generic danger-sign fallback — same
  /// `English::Bengali` form so the server and web can split them.
  static const _leapwellOnly = <String, String>{
    AncConditions.highBloodPressure: 'High blood pressure::উচ্চ রক্তচাপ',
    AncConditions.risingBpTrend: 'Rising blood pressure trend across visits::'
        'একাধিক ভিজিটে রক্তচাপ ক্রমশ বাড়ছে',
    AncConditions.dangerSigns: 'Danger signs present::বিপদ চিহ্ন রয়েছে',
  };

  /// Spice labels for [conditions], in Spice's order; conditions Spice has
  /// no rule for (Leapwell's BP / BP-trend referrals) follow, also as
  /// `English::Bengali`.
  static List<String> _ordered(
    List<String> conditions,
    List<(String, Set<String>)> table,
  ) {
    final out = <String>[];
    final mapped = <String>{};
    for (final (label, covers) in table) {
      if (conditions.any(covers.contains)) out.add(label);
      mapped.addAll(covers);
    }
    for (final c in conditions) {
      if (mapped.contains(c) || c == AncConditions.dangerSigns) continue;
      out.add(_leapwellOnly[c] ?? c);
    }
    return out;
  }

  /// One entry per danger sign selected, skipping "none" and "other"
  /// (getDangerSignsValues). [dangerSigns] holds the stored option codes.
  static List<String> dangerSignEntries(Map<String, Object?> dangerSigns) =>
      _dangerSignLabels(dangerSigns).labels;

  /// [dangerSignEntries], plus whether any real sign (not none / other) had
  /// no Spice label — e.g. an id or code from an older draft.
  static ({List<String> labels, bool anyUnmapped}) _dangerSignLabels(
    Map<String, Object?> dangerSigns,
  ) {
    final labels = <String>[];
    var anyUnmapped = false;
    for (final fieldId in dangerSignFieldIds) {
      for (final code in AncSpiceRules.dangerSignTokens(
        dangerSigns[fieldId],
      )) {
        final label = _dangerSigns[fieldId]?[code];
        if (label != null) {
          labels.add(label);
        } else if (!_isNoneOrOther(fieldId, code)) {
          anyUnmapped = true;
        }
      }
    }
    return (labels: labels, anyUnmapped: anyUnmapped);
  }

  /// "None" / "Other" as a code or as the field's option id.
  static bool _isNoneOrOther(String fieldId, String code) {
    final t = code.trim().toLowerCase();
    final early = fieldId == 'dangerSignsExperienced12';
    return t == 'none' ||
        t == 'other' ||
        t == 'true' ||
        t == (early ? '6' : '7') ||
        t == (early ? '7' : '8');
  }

  /// `summary.highRiskPregnantWoman` as Spice sends it — URGENT conditions
  /// then one entry per danger sign; NON_URGENT; each only when non-empty.
  static Map<String, List<String>> highRisk({
    required List<String> emergency,
    required List<String> nonEmergency,
    required Map<String, Object?> dangerSigns,
  }) {
    final signs = _dangerSignLabels(dangerSigns);
    final urgent = [
      ..._ordered(emergency, _urgent),
      ...signs.labels,
      // A sign with no Spice label (not a Spice code) must still show, even
      // next to mapped ones: the generic label keeps it in the reasons.
      if (emergency.contains(AncConditions.dangerSigns) &&
          (signs.labels.isEmpty || signs.anyUnmapped))
        _leapwellOnly[AncConditions.dangerSigns]!,
    ];
    final nonUrgent = _ordered(nonEmergency, _nonUrgent);
    return {
      if (urgent.isNotEmpty) 'URGENT': urgent,
      if (nonUrgent.isNotEmpty) 'NON_URGENT': nonUrgent,
    };
  }

  /// The half of an `English::Bengali` label for the app's language; a
  /// label without `::` (older rows) is shown as is.
  static String localized(String label) {
    final i = label.indexOf('::');
    if (i < 0) return label.trim();
    final en = label.substring(0, i).trim();
    final bn = label.substring(i + 2).trim();
    return AppLocale.isBangla && bn.isNotEmpty ? bn : en;
  }

  /// `gapsInAnc` (or any label list) as display text, each label in the
  /// app's language. Accepts the server's JSON text, a list, a map or a
  /// single label; null when there is nothing to show.
  static String? displayText(Object? raw) {
    final value = _decoded(raw);
    final items = value is Map
        ? [for (final v in value.values) ..._asList(v)]
        : _asList(value);
    return _joined(items);
  }

  /// `highRiskPregnantWoman` split as Spice shows it: the URGENT labels
  /// (emergency referral) and the NON_URGENT ones, each as display text.
  /// Older rows saved as a plain list count as urgent.
  static ({String? urgent, String? nonUrgent}) highRiskText(Object? raw) {
    final value = _decoded(raw);
    if (value is! Map) return (urgent: displayText(value), nonUrgent: null);
    return (
      urgent: _joined([
        for (final e in value.entries)
          if (e.key != 'NON_URGENT') ..._asList(e.value),
      ]),
      nonUrgent: _joined(_asList(value['NON_URGENT'])),
    );
  }

  /// Synced rows carry these fields as JSON text (`'{"URGENT":[...]}'`).
  static Object? _decoded(Object? raw) {
    if (raw is! String) return raw;
    final t = raw.trim();
    if (!t.startsWith('{') && !t.startsWith('[')) return raw;
    try {
      return jsonDecode(t);
    } on FormatException {
      return raw;
    }
  }

  static List<Object?> _asList(Object? v) => switch (v) {
        null => const [],
        final List<Object?> l => l,
        _ => [v],
      };

  static String? _joined(List<Object?> items) {
    final out = [
      for (final e in items)
        if (e != null && '$e'.trim().isNotEmpty) localized('$e'),
    ];
    return out.isEmpty ? null : out.join(', ');
  }

  /// `summary.gapsInAnc` with Spice's labels.
  static List<String> gaps(List<String> gaps) =>
      [for (final g in gaps) _gaps[g] ?? g];
}
