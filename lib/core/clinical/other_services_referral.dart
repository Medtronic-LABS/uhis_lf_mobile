/// Communicable Diseases referral (Spice `OtherServicesReferralEvaluator`).
///
/// Eight rules over the 14 Yes/No screening answers (`osQ1Fever` …
/// `osQ14Others`). Any matched rule refers the member; each rule brings the
/// facilities the SK may refer to. Conditions are Spice's, simplified (e.g.
/// `q10 || (q10 && q11)` is `q10`).
abstract final class OtherServicesReferral {
  OtherServicesReferral._();

  // Facility keys, as Spice `OtherServices` (sent as referralFacilityType).
  static const tbDiagnosticCenter = 'TB Diagnostic Center';
  static const upazilaHealthComplex = 'Upazila Health Complex';
  static const districtHospital = 'District Hospital';
  static const physician = 'Physician';
  static const communityClinic = 'Community Clinic';
  static const uhfwc = 'UHFWC';
  static const pspCamp = 'PSP Camp';

  /// The 14 Yes/No question ids, Q1 first (form order).
  static const questionIds = [
    'osQ1Fever',
    'osQ2Diarrhea',
    'osQ3HeadacheFever',
    'osQ4BlistersRashes',
    'osQ5Cough',
    'osQ6ChestWall',
    'osQ7RapidBreathing',
    'osQ8Convulsions',
    'osQ9Itching',
    'osQ10CoughTwoWeeks',
    'osQ11WeightLoss',
    'osQ12AfternoonFever',
    'osQ13EyeProblem',
    'osQ14Others',
  ];

  /// Reason per question answered Yes, always in English (Spice resolves
  /// `os_history_reason_*` with Locale.ENGLISH). Q14 uses its description.
  static const reasonByQuestion = {
    'osQ1Fever': 'Fever or body temperature above 100°F',
    'osQ2Diarrhea': 'Diarrhea or vomiting',
    'osQ3HeadacheFever': 'Headache and fever',
    'osQ4BlistersRashes': 'Fluid-filled blisters or red rashes',
    'osQ5Cough': 'Excessive cough or sputum',
    'osQ6ChestWall': 'Chest wall caving in during breathing',
    'osQ7RapidBreathing': 'Rapid breathing',
    'osQ8Convulsions': 'Convulsions/seizures with fever',
    'osQ9Itching':
        'Itching, worse at night or affecting other family members',
    'osQ10CoughTwoWeeks': 'Cough lasting more than 2 weeks',
    'osQ11WeightLoss': 'Rapid weight loss',
    'osQ12AfternoonFever':
        'Fever in the afternoon/evening that subsides after sweating',
    'osQ13EyeProblem': 'Eye problem',
  };

  /// The symptoms answered Yes, in form order, with the same English text
  /// as the referral reasons; Q14 gives its description, else [othersLabel].
  /// Empty when every answer is No. Null when [answers] has none of the
  /// questions: a synced visit's history carries only the Q14 text.
  static List<String>? reportedSymptoms(
    Map<String, dynamic> answers, {
    required String othersLabel,
  }) {
    if (!questionIds.any(answers.containsKey)) return null;
    bool yes(String id) =>
        answers[id]?.toString().trim().toLowerCase() == 'yes';
    final out = [
      for (final e in reasonByQuestion.entries)
        if (yes(e.key)) e.value,
    ];
    if (yes('osQ14Others')) {
      final text = answers['osQ14OthersDescription']?.toString().trim();
      out.add(text == null || text.isEmpty ? othersLabel : text);
    }
    return out;
  }

  /// [answers] keyed by question id ("yes" / "no", any case).
  /// [notReferredLabel] is Spice's `not_referred` in the app's language,
  /// the one reason stored when nothing matched.
  static OtherServicesReferralResult evaluate(
    Map<String, dynamic> answers, {
    required String notReferredLabel,
  }) {
    bool yes(String id) =>
        answers[id]?.toString().trim().toLowerCase() == 'yes';
    bool q(int n) => yes(questionIds[n - 1]);

    final rules = <(String, bool, List<String>)>[
      ('L1', q(10) || (q(11) && q(12)),
          [tbDiagnosticCenter, upazilaHealthComplex]),
      ('L2', q(6) || (q(7) && q(1)),
          [upazilaHealthComplex, districtHospital]),
      ('L3', (q(5) && q(1)) || q(7),
          [physician, upazilaHealthComplex, districtHospital]),
      ('L4', q(3), [upazilaHealthComplex, districtHospital]),
      ('L5', q(2), [
        communityClinic,
        uhfwc,
        physician,
        upazilaHealthComplex,
        districtHospital,
      ]),
      ('L6', q(4), [physician, upazilaHealthComplex, districtHospital]),
      ('L7', q(9), [physician, upazilaHealthComplex, districtHospital]),
      ('L8', q(13), [pspCamp, upazilaHealthComplex, districtHospital]),
    ];
    final matched = [for (final r in rules) if (r.$2) r];
    final facilities = <String>{for (final r in matched) ...r.$3}.toList();
    final referred = matched.isNotEmpty;

    final reasons = <String>[];
    if (referred) {
      reasonByQuestion.forEach((id, reason) {
        if (yes(id)) reasons.add(reason);
      });
      if (q(14)) {
        final text = answers['osQ14OthersDescription']?.toString().trim();
        if (text != null && text.isNotEmpty) reasons.add(text);
      }
    } else {
      reasons.add(notReferredLabel);
    }

    return OtherServicesReferralResult(
      matchedLogicIds: [for (final r in matched) r.$1],
      facilityOptions: facilities,
      referred: referred,
      reasons: reasons,
      message: !referred
          ? OtherServicesMessage.notReferred
          : matched.first.$1 == 'L1'
              ? OtherServicesMessage.referTb
              : OtherServicesMessage.referredFurther,
    );
  }
}

/// Which SK-facing message the summary shows (Spice `skFacingMessage`).
enum OtherServicesMessage { referTb, referredFurther, notReferred }

class OtherServicesReferralResult {
  const OtherServicesReferralResult({
    required this.matchedLogicIds,
    required this.facilityOptions,
    required this.referred,
    required this.reasons,
    required this.message,
  });

  /// Rules that matched, in order (e.g. `['L1', 'L5']`).
  final List<String> matchedLogicIds;

  /// Facility keys from every matched rule, first-seen order, no repeats.
  final List<String> facilityOptions;

  /// True when any rule matched (Spice referralStatus "Referred").
  final bool referred;

  /// One per question answered Yes (plus the Others text) when referred;
  /// otherwise just the "Not Referred" label.
  final List<String> reasons;

  final OtherServicesMessage message;
}
