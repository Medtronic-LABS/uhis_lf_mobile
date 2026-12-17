import '../../../../core/clinical/anc_conditions.dart';
import '../../../../core/clinical/assessment_thresholds.dart';
import '../../../../core/clinical/guidelines/guideline_engine.dart';
import '../../../../core/clinical/guidelines/guideline_models.dart';
import '../../../../core/clinical/referral_evaluator.dart';
import '../../models/anc_assessment.dart';
import '../naba_models.dart';
import 'anc_offline_contract.dart';
import 'programme_pointer_selector.dart';

/// Stable keys for [SelectedAction.trigger].
abstract final class AncActionTriggers {
  static const dangerSigns = 'dangerSigns';
  static const highBloodPressure = 'highBloodPressure';
  static const anaemia = 'anaemia';
  static const highRisk = 'highRisk';
  static const ttVaccination = 'ttVaccination';
  static const ultrasound = 'ultrasound';
  static const doctorAnc = 'doctorAnc';
  static const fewAncVisits = 'fewAncVisits';
  static const facilityNotIdentified = 'facilityNotIdentified';
  static const homeDelivery = 'homeDelivery';
}

/// Spec §8 rules A-K: which `anc.md` pointers an ANC visit cites, decided from
/// the request only. Reasons are matched with [AncConditions], never prose.
class AncPointerSelector implements ProgrammePointerSelector {
  const AncPointerSelector();

  @override
  String get programme => 'ANC';

  // Pointer ids by rule (document `anc.md`).
  static const _bleeding = AncOfflineContract.bleeding;
  static const _preEclampsiaSigns = AncOfflineContract.preEclampsiaSigns;
  static const _convulsions = AncOfflineContract.convulsions;
  static const _goToHospital = AncOfflineContract.goToHospital;
  static const _highBp = AncOfflineContract.highBloodPressure;
  static const _fetalMovement = AncOfflineContract.fetalMovement;
  static const _highRisk = [
    AncOfflineContract.highRiskCharacteristics,
    AncOfflineContract.highRiskIdentification,
  ];
  static const _ironCalcium = [
    AncOfflineContract.ironCalcium,
    AncOfflineContract.ironCalciumTiming,
  ];
  static const _anaemiaCounselling = [
    AncOfflineContract.ironCalcium,
    AncOfflineContract.ironCalciumTiming,
    AncOfflineContract.anaemiaDiet,
  ];
  static const _unknownStageDanger = [
    AncOfflineContract.bleeding,
    AncOfflineContract.preEclampsiaSigns,
    AncOfflineContract.convulsions,
    AncOfflineContract.feverDischarge,
    AncOfflineContract.goToHospital, //
  ];
  static const _unknownStageBirthPrep = [
    AncOfflineContract.homeDelivery,
    AncOfflineContract.deliveryFacility,
    AncOfflineContract.savings,
    AncOfflineContract.bloodGroup,
    AncOfflineContract.transport, //
  ];

  /// Danger-sign option names exactly as in `assets/forms/field_library.json`
  /// (typos included; a test keeps this in step with that file) -> pointers.
  /// Fever maps to nothing: it cites only the always-present ANC-7.9
  /// (assumed decision 2). Signs with no pointer are left uncited.
  static const Map<String, List<String>> _dangerOptionIds = {
    'Vaginal bleeding': [_bleeding],
    'Severe abdominal pain': [],
    'Severe headaches/blurred vision/sudden swelling of face/ hands': [
      _preEclampsiaSigns,
    ],
    'Severe vomiting': [],
    'High Fever/ Pain or burining while urinating': [],
    'Shortness of breath/dizziness': [],
    'Leaking of fluid from vagina': [],
    'Regular/painful contractions': [],
    'Persistent headache or visual disturbances/  swelling of face/ hands': [
      _preEclampsiaSigns,
    ],
    'Epigastric pain (severe pain below ribs)': [],
    'High fever/ Pain or burining while urinating': [],
    'Reduced fetal movements': [_fetalMovement],
    'Decreased or absent fetal movements': [_fetalMovement],
    'Severe abdominal pain or regular, painful contractions': [],
    'Severe headaches/ visual disturbances/ epigastric pain/ sudden swelling of face or hands':
        [_preEclampsiaSigns],
    'Fever/ Foul semlling vaginal discharge': [],
    'Fits/Convulsions': [_convulsions],
    'Other': [],
  };

  /// Option names this selector knows, for the field-library sync test.
  static Iterable<String> get mappedDangerSignOptions => _dangerOptionIds.keys;

  /// Options for signs the pack has no pointer for (the "Other" free-text
  /// option is left out: it names nothing to show). A ticked one is reported
  /// as [PointerSelection.unmatchedDangerSigns].
  static Iterable<String> get noPointerDangerSignOptions => [
    for (final e in _dangerByName.entries)
      if (e.value.isEmpty && e.key != _otherOption) e.key,
  ];

  static const _otherOption = 'other';

  static String normaliseOption(String name) =>
      name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static final Map<String, List<String>> _dangerByName = {
    for (final e in _dangerOptionIds.entries) normaliseOption(e.key): e.value,
  };

  @override
  PointerSelection select(NabaRequest req, GuidelinePack pack) {
    final weeks = req.gestationalWeeks;
    final tags = [
      ...req.activeProgrammes,
      for (final a in req.assessments) a.assessmentType,
    ];
    final resolved = GuidelineEngine.resolve(tags, {pack.programme: pack});
    if (!resolved.containsKey(programme)) {
      return PointerSelection(gestationalWeeks: weeks);
    }
    final scope = resolved[programme];
    // The pack this visit is grounded in (server parity): narrowed by the
    // tag's scope, then by stage.
    final visitPack = GuidelineEngine.forVisit(pack, scope, weeks);

    final inputs = _ancInputs(req);
    final reasons = req.referredReasons.toSet();
    final out = _Picks();

    // A / B / C: checklist, unknown-stage defaults, registration-only.
    final checklist = [
      for (final p in GuidelineEngine.trimesterChecklist([visitPack], weeks))
        p.id,
    ];
    out.counselling.addAll(checklist);
    if (scope != null) {
      out.counselling.addAll(visitPack.pointers.map((p) => p.id));
    } else if (trimesterOf(weeks) == null) {
      out.danger.addAll(_unknownStageDanger);
      out.counselling.addAll(_unknownStageBirthPrep);
    }

    _dangerSigns(inputs, reasons, out);
    _bloodPressure(req, inputs, reasons, out);
    _anaemia(reasons, out);
    _highRiskRule(req, inputs, reasons, out);
    _fetalGrowth(reasons, out);
    _careGaps(req, inputs, out);

    return out.build(
      fullPack: pack,
      visitPack: visitPack,
      checklist: checklist,
      weeks: weeks,
    );
  }

  // D. Danger signs. Whether any real sign was ticked is the assessment
  // model's own rule; only the option-name -> pointer mapping is here.
  void _dangerSigns(
    Map<String, dynamic> inputs,
    Set<String> reasons,
    _Picks out,
  ) {
    List<String> options(String field) {
      final raw = inputs[field];
      return raw is List
          ? [
              for (final v in raw)
                if (v != null) v.toString(),
            ]
          : const [];
    }

    final signs = DangerSignsRiskIdentification(
      dangerSignsExperienced12: options('dangerSignsExperienced12'),
      dangerSignsExperienced13To27: options('dangerSignsExperienced13To27'),
      dangerSignsExperienced28To40: options('dangerSignsExperienced28To40'),
    );
    // NABA pointer 7.9 covers "Other" too, though Spice refers it non-urgent.
    if (!signs.hasDangerSigns &&
        !signs.hasOtherDangerSign &&
        !reasons.contains(AncConditions.dangerSigns)) {
      return;
    }
    final ids = [
      for (final option in signs.allDangerSigns)
        ...?_dangerByName[normaliseOption(option)],
      _goToHospital,
    ];
    out.danger.addAll(ids);
    final noPointer = {...noPointerDangerSignOptions};
    final seen = <String>{};
    out.unmatchedDangerSigns.addAll([
      for (final option in signs.allDangerSigns)
        if (noPointer.contains(normaliseOption(option)) &&
            seen.add(normaliseOption(option)))
          option.trim(),
    ]);
    out.action(AncActionTriggers.dangerSigns, ActionUrgency.now, ids);
    out.referral.add(_goToHospital);
  }

  // E. High BP / pre-eclampsia.
  void _bloodPressure(
    NabaRequest req,
    Map<String, dynamic> inputs,
    Set<String> reasons,
    _Picks out,
  ) {
    final preEclampsia = reasons.contains(AncConditions.suspectedPreEclampsia);
    final byReason =
        preEclampsia ||
        reasons.contains(AncConditions.highBloodPressure) ||
        reasons.contains(AncConditions.risingBpTrend);
    final sys =
        _number(inputs['bloodPressureSystolic']) ??
        req.currentVitals?.bloodPressureSystolic?.toDouble();
    final dia =
        _number(inputs['bloodPressureDiastolic']) ??
        req.currentVitals?.bloodPressureDiastolic?.toDouble();
    // ANC-4.3: 140/90 or above is high BP.
    final byReading =
        (sys != null && sys >= bpHighSystolic) ||
        (dia != null && dia >= bpHighDiastolic);
    if (!byReason && !byReading) return;
    const ids = [_highBp, _preEclampsiaSigns, _goToHospital];
    out.danger.addAll(ids);
    out.action(
      AncActionTriggers.highBloodPressure,
      preEclampsia ? ActionUrgency.now : ActionUrgency.today,
      ids,
    );
    if (preEclampsia) out.referral.add(_goToHospital);
  }

  // F. Anaemia.
  void _anaemia(Set<String> reasons, _Picks out) {
    final severe = reasons.contains(AncConditions.severeAnaemia);
    final milder =
        reasons.contains(AncConditions.moderateAnaemia) ||
        reasons.contains(AncConditions.mildAnaemia);
    if (!severe && !milder) return;
    out.counselling.addAll(_anaemiaCounselling);
    out.action(
      AncActionTriggers.anaemia,
      severe ? ActionUrgency.now : ActionUrgency.today,
      [if (severe) ..._highRisk, ..._anaemiaCounselling],
    );
    if (severe) out.referral.add(_highRisk.last);
  }

  // G. High-risk characteristics, cited only where the pack's own ANC-3.5
  // thresholds are met (assumed decision 4).
  void _highRiskRule(
    NabaRequest req,
    Map<String, dynamic> inputs,
    Set<String> reasons,
    _Picks out,
  ) {
    final age = req.ageYears;
    final height = _number(inputs['height']);
    final weight = _number(inputs['weight']) ?? req.currentVitals?.weight;
    final meets =
        // Pack: pregnancy below 18 years, or at 35 years or above. The app
        // only raises highRiskAge above 35, so the >= 35 side cannot fire at
        // exactly 35: a 35-year-old is not cited until the clinical lead
        // decides (spec decision 4/15).
        (reasons.contains(AncConditions.highRiskAge) &&
            age != null &&
            (age < pregnancyAgeMin || age >= ancPackHighRiskAgeFrom)) ||
        // Pack: height below 145 cm.
        (reasons.contains(AncConditions.lowHeight) &&
            height != null &&
            height < heightLowCm) ||
        // Pack: weight below 40 kg (the app's own cut-off is 45).
        (reasons.contains(AncConditions.lowWeight) &&
            weight != null &&
            weight < ancPackLowWeightKg) ||
        // Pack: pre-eclampsia/eclampsia, severe anaemia. High parity (pack:
        // more than four children) cannot be checked from the request.
        reasons.contains(AncConditions.historyConvulsions) ||
        reasons.contains(AncConditions.historySevereAnaemia);
    if (!meets) return;
    out.action(AncActionTriggers.highRisk, ActionUrgency.today, _highRisk);
    out.referral.add(_highRisk.last);
  }

  // H. Fetal growth.
  void _fetalGrowth(Set<String> reasons, _Picks out) {
    if (reasons.contains(AncConditions.abnormalFundalHeight)) {
      out.counselling.add(AncOfflineContract.fundalHeight);
    }
    if (reasons.contains(AncConditions.abnormalWeightGain)) {
      out.counselling.add(AncOfflineContract.weightGain);
    }
  }

  // I. Care gaps, decided by the evaluator's own rules so thresholds live in
  // one place.
  void _careGaps(NabaRequest req, Map<String, dynamic> inputs, _Picks out) {
    final gaps = AncReferralEvaluator.evaluateGaps(
      gestationalAgeWeeks: req.gestationalWeeks?.toDouble(),
      ttTdCompleted: inputs['ttTdCompleted']?.toString(),
      ultrasound: inputs['ultrasound']?.toString(),
      ancFromMedicalDoctor: inputs['ancFromMedicalDoctor']?.toString(),
      // Answered fields only: advice needs a recorded low count.
      ifaTotalConsumed: _number(inputs['ifaTotalConsumed'])?.toInt() ??
          ancTabletConsumptionMin,
      calciumTotalConsumed:
          _number(inputs['calciumTotalConsumed'])?.toInt() ??
              ancTabletConsumptionMin,
      facilityIdentifiedForDelivery: inputs['facilityIdentifiedForDelivery']
          ?.toString(),
      // Unknown visit number reads as enough visits, like the tablet
      // counts above: no "fewer than 3 ANCs" advice without a real count.
      previousAncVisits: switch (_number(inputs['ancVisitNumber'])) {
        final n? => n.toInt() - 1,
        null => ancMinVisitsRequired,
      },
    ).gaps;
    const week = ActionUrgency.thisWeek;
    for (final gap in gaps) {
      switch (gap) {
        case AncConditions.gapTtIncomplete:
          out.action(AncActionTriggers.ttVaccination, week, [
            AncOfflineContract.ttVaccine,
          ]);
        case AncConditions.gapUsgNotDone:
          out.action(AncActionTriggers.ultrasound, week, [
            AncOfflineContract.doctorCheckUp,
          ]);
        case AncConditions.gapNoDoctorAnc:
          out.action(AncActionTriggers.doctorAnc, week, [
            AncOfflineContract.doctorCheckUp,
          ]);
        case AncConditions.gapFewAncVisits:
          // The gap only fires from 36 weeks (third trimester), so the
          // second-trimester id is unreachable today; kept because spec §8
          // names it and it costs nothing if the gap rule ever widens.
          final t2 = trimesterOf(req.gestationalWeeks) == 2;
          out.action(AncActionTriggers.fewAncVisits, week, [
            t2 ? AncOfflineContract.visitsSix : AncOfflineContract.visitsFour,
          ]);
        case AncConditions.gapInadequateIfa ||
            AncConditions.gapInadequateCalcium:
          out.counselling.addAll(_ironCalcium);
        case AncConditions.gapDeliveryFacilityNotIdentified:
          out.action(AncActionTriggers.facilityNotIdentified, week, [
            AncOfflineContract.deliveryFacility,
          ]);
        case AncConditions.gapPlannedHomeDelivery:
          out.action(AncActionTriggers.homeDelivery, week, [
            AncOfflineContract.homeDelivery,
            AncOfflineContract.deliveryFacility,
            AncOfflineContract.transport,
          ]);
      }
    }
  }

  static Map<String, dynamic> _ancInputs(NabaRequest req) {
    for (final a in req.assessments) {
      if (a.assessmentType.toUpperCase() == 'ANC') return a.referralInputs;
    }
    return const {};
  }

  static double? _number(Object? v) =>
      v is num ? v.toDouble() : double.tryParse(v?.toString().trim() ?? '');
}

/// Ids gathered by the rules, resolved against the pack in [build].
class _Picks {
  final counselling = <String>[];
  final danger = <String>[];
  final unmatchedDangerSigns = <String>[];
  final referral = <String>[];
  final _actions = <(String, ActionUrgency, List<String>)>[];

  void action(String trigger, ActionUrgency urgency, List<String> ids) =>
      _actions.add((trigger, urgency, ids));

  PointerSelection build({
    required GuidelinePack fullPack,
    required GuidelinePack visitPack,
    required List<String> checklist,
    required int? weeks,
  }) {
    final order = {
      for (var i = 0; i < fullPack.pointers.length; i++)
        fullPack.pointers[i].id: i,
    };
    final inVisit = {for (final p in visitPack.pointers) p.id};
    final missing = <String>{};

    // Ids absent from the whole pack are reported; ids outside this visit's
    // scope or stage are dropped quietly. Document order, no duplicates.
    List<String> keep(Iterable<String> ids) {
      final kept = <String>{};
      for (final id in ids) {
        if (!order.containsKey(id)) {
          missing.add(id);
        } else if (inVisit.contains(id)) {
          kept.add(id);
        }
      }
      return kept.toList()..sort((a, b) => order[a]!.compareTo(order[b]!));
    }

    final actions = <SelectedAction>[];
    for (final (trigger, urgency, ids) in _actions) {
      // A finding the pack does not cover for this visit stands, uncited:
      // the action stays with no pointer ids.
      actions.add(
        SelectedAction(
          trigger: trigger,
          urgency: urgency,
          pointerIds: keep(ids),
        ),
      );
    }
    // Stable: Now, then Today, then This week, rule order within each.
    final ordered = [
      for (final u in ActionUrgency.values)
        ...actions.where((a) => a.urgency == u),
    ];
    final referralCandidates = keep(referral).toSet();
    String? referralId;
    for (final id in referral) {
      if (referralCandidates.contains(id)) {
        referralId = id;
        break;
      }
    }
    return PointerSelection(
      checklist: keep(checklist),
      counselling: keep(counselling),
      dangerSigns: keep(danger),
      unmatchedDangerSigns: unmatchedDangerSigns,
      actions: ordered,
      referralGuidelineId: referralId,
      gestationalWeeks: weeks,
      missingIds: missing,
    );
  }
}
