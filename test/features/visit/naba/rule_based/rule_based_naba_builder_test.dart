import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/immunisation/epi_visit_summary.dart';
import 'package:uhis_next/features/visit/naba/cited_item.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/rule_based/rule_based_naba_builder.dart';
import 'package:uhis_next/features/visit/naba/rule_based/rule_based_naba_input.dart';

RuleBasedNabaInput _input({
  Set<Programme> programmes = const {},
  Programme primary = Programme.pw,
  List<String> types = const [],
  int? gw,
  NabaVitalSnapshot? vitals,
  List<NabaLabResult> labs = const [],
  EpiVisitSummary? epi,
  bool referral = false,
}) => RuleBasedNabaInput(
  visitId: 'v1',
  confirmedProgrammes: programmes,
  primaryProgramme: primary,
  submittedAssessmentTypes: types,
  gestationalWeeks: gw,
  vitals: vitals,
  labs: labs,
  epiVisitSummary: epi,
  referralRecommended: referral,
  referralReason: 'reason text',
);

RuleBasedNabaBuilder _builder(RuleBasedNabaInput input) =>
    RuleBasedNabaBuilder(input, now: () => DateTime.utc(2026, 1, 2));

const _overdue = EpiVisitSummary(
  overdueCount: 2,
  overdueVaccineNames: ['Penta 1', 'PCV 1'],
  overdueVaccineCodes: ['penta1', 'pcv1'],
  currentMilestoneLabel: '6 Weeks',
  currentMilestoneKey: '6w',
  nextMilestoneLabel: '10 Weeks',
  nextMilestoneKey: '10w',
);

const _upToDate = EpiVisitSummary(
  overdueCount: 0,
  overdueVaccineNames: [],
  overdueVaccineCodes: [],
  currentMilestoneLabel: '',
  currentMilestoneKey: '',
);

void main() {
  final savedLanguage = AppLocale.current;
  setUp(() => AppLocale.current = AppLanguage.english);
  tearDown(() => AppLocale.current = savedLanguage);

  group('ProgrammeSet.forPlan', () {
    test('ANC alone is ANC', () {
      final s = ProgrammeSet.forPlan(_input(programmes: {Programme.anc}));
      expect(s.anc, isTrue);
      expect(s.pnc, isFalse);
    });

    test('pregnancy-outcome-only visit drops ANC', () {
      final s = ProgrammeSet.forPlan(
        _input(programmes: {Programme.anc}, types: ['PREGNANCYOUTCOME']),
      );
      expect(s.anc, isFalse);
      expect(s.pnc, isFalse);
    });

    test('a PNC-mother assessment drops ANC and counts as PNC', () {
      final s = ProgrammeSet.forPlan(
        _input(
          programmes: {Programme.anc},
          types: ['PREGNANCYOUTCOME', 'PNC_MOTHER'],
        ),
      );
      expect(s.anc, isFalse);
      expect(s.pnc, isTrue);
    });

    test('a vaccination-only visit is EPI through the primary programme', () {
      final s = ProgrammeSet.forPlan(_input(primary: Programme.epi));
      expect(s.epi, isTrue);
      expect(s.isEmpty, isFalse);
    });
  });

  group('sectionFor', () {
    test('ANC: baseline actions, five counselling lines, one follow-up', () {
      final s = _builder(_input(gw: 20)).sectionFor(Programme.anc);
      expect(s.actions.every((a) => a.programme == 'ANC'), isTrue);
      expect(s.actions.first.action, VisitFlowStrings.ancAction1);
      expect(s.counselling, hasLength(5));
      expect(s.followUp.single.programme, 'ANC');
      expect(
        s.whatsappLines.map((l) => l.value),
        contains(VisitFlowStrings.whatsappAncGestationalAge(20)),
      );
    });

    test('ANC from 36 weeks leads with the near-term action', () {
      final s = _builder(_input(gw: 36)).sectionFor(Programme.anc);
      expect(s.actions.first.action, VisitFlowStrings.ancActionNearTerm);
    });

    test('ANC without gestational age has no gestational line', () {
      final s = _builder(_input()).sectionFor(Programme.anc);
      expect(
        s.whatsappLines.map((l) => l.value),
        isNot(contains(VisitFlowStrings.whatsappAncGestationalAge(20))),
      );
    });

    test('NCD: four actions with priorities 1-4, last one this week', () {
      final s = _builder(_input()).sectionFor(Programme.ncd);
      expect(s.actions.map((a) => a.priority), [1, 2, 3, 4]);
      expect(s.actions.last.urgency, 'This week');
      expect(s.actions.every((a) => a.programme == 'NCD'), isTrue);
      expect(s.counselling.first, VisitFlowStrings.ncdCounselling1);
      expect(
        s.followUp.single.timeline,
        VisitFlowStrings.followUpTimelineTwoWeeks,
      );
    });

    test('PNC: seven-day follow-up', () {
      final s = _builder(_input()).sectionFor(Programme.pnc);
      expect(s.actions, hasLength(4));
      expect(s.counselling, hasLength(4));
      expect(
        s.followUp.single.timeline,
        VisitFlowStrings.followUpTimelineSevenDays,
      );
    });

    test('IMCI: three actions, two-day follow-up', () {
      final s = _builder(_input()).sectionFor(Programme.imci);
      expect(s.actions, hasLength(3));
      expect(
        s.followUp.single.timeline,
        VisitFlowStrings.followUpTimelineTwoDays,
      );
    });

    test('TB: two actions, three counselling lines', () {
      final s = _builder(_input()).sectionFor(Programme.tb);
      expect(s.actions, hasLength(2));
      expect(s.counselling, hasLength(3));
    });

    test('EPI with overdue vaccines: catch-up action now', () {
      final s = _builder(_input(epi: _overdue)).sectionFor(Programme.epi);
      expect(s.actions.single.urgency, 'Now');
      expect(
        s.actions.single.action,
        EpiVisitRecoStrings.catchUpAction(
          EpiVisitRecoStrings.overdueNames(_overdue),
        ),
      );
      expect(s.counselling, EpiVisitRecoStrings.counsellingLines(_overdue));
      expect(s.whatsappLines.map((l) => l.value), [
        '',
        EpiVisitRecoStrings.whatsappMessage(_overdue),
      ]);
    });

    test('EPI up to date: routine action and no counselling', () {
      final s = _builder(_input(epi: _upToDate)).sectionFor(Programme.epi);
      expect(s.actions.single.action, EpiVisitRecoStrings.allVaccinesUpToDate);
      expect(s.actions.single.urgency, 'Routine');
      expect(s.counselling, isEmpty);
    });

    test('EPI without a summary adds no WhatsApp block', () {
      final s = _builder(_input()).sectionFor(Programme.epi);
      expect(s.whatsappLines, isEmpty);
      expect(s.actions.single.urgency, 'Routine');
    });

    test('a programme without a template has an empty section', () {
      final s = _builder(_input()).sectionFor(Programme.pw);
      expect(s.actions, isEmpty);
      expect(s.counselling, isEmpty);
      expect(s.followUp, isEmpty);
      expect(s.whatsappLines, isEmpty);
    });
  });

  group('build', () {
    test('mixed ANC + NCD concatenates sections in programme order', () {
      final r = _builder(
        _input(programmes: {Programme.ncd, Programme.anc}, gw: 20),
      ).build();
      final anc = _builder(_input(gw: 20)).sectionFor(Programme.anc);
      final ncd = _builder(_input()).sectionFor(Programme.ncd);
      expect(r.nextActions.map((a) => a.action), [
        ...anc.actions.map((a) => a.action),
        ...ncd.actions.map((a) => a.action),
      ]);
      expect(r.counselling, [...anc.counselling, ...ncd.counselling]);
      expect(r.followUp, hasLength(2));
      expect(r.visitSummary.title, VisitFlowStrings.summaryTitleDefault);
    });

    test('ANC summary body uses the ANC vitals, NCD the NCD vitals', () {
      expect(
        _builder(
          _input(programmes: {Programme.anc}),
        ).build().visitSummary.summary,
        VisitFlowStrings.ancVitalsNoData,
      );
      expect(
        _builder(
          _input(programmes: {Programme.ncd}),
        ).build().visitSummary.summary,
        VisitFlowStrings.ncdVitalsNoData,
      );
    });

    test('summary body per remaining programme', () {
      String body(Set<Programme> p) =>
          _builder(_input(programmes: p)).build().visitSummary.summary;
      expect(body({Programme.pnc}), VisitFlowStrings.summaryBodyPnc);
      expect(body({Programme.imci}), VisitFlowStrings.summaryBodyImci);
      expect(body({Programme.tb}), VisitFlowStrings.summaryBodyTb);
      expect(body({}), VisitFlowStrings.summaryBodyDefault);
    });

    test('pregnancy-outcome-only ANC visit yields the no-actions fallback', () {
      final r = _builder(
        _input(programmes: {Programme.anc}, types: ['PREGNANCYOUTCOME']),
      ).build();
      expect(r.nextActions.single.action, VisitFlowStrings.noActionsFallback);
      expect(r.counselling, [VisitFlowStrings.noActionsCounselling]);
    });

    test('no programme: fallback action, counselling and metadata', () {
      final r = _builder(_input()).build();
      expect(r.nextActions.single.action, VisitFlowStrings.noActionsFallback);
      expect(r.nextActions.single.urgency, 'Today');
      expect(r.counselling, [VisitFlowStrings.noActionsCounselling]);
      expect(r.requestId, 'v1');
      expect(r.modelVersion, NabaModelVersion.ruleBasedFallback);
      expect(r.generatedAt, '2026-01-02T00:00:00.000Z');
      expect(r.rationale.confidence, 0.7);
      expect(r.rationale.humanReviewRequired, isTrue);
      expect(r.referralRecommendation, isNull);
    });

    test('EPI-only visit via the primary programme', () {
      final r = _builder(_input(primary: Programme.epi, epi: _overdue)).build();
      expect(r.nextActions.single.programme, 'EPI');
      expect(
        r.visitSummary.summary,
        EpiVisitRecoStrings.visitSummary(_overdue),
      );
      expect(r.visitSummary.title, EpiVisitRecoStrings.visitSummaryTitle);
    });

    test('a recommended referral carries the offline reason', () {
      final r = _builder(_input(referral: true)).build();
      expect(r.referralRecommendation!.reason, 'reason text');
      expect(r.referralRecommendation!.urgency, 'Today');
      expect(
        r.whatsappSummary,
        contains(VisitFlowStrings.whatsappReferralWarning),
      );
    });
  });

  group('citedWhatsapp', () {
    const override = RuleBasedSection(
      whatsappLines: [
        CitedItem('', []),
        CitedItem('anc override block', ['ANC-1.1']),
      ],
    );

    test(
      'text is the joined values; frame and template lines cite nothing',
      () {
        final b = _builder(_input(programmes: {Programme.anc, Programme.ncd}));
        final lines = b.citedWhatsapp(overrides: {Programme.anc: override});
        expect(
          b.whatsappMessage(overrides: {Programme.anc: override}),
          lines.map((l) => l.value).join('\n').trim(),
        );
        final cited = lines.where((l) => l.ids.isNotEmpty).toList();
        expect(cited.single.value, 'anc override block');
        expect(cited.single.ids, ['ANC-1.1']);
        expect(lines.first.value, VisitFlowStrings.whatsappGreeting);
        expect(lines.last.value, VisitFlowStrings.whatsappClosing);
      },
    );

    test('the referral warning is part of the frame when referred', () {
      final lines = _builder(_input(referral: true)).citedWhatsapp();
      expect(
        lines.map((l) => l.value),
        contains(VisitFlowStrings.whatsappReferralWarning),
      );
    });
  });

  group('whatsappMessage', () {
    test('greeting, sections in order, then closing', () {
      final msg = _builder(
        _input(programmes: {Programme.tb, Programme.ncd}),
      ).whatsappMessage();
      expect(msg.startsWith(VisitFlowStrings.whatsappGreeting), isTrue);
      expect(msg.endsWith(VisitFlowStrings.whatsappClosing), isTrue);
      expect(
        msg.indexOf(VisitFlowStrings.whatsappNcdHeader),
        lessThan(msg.indexOf(VisitFlowStrings.whatsappTbHeader)),
      );
      expect(msg, isNot(contains(VisitFlowStrings.whatsappRoutineHeader)));
    });

    test('no programme: routine block', () {
      expect(
        _builder(_input()).whatsappMessage(),
        contains(VisitFlowStrings.whatsappRoutineHeader),
      );
    });
  });

  group('overrides', () {
    const override = RuleBasedSection(
      actions: [
        NabaNextAction(priority: 1, action: 'anc override', urgency: 'Now'),
      ],
      counselling: ['anc override counselling'],
      followUp: [NabaFollowUpItem(activity: 'anc fu', timeline: 'soon')],
      whatsappLines: [
        CitedItem('', []),
        CitedItem('anc override block', ['ANC-1.1']),
      ],
    );

    test('programmeOrder starts with ANC', () {
      expect(RuleBasedNabaBuilder.programmeOrder.first, Programme.anc);
    });

    test('an override replaces that programme in place, others stay', () {
      final r = _builder(
        _input(programmes: {Programme.anc, Programme.ncd}),
      ).build(overrides: {Programme.anc: override});
      expect(r.nextActions.first.action, 'anc override');
      expect(r.nextActions.length, 1 + 4);
      expect(r.nextActions[1].action, VisitFlowStrings.ncdAction1);
      expect(r.counselling.first, 'anc override counselling');
      expect(r.followUp.map((f) => f.activity).toList(), [
        'anc fu',
        VisitFlowStrings.ncdFollowUpActivity,
      ]);
      expect(r.whatsappSummary, contains('anc override block'));
      expect(
        r.whatsappSummary,
        isNot(contains(VisitFlowStrings.whatsappAncHeader)),
      );
      expect(r.whatsappSummary, contains(VisitFlowStrings.whatsappNcdHeader));
    });

    test('override actions count against the no-actions fallback', () {
      final r = _builder(
        _input(programmes: {Programme.anc}),
      ).build(overrides: {Programme.anc: override});
      expect(
        r.nextActions.map((a) => a.action),
        isNot(contains(VisitFlowStrings.noActionsFallback)),
      );
    });

    test('an override for a programme outside the plan is ignored', () {
      final r = _builder(
        _input(programmes: {Programme.ncd}),
      ).build(overrides: {Programme.anc: override});
      expect(
        r.nextActions.map((a) => a.action),
        isNot(contains('anc override')),
      );
    });
  });

  group('whatsappMessage follows the plan programmes', () {
    test('pregnancy-outcome-only visit has no ANC block', () {
      final msg = _builder(
        _input(programmes: {Programme.anc}, types: ['PREGNANCYOUTCOME']),
      ).whatsappMessage();
      expect(msg, isNot(contains(VisitFlowStrings.whatsappAncHeader)));
    });

    test('a PNC-mother visit gets the PNC block, not ANC', () {
      final msg = _builder(
        _input(
          programmes: {Programme.anc},
          types: ['PREGNANCYOUTCOME', 'PNC_MOTHER'],
        ),
      ).whatsappMessage();
      expect(msg, isNot(contains(VisitFlowStrings.whatsappAncHeader)));
      expect(msg, contains(VisitFlowStrings.whatsappPncHeader));
    });
  });
}
