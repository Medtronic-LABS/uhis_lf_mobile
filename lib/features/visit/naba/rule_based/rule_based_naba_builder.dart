import '../../../../core/constants/app_strings.dart';
import '../../../../core/models/programme.dart';
import '../../forms/visit_summary_details.dart';
import '../anc_visit_summary.dart';
import '../cited_item.dart';
import '../family_message_frame.dart';
import '../naba_models.dart';
import 'rule_based_naba_input.dart';

/// The offline template plan, built per programme: the content shown when
/// neither the AI service nor a guideline pack supplies one. Pure Dart, so
/// the template can be composed with other plan sources.
class RuleBasedNabaBuilder {
  RuleBasedNabaBuilder(this.input, {DateTime Function()? now})
    : _now = now ?? DateTime.now,
      _planProgrammes = ProgrammeSet.forPlan(input);

  final RuleBasedNabaInput input;
  final DateTime Function() _now;
  final ProgrammeSet _planProgrammes;

  /// Programmes in plan order.
  static const programmeOrder = [
    Programme.anc,
    Programme.ncd,
    Programme.pnc,
    Programme.imci,
    Programme.tb,
    Programme.epi,
  ];

  /// The programmes the plan covers (see [ProgrammeSet.forPlan]).
  ProgrammeSet get programmes => _planProgrammes;

  /// The template content for [p], regardless of whether the visit has it.
  RuleBasedSection sectionFor(Programme p) => switch (p) {
    Programme.anc => _anc(),
    Programme.ncd => _ncd(),
    Programme.pnc => _pnc(),
    Programme.imci => _imci(),
    Programme.tb => _tb(),
    Programme.epi => _epi(),
    _ => RuleBasedSection.empty,
  };

  /// [overrides] replace a programme's template section in place (see
  /// [sectionFor]), so another plan source can supply that programme's
  /// content while the order, fallback, summary, referral, rationale and
  /// family-message frame stay here. An override for a programme outside the
  /// plan is ignored.
  NabaResponse build({Map<Programme, RuleBasedSection> overrides = const {}}) {
    final plan = citedPlan(overrides: overrides);
    return NabaResponse(
      requestId: input.visitId,
      modelVersion: NabaModelVersion.ruleBasedFallback,
      generatedAt: _now().toIso8601String(),
      rationale: const NabaRationale(
        guidelineIds: ['WHO-ANC-2016', 'IMCI-2014', 'BN-NCD-2023'],
        sourceObservations: [
          'Programme context',
          'Gestational age',
          'Confirmed symptoms',
        ],
        modelVersion: NabaModelVersion.ruleBasedFallback,
        confidence: 0.7,
        humanReviewRequired: true,
      ),
      visitSummary: NabaVisitSummary(
        title: _summaryTitle(input.primaryProgramme),
        summary: _summaryBody(),
      ),
      nextActions: plan.actions.values,
      counselling: plan.counselling.values,
      followUp: plan.followUp.values,
      whatsappSummary: whatsappMessage(overrides: overrides),
      referralRecommendation: input.referralRecommended
          ? NabaReferralRecommendation(
              required_: true,
              destination:
                  VisitFlowStrings.referralDestinationUpazilaHealthComplex,
              urgency: 'Today',
              // Offline card copy = Step 2 referredReasons (or EPI overdue
              // text). Never the generic "clinical assessment" sentence.
              reason: input.referralReason,
            )
          : null,
    );
  }

  /// The next actions, counselling and follow-up of the plan, in programme
  /// order, each with the guideline ids that cite it (empty for template
  /// items and the no-actions fallback), like [citedWhatsapp]. Takes the same
  /// [overrides] as [build].
  CitedPlanLists citedPlan({
    Map<Programme, RuleBasedSection> overrides = const {},
  }) {
    final actions = <CitedItem<NabaNextAction>>[];
    final counselling = <CitedItem<String>>[];
    final followUp = <CitedItem<NabaFollowUpItem>>[];
    for (final p in programmeOrder.where(_planProgrammes.contains)) {
      final section = overrides[p] ?? sectionFor(p);
      actions.addAll(section.actions);
      counselling.addAll(section.counselling);
      followUp.addAll(section.followUp);
    }

    if (actions.isEmpty) {
      actions.addAll(
        [
          NabaNextAction(
            priority: 1,
            action: VisitFlowStrings.noActionsFallback,
            urgency: 'Today',
          ),
        ].uncited,
      );
      counselling.addAll([VisitFlowStrings.noActionsCounselling].uncited);
      if (VisitSummaryDetails.shouldAddGenericFollowUpFallback(
        programmes: input.confirmedProgrammes,
        primaryProgramme: input.primaryProgramme,
        assessmentTypes: input.submittedAssessmentTypes,
      )) {
        followUp.addAll(
          [
            NabaFollowUpItem(
              activity: VisitFlowStrings.noActionsFollowUpActivity,
              timeline: VisitFlowStrings.followUpTimelineFourWeeks,
            ),
          ].uncited,
        );
      }
    }
    return CitedPlanLists(actions, counselling, followUp);
  }

  /// The family WhatsApp message as cited lines, built from the plan's
  /// programmes (see [ProgrammeSet.forPlan]) and the same [overrides] as
  /// [build]; template lines cite nothing.
  List<CitedItem<String>> citedWhatsapp({
    Map<Programme, RuleBasedSection> overrides = const {},
  }) {
    final shown = _planProgrammes;
    return familyMessageFrame([
      for (final p in programmeOrder.where(shown.contains))
        ...(overrides[p] ?? sectionFor(p)).whatsappLines,
      if (shown.isEmpty)
        ..._uncited([
          '',
          VisitFlowStrings.whatsappRoutineHeader,
          VisitFlowStrings.whatsappRoutineBody,
          '',
          VisitFlowStrings.whatsappRoutineNextVisit,
        ]),
    ], referred: input.referralRecommended);
  }

  /// The family WhatsApp message text: [citedWhatsapp] joined.
  String whatsappMessage({
    Map<Programme, RuleBasedSection> overrides = const {},
  }) => familyMessageText(citedWhatsapp(overrides: overrides));

  static List<CitedItem<String>> _uncited(List<String> lines) => [
    for (final l in lines) CitedItem(l, const []),
  ];

  String _summaryBody() {
    final p = _planProgrammes;
    final epi = input.epiVisitSummary;
    if (p.anc) return ancVitalsSummary(input.vitals, input.labs);
    if (p.ncd) return _ncdVitalsSummary();
    if (p.pnc) return VisitFlowStrings.summaryBodyPnc;
    if (p.imci) return VisitFlowStrings.summaryBodyImci;
    if (p.tb) return VisitFlowStrings.summaryBodyTb;
    if (p.epi && epi != null) return EpiVisitRecoStrings.visitSummary(epi);
    return VisitFlowStrings.summaryBodyDefault;
  }

  String _ncdVitalsSummary() {
    final v = input.vitals;
    if (v == null) return VisitFlowStrings.ncdVitalsNoData;
    final bpPart =
        (v.bloodPressureSystolic != null && v.bloodPressureDiastolic != null)
        ? VisitFlowStrings.bpAvgPartFor(
            v.bloodPressureSystolic!,
            v.bloodPressureDiastolic!,
          )
        : VisitFlowStrings.bpAssessedFallback;
    final gl = input.labs.isNotEmpty ? input.labs.first : null;
    final glPart = gl != null
        ? VisitFlowStrings.glucosePartFor(gl.value, gl.unit, gl.abnormal)
        : '';
    final bpHigh =
        v.bloodPressureSystolic != null && v.bloodPressureSystolic! >= 140;
    final status = bpHigh
        ? VisitFlowStrings.ncdStatusHigh
        : VisitFlowStrings.ncdStatusNormal;
    return '$bpPart$glPart. $status';
  }

  static String _summaryTitle(Programme p) => switch (p) {
    Programme.anc => VisitFlowStrings.summaryTitleAnc,
    Programme.pnc => VisitFlowStrings.summaryTitlePnc,
    Programme.ncd => VisitFlowStrings.summaryTitleNcd,
    Programme.imci => VisitFlowStrings.summaryTitleImci,
    Programme.tb => VisitFlowStrings.summaryTitleTb,
    Programme.epi => EpiVisitRecoStrings.visitSummaryTitle,
    _ => VisitFlowStrings.summaryTitleDefault,
  };

  static List<CitedItem<NabaNextAction>> _actions(
    String programme,
    List<(String, String)> items,
  ) => [
    for (var i = 0; i < items.length; i++)
      NabaNextAction(
        priority: i + 1,
        action: items[i].$1,
        urgency: items[i].$2,
        programme: programme,
      ),
  ].uncited;

  static List<CitedItem<String>> _reminderBlock(
    String header,
    List<String> bullets,
    String next, {
    String? afterHeader,
  }) => _uncited([
    '',
    header,
    ?afterHeader,
    '',
    VisitFlowStrings.whatsappRemindersHeader,
    ...bullets,
    '',
    next,
  ]);

  RuleBasedSection _anc() {
    final gw = input.gestationalWeeks;
    return RuleBasedSection(
      actions: ancBaselineActions(gw).uncited,
      counselling: [
        VisitFlowStrings.ancCounselling1,
        VisitFlowStrings.ancCounselling2,
        VisitFlowStrings.ancCounselling3,
        VisitFlowStrings.ancCounselling4,
        VisitFlowStrings.ancCounselling5,
      ].uncited,
      followUp: [ancBaselineFollowUp()].uncited,
      whatsappLines: _reminderBlock(
        VisitFlowStrings.whatsappAncHeader,
        [
          VisitFlowStrings.whatsappAncBullet1,
          VisitFlowStrings.whatsappAncBullet2,
          VisitFlowStrings.whatsappAncBullet3,
          VisitFlowStrings.whatsappAncBullet4,
          VisitFlowStrings.whatsappAncBullet5,
        ],
        VisitFlowStrings.whatsappAncNextVisit,
        afterHeader: gw == null
            ? null
            : VisitFlowStrings.whatsappAncGestationalAge(gw),
      ),
    );
  }

  RuleBasedSection _ncd() => RuleBasedSection(
    actions: _actions('NCD', [
      (VisitFlowStrings.ncdAction1, 'Today'),
      (VisitFlowStrings.ncdAction2, 'Today'),
      (VisitFlowStrings.ncdAction3, 'Today'),
      (VisitFlowStrings.ncdAction4, 'This week'),
    ]),
    counselling: [
      VisitFlowStrings.ncdCounselling1,
      VisitFlowStrings.ncdCounselling2,
      VisitFlowStrings.ncdCounselling3,
      VisitFlowStrings.ncdCounselling4,
      VisitFlowStrings.ncdCounselling5,
    ].uncited,
    followUp: [
      NabaFollowUpItem(
        activity: VisitFlowStrings.ncdFollowUpActivity,
        timeline: VisitFlowStrings.followUpTimelineTwoWeeks,
        programme: 'NCD',
      ),
    ].uncited,
    whatsappLines: _reminderBlock(VisitFlowStrings.whatsappNcdHeader, [
      VisitFlowStrings.whatsappNcdBullet1,
      VisitFlowStrings.whatsappNcdBullet2,
      VisitFlowStrings.whatsappNcdBullet3,
      VisitFlowStrings.whatsappNcdBullet4,
      VisitFlowStrings.whatsappNcdBullet5,
    ], VisitFlowStrings.whatsappNcdNextVisit),
  );

  RuleBasedSection _pnc() => RuleBasedSection(
    actions: _actions('PNC', [
      (VisitFlowStrings.pncAction1, 'Today'),
      (VisitFlowStrings.pncAction2, 'Today'),
      (VisitFlowStrings.pncAction3, 'Today'),
      (VisitFlowStrings.pncAction4, 'This week'),
    ]),
    counselling: [
      VisitFlowStrings.pncCounselling1,
      VisitFlowStrings.pncCounselling2,
      VisitFlowStrings.pncCounselling3,
      VisitFlowStrings.pncCounselling4,
    ].uncited,
    followUp: [
      NabaFollowUpItem(
        activity: VisitFlowStrings.pncFollowUpActivity,
        timeline: VisitFlowStrings.followUpTimelineSevenDays,
        programme: 'PNC',
      ),
    ].uncited,
    whatsappLines: _reminderBlock(VisitFlowStrings.whatsappPncHeader, [
      VisitFlowStrings.whatsappPncBullet1,
      VisitFlowStrings.whatsappPncBullet2,
      VisitFlowStrings.whatsappPncBullet3,
      VisitFlowStrings.whatsappPncBullet4,
    ], VisitFlowStrings.whatsappPncNextVisit),
  );

  RuleBasedSection _imci() => RuleBasedSection(
    actions: _actions('IMCI', [
      (VisitFlowStrings.imciAction1, 'Today'),
      (VisitFlowStrings.imciAction2, 'Today'),
      (VisitFlowStrings.imciAction3, 'Today'),
    ]),
    counselling: [
      VisitFlowStrings.imciCounselling1,
      VisitFlowStrings.imciCounselling2,
      VisitFlowStrings.imciCounselling3,
      VisitFlowStrings.imciCounselling4,
    ].uncited,
    followUp: [
      NabaFollowUpItem(
        activity: VisitFlowStrings.imciFollowUpActivity,
        timeline: VisitFlowStrings.followUpTimelineTwoDays,
        programme: 'IMCI',
      ),
    ].uncited,
    whatsappLines: _reminderBlock(VisitFlowStrings.whatsappImciHeader, [
      VisitFlowStrings.whatsappImciBullet1,
      VisitFlowStrings.whatsappImciBullet2,
      VisitFlowStrings.whatsappImciBullet3,
    ], VisitFlowStrings.whatsappImciNextVisit),
  );

  RuleBasedSection _tb() => RuleBasedSection(
    actions: _actions('TB', [
      (VisitFlowStrings.tbAction1, 'Today'),
      (VisitFlowStrings.tbAction2, 'Today'),
    ]),
    counselling: [
      VisitFlowStrings.tbCounselling1,
      VisitFlowStrings.tbCounselling2,
      VisitFlowStrings.tbCounselling3,
    ].uncited,
    followUp: [
      NabaFollowUpItem(
        activity: VisitFlowStrings.tbFollowUpActivity,
        timeline: VisitFlowStrings.followUpTimelineTwoWeeks,
        programme: 'TB',
      ),
    ].uncited,
    whatsappLines: _reminderBlock(VisitFlowStrings.whatsappTbHeader, [
      VisitFlowStrings.whatsappTbBullet1,
      VisitFlowStrings.whatsappTbBullet2,
      VisitFlowStrings.whatsappTbBullet3,
    ], VisitFlowStrings.whatsappTbNextCheck),
  );

  RuleBasedSection _epi() {
    final epi = input.epiVisitSummary;
    final whatsapp = epi == null
        ? const <CitedItem<String>>[]
        : _uncited(['', EpiVisitRecoStrings.whatsappMessage(epi)]);
    if (epi != null && epi.overdueCount > 0) {
      return RuleBasedSection(
        actions: [
          NabaNextAction(
            priority: 1,
            action: EpiVisitRecoStrings.catchUpAction(
              EpiVisitRecoStrings.overdueNames(epi),
            ),
            urgency: 'Now',
            programme: 'EPI',
          ),
        ].uncited,
        counselling: EpiVisitRecoStrings.counsellingLines(epi).uncited,
        followUp: [
          NabaFollowUpItem(
            activity: EpiVisitRecoStrings.followUpActivity(
              EpiVisitRecoStrings.nextMilestone(epi),
              EpiVisitRecoStrings.nextMilestoneNames(epi),
            ),
            timeline:
                EpiVisitRecoStrings.nextMilestone(epi) ??
                VisitFlowStrings.followUpTimelineRoutine,
            programme: 'EPI',
            resolvedDate: epi.nextMilestoneDate,
          ),
        ].uncited,
        whatsappLines: whatsapp,
      );
    }
    return RuleBasedSection(
      actions: [
        NabaNextAction(
          priority: 1,
          action: EpiVisitRecoStrings.allVaccinesUpToDate,
          urgency: 'Routine',
          programme: 'EPI',
        ),
      ].uncited,
      followUp: [
        NabaFollowUpItem(
          activity: EpiVisitRecoStrings.followUpActivity(
            epi == null ? null : EpiVisitRecoStrings.nextMilestone(epi),
            epi == null
                ? const []
                : EpiVisitRecoStrings.nextMilestoneNames(epi),
          ),
          timeline:
              (epi == null ? null : EpiVisitRecoStrings.nextMilestone(epi)) ??
              VisitFlowStrings.followUpTimelineRoutine,
          programme: 'EPI',
          resolvedDate: epi?.nextMilestoneDate,
        ),
      ].uncited,
      whatsappLines: whatsapp,
    );
  }
}
