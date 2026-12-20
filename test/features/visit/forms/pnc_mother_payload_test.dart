import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/clinical/pnc_spice_rules.dart';
import 'package:uhis_next/core/risk/pnc_status.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/form_config.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';
import 'package:uhis_next/features/visit/forms/unified_section_rules.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';

import '../../../helpers/fake_form_deps.dart';

/// PNC mother against UHIS Spice's rmnch_pnc_visit.json,
/// PNCAssessmentEvaluator, PNCReferralEnum, AssessmentRMNCHFragment
/// (evaluateAndAddPncSummaryData) and AssessmentRMNCHSummaryFragment.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Answers that raise no risk and no gap.
  const calm = <String, dynamic>{
    'systolic': 120,
    'diastolic': 80,
    'pulse': 80,
    'temperature': 98.6,
    'hemoglobin': 12,
    'edema': 'absent',
    'urinaryAlbumin': 'absent',
    'urinaryBilirubin': 'absent',
    'htnPatient': 'no',
    'eclampsia': 'no',
    'dmPatient': 'no',
    'gdmPatient': 'no',
    'postpartumDangerSigns': ['none'],
    'vitaminAConsumed': 'yes',
    'ifaTabletsConsumed': '10',
    'calciumTabletsConsumed': '10',
    'familyPlanningMethods': 'pills',
    'daysSinceDelivery': 5,
    'pncVisitNumber': 1,
  };

  Map<String, dynamic> pnc([Map<String, dynamic> over = const {}]) =>
      UnifiedPayloadMapper.decompose(
        CanonicalVisitData({...calm, ...over}),
        {'pncMother'},
      ).single.details;

  Map<String, dynamic> maternal([Map<String, dynamic> over = const {}]) =>
      pnc(over)['maternalHealthAssessment'] as Map<String, dynamic>;

  List<String> urgent(Map<String, dynamic> p) =>
      ((p['motherRisks'] as Map?)?['URGENT'] as List?)?.cast<String>() ??
      const [];
  List<String> nonUrgent(Map<String, dynamic> p) =>
      ((p['motherRisks'] as Map?)?['NON_URGENT'] as List?)?.cast<String>() ??
      const [];

  group('payload fields', () {
    test('calm visit: no risks, no gaps, Spice illness block', () {
      final p = pnc();
      expect(p.containsKey('motherRisks'), isFalse);
      expect(p.containsKey('pncGaps'), isFalse);
      expect(p['pncIllness'], {
        'dmPatient': 'no',
        'gdmPatient': 'no',
        'htnPatient': 'no',
        'eclampsia': 'no',
        'anemia': 'None',
        'bloodSugar': false,
      });
    });

    test('all eight unit keys go out, answered or not', () {
      final m = maternal({
        'hemoglobin': null,
        'bloodSugar': 'fasting',
        'fastingBloodSugar': 5.0,
      });
      expect(m, containsPair('hemoglobinUnit', 'g/dL'));
      expect(m, containsPair('fastingBloodSugarUnit', 'mmol/L'));
      // Report 11.7: UHIS sends this even on a fasting reading.
      expect(m, containsPair('randomBloodSugarUnit', 'mmol/L'));
      for (final k in [
        'systolicUnit',
        'diastolicUnit',
        'pulseUnit',
        'weightUnit',
        'temperatureUnit',
      ]) {
        expect(m.containsKey(k), isTrue, reason: k);
      }
      expect(m.containsKey('randomBloodSugar'), isFalse);
    });

    test('no IFA / calcium "provided", no gravida', () {
      final p = pnc({
        'ifaTabletsProvided': '30',
        'calciumTabletsProvided': '30',
        'gravida': 1,
        'parity': 1,
        'livingChildren': 1,
      });
      final m = p['maternalHealthAssessment'] as Map;
      expect(m.containsKey('ifaTabletsProvided'), isFalse);
      expect(m.containsKey('calciumTabletsProvided'), isFalse);
      expect(p['pregnancyHistory'], {'parity': 1, 'livingChildren': 1});
    });

    test('pre-filled parity / living children not sent when card hidden',
        () {
      Map<String, dynamic> withHistory({int? ancVisits, int visitNo = 1}) =>
          UnifiedPayloadMapper.decompose(
            CanonicalVisitData({
              ...calm,
              'pncVisitNumber': visitNo,
              'parity': 2,
              'livingChildren': 2,
            }),
            {'pncMother'},
            pncMotherAncVisits: ancVisits,
          ).single.details;
      // Spice: shown on PNC visit 1 with no ANC visit.
      expect(withHistory()['pregnancyHistory'],
          {'parity': 2, 'livingChildren': 2});
      expect(withHistory(ancVisits: 0)['pregnancyHistory'], isNotNull);
      // Had ANC (values pre-filled from her pregnancy record): hidden.
      expect(withHistory(ancVisits: 1).containsKey('pregnancyHistory'),
          isFalse);
      expect(withHistory(visitNo: 2).containsKey('pregnancyHistory'),
          isFalse);
    });

    test('lab answers go out as Spice PNC codes', () {
      final m = maternal({
        'urinaryAlbumin': 'Absent',
        'urinaryBilirubin': 'NA',
        'edema': 'Present',
      });
      expect(m['urinaryAlbumin'], 'absent');
      expect(m['urinaryBilirubin'], 'na');
      expect(m['edema'], 'present');
      expect(maternal({'urinaryAlbumin': 'NA'})['urinaryAlbumin'], 'NA');
    });
  });

  group('urgent and non-urgent risks (report 11.9)', () {
    test('the high-risk C-section case gives UHIS labels, in order', () {
      final p = pnc({
        'postpartumDangerSigns': ['heavyBleeding', 'breastPainSwellingFever'],
        'systolic': 150,
        'diastolic': 95,
        'edema': 'present',
        'urinaryAlbumin': 'present',
        'urinaryBilirubin': 'present',
        'hemoglobin': 9,
        'htnPatient': 'yes',
        'onTreatmentHtnEclampsia': 'yes',
        'dmPatient': 'yes',
        'onTreatmentDmGdm': 'yes',
        'bloodSugar': 'fasting',
        'fastingBloodSugar': 6.0,
      });
      expect(urgent(p), [
        PncSpiceRules.urgentHeavyBleeding,
        PncSpiceRules.urgentHighBp,
        PncSpiceRules.urgentEdema,
        PncSpiceRules.urgentUrineAlbumin,
        PncSpiceRules.urgentJaundice,
      ]);
      expect(nonUrgent(p), [
        PncSpiceRules.moderateAnemia,
        PncSpiceRules.breastIssues,
        PncSpiceRules.htnOnTreatment,
        PncSpiceRules.dmOnTreatment,
      ]);
      expect(urgent(p).first, 'Heavy bleeding::অতিরিক্ত রক্তপাত');
      expect((p['pncIllness'] as Map)['bloodSugar'], isFalse);
      expect((p['pncIllness'] as Map)['anemia'], 'Moderate');
    });

    test('"other" is non-urgent; "none" is nothing', () {
      expect(nonUrgent(pnc({'postpartumDangerSigns': ['other']})),
          [PncSpiceRules.otherDangerSigns]);
      expect(pnc({'postpartumDangerSigns': ['none']})['motherRisks'],
          isNull);
    });

    test('known HTN with no treatment answer counts as not treated', () {
      expect(urgent(pnc({'htnPatient': 'yes'})),
          [PncSpiceRules.urgentHtnNotOnTreatment]);
      expect(urgent(pnc({'gdmPatient': 'yes'})),
          [PncSpiceRules.urgentDmNotOnTreatment]);
    });

    test('Hb bands follow Spice, 0 is not tested', () {
      expect(urgent(pnc({'hemoglobin': 7.9})),
          [PncSpiceRules.urgentSevereAnemia]);
      expect(nonUrgent(pnc({'hemoglobin': 10})),
          [PncSpiceRules.moderateAnemia]);
      expect(nonUrgent(pnc({'hemoglobin': 10.5})),
          [PncSpiceRules.mildAnemia]);
      expect(pnc({'hemoglobin': 0})['motherRisks'], isNull);
      expect((pnc({'hemoglobin': 0})['pncIllness'] as Map)['anemia'],
          'None');
    });

    test('temperature in °F: fever 100–101.89, high fever from 102', () {
      expect(nonUrgent(pnc({'temperature': 100})), [PncSpiceRules.fever]);
      expect(nonUrgent(pnc({'temperature': 101.89})), [PncSpiceRules.fever]);
      // Spice's gap (`100.0..<101.9`, then `>= 102.0`): 101.9 itself and
      // anything below 102 raise nothing, in Spice too.
      expect(pnc({'temperature': 101.9})['motherRisks'], isNull);
      expect(pnc({'temperature': 101.95})['motherRisks'], isNull);
      expect(urgent(pnc({'temperature': 102})),
          [PncSpiceRules.urgentHighFever]);
    });

    test('pulse outside 60–90 and high sugar are urgent', () {
      expect(urgent(pnc({'pulse': 95})), [PncSpiceRules.urgentAbnormalPulse]);
      expect(urgent(pnc({'pulse': 59})), [PncSpiceRules.urgentAbnormalPulse]);
      expect(
        urgent(pnc({'bloodSugar': 'random', 'randomBloodSugar': 11.1})),
        [PncSpiceRules.urgentHighBloodSugar],
      );
    });

    test('edema alone, or albumin alone, is not a risk', () {
      expect(pnc({'edema': 'present'})['motherRisks'], isNull);
      expect(pnc({'urinaryAlbumin': 'present'})['motherRisks'], isNull);
    });
    test('danger signs go out only as the coded list', () {
      // Separate legacy keys are neither sent nor evaluated; Spice sends
      // only postpartumDangerSigns. `convulsions` is an ICCM field.
      const legacy = {
        'heavyBleeding': 'yes',
        'foulSmellDischarge': 'yes',
        'severeAbdominalPain': 'yes',
        'difficultyBreathing': 'yes',
        'convulsions': 'yes',
        'unconsciousness': 'yes',
      };
      final p = pnc(legacy);
      final m = p['maternalHealthAssessment'] as Map<String, dynamic>;
      for (final key in legacy.keys) {
        expect(m.containsKey(key), isFalse, reason: key);
      }
      expect(m['postpartumDangerSigns'], ['none']);
      expect(p.containsKey('motherRisks'), isFalse);
    });
  });

  group('gaps', () {
    test('one supplementation entry lists every missing supplement', () {
      final p = pnc({
        'vitaminAConsumed': 'no',
        'ifaTabletsConsumed': '2',
        'calciumTabletsConsumed': '3',
      });
      expect(p['pncGaps'], [
        'Supplementation (Vitamin A, IFA, Calcium)'
            '::পরিপূরক (ভিটামিন এ, আয়রন, ক্যালসিয়াম)',
      ]);
    });

    test('missing Vitamin A answer is a gap, as in Spice', () {
      expect(pnc({'vitaminAConsumed': null})['pncGaps'], [
        'Supplementation (Vitamin A)::পরিপূরক (ভিটামিন এ)',
      ]);
    });

    test('no contraception is a gap', () {
      expect(pnc({'familyPlanningMethods': 'none'})['pncGaps'],
          [PncSpiceRules.contraceptionGap]);
    });
  });

  group('referral reasons and visit label', () {
    test('two spaces before the visit number, as Spice sends', () {
      expect(
        PncStatus.referredReasons(
          hasHighRisk: true,
          hasGaps: true,
          visitNo: 1,
        ),
        ['High risk mother', 'Gaps in PNC - PNC Visit  1'],
      );
      expect(
        PncStatus.referredReasons(
          hasHighRisk: false,
          hasGaps: false,
          visitNo: 1,
        ),
        ['PNC Visit  1'],
      );
    });

    test('notifier refers on the same risks the payload sends', () async {
      final config = await FormConfig.load(rootBundle);
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['pncMother'],
      )..fieldDefs = config.fields;
      for (final e in calm.entries) {
        if (e.key != 'postpartumDangerSigns') n.updateField(e.key, e.value);
      }
      // Widget ids: "7" is None, "1" is heavy bleeding.
      n.updateField('postpartumDangerSigns', ['7']);
      expect(n.computeReferralForTesting().referred, isFalse);
      expect(n.computeReferralForTesting().reasonsByType['PNC_MOTHER'],
          ['PNC Visit  1']);

      n.updateField('postpartumDangerSigns', ['1']);
      final visit = n.computeReferralForTesting();
      expect(visit.referred, isTrue);
      expect(visit.reasonsByType['PNC_MOTHER'],
          ['High risk mother - PNC Visit  1']);
    });
  });

  group('form layout', () {
    test('Spice codes on every postpartum danger-sign option', () async {
      final config = await FormConfig.load(rootBundle);
      final options = config.fields['postpartumDangerSigns']!.options;
      expect(options.map((o) => o.wireValue), [
        'heavyBleeding',
        'foulSmellingDischarge',
        'severeAbdominalPain',
        'severeHeadacheVisionConvulsions',
        'perinealWoundDischarge',
        'breastPainSwellingFever',
        'none',
        'other',
      ]);
    });

    test('parity and living children: PNC visit 1 with no ANC only',
        () async {
      final config = await FormConfig.load(rootBundle);
      bool visible(String id, {int pnc = 1, int anc = 1}) =>
          FieldVisibilityRules.isFieldVisible(
            field: config.fields[id]!,
            data: CanonicalVisitData(const {}),
            rulesByTargetId: config.visibilityRulesByTargetId,
            formType: 'pncMother',
            pncVisitNumber: pnc,
            ancVisitNumber: anc,
          );
      // No gravida needed (the PW chain would hide parity until ≥ 2).
      expect(visible('parity'), isTrue);
      expect(visible('livingChildren'), isTrue);
      expect(visible('parity', pnc: 2), isFalse);
      expect(visible('livingChildren', anc: 2), isFalse);
    });
  });

  group('summary', () {
    test('referralFacilityType is "-1" without a referral, no site id', () {
      expect(
        VisitSummaryDetails.patchFor(
          assessmentType: 'PNC_MOTHER',
          isReferred: false,
          referralFacilityType: 'uhfwc',
          referredSiteId: '981',
        ),
        {'referralFacilityType': '-1'},
      );
      final referred = VisitSummaryDetails.patchFor(
        assessmentType: 'PNC_MOTHER',
        isReferred: true,
        referralFacilityType: 'uhfwc',
        referredSiteId: '981',
        nextVisitDate: DateTime(2026, 12, 19),
      );
      expect(referred['referralFacilityType'], 'uhfwc');
      expect(referred.containsKey('referredSiteId'), isFalse);
      expect(referred.containsKey('nextVisitDate'), isTrue);
    });

    test('next visit is today + 3 days, even when NABA says tomorrow', () {
      final today = DateTime.now();
      final plus3 = DateTime(today.year, today.month, today.day + 3);
      const types = ['PNC_MOTHER'];
      final items = VisitSummaryDetails.followUpItemsForSummary(
        const [
          NabaFollowUpItem(
            activity: 'Facility visit',
            timeline: 'Tomorrow',
            programme: 'PNC',
          ),
        ],
        isReferred: true,
        assessmentTypes: types,
      );
      expect(items.single.resolvedDate, plus3);
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: const {},
          isReferred: true,
          assessmentTypes: types,
        ),
        plus3,
      );
      final picked = DateTime(2026, 12, 18);
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: const {},
          isReferred: true,
          skSelected: picked,
          assessmentTypes: types,
        ),
        picked,
      );
    });
  });

  group('PR #814 review: boundaries and failure path', () {
    test('Hb 10.0: Moderate Anemia risk beside anemia "Mild", as Spice', () {
      // getNonUrgentReferral is 8..10 inclusive; getAnemiaLevel is < 10.
      final p = pnc({'hemoglobin': 10.0});
      expect(nonUrgent(p), [PncSpiceRules.moderateAnemia]);
      expect((p['pncIllness'] as Map)['anemia'], 'Mild');
      expect((pnc({'hemoglobin': 9.9})['pncIllness'] as Map)['anemia'],
          'Moderate');
    });

    test('fasting sugar 7.0 is high, 6.9 is not', () {
      expect(
        urgent(pnc({'bloodSugar': 'fasting', 'fastingBloodSugar': 7.0})),
        [PncSpiceRules.urgentHighBloodSugar],
      );
      expect(
        pnc({'bloodSugar': 'fasting', 'fastingBloodSugar': 6.9})[
            'motherRisks'],
        isNull,
      );
    });

    test('DM without treatment is urgent; on treatment is not', () {
      expect(
        urgent(pnc({'dmPatient': 'yes', 'onTreatmentDmGdm': 'no'})),
        contains(PncSpiceRules.urgentDmNotOnTreatment),
      );
      expect(
        urgent(pnc({'dmPatient': 'yes', 'onTreatmentDmGdm': 'yes'})),
        isNot(contains(PncSpiceRules.urgentDmNotOnTreatment)),
      );
    });

    test('history: no record sends it, unknown keeps only typed values',
        () {
      Map<String, dynamic> details({
        bool unknown = false,
        Set<String> entered = const {},
      }) =>
          UnifiedPayloadMapper.decompose(
            CanonicalVisitData({
              ...calm,
              'parity': 2,
              'livingChildren': 3,
            }),
            {'pncMother'},
            pncHistoryUnknown: unknown,
            pncHistoryEnteredKeys: entered,
          ).single.details;
      // Read succeeded, no record: none, as Spice `ancVisitNo ?: 0`.
      expect(details()['pregnancyHistory'],
          {'parity': 2, 'livingChildren': 3});
      // Read failed: only what the SK typed on the card.
      expect(
        details(unknown: true, entered: {'livingChildren'})[
            'pregnancyHistory'],
        {'livingChildren': 3},
      );
    });

    test('history unknown on visit 2: card hidden, nothing sent', () {
      final details = UnifiedPayloadMapper.decompose(
        CanonicalVisitData({
          ...calm,
          'pncVisitNumber': 2,
          'parity': 2,
          'livingChildren': 3,
        }),
        {'pncMother'},
        pncHistoryUnknown: true,
        pncHistoryEnteredKeys: const {'parity', 'livingChildren'},
      ).single.details;
      expect(details.containsKey('pregnancyHistory'), isFalse);
    });

    test('PNC + child: the soonest row dates the visit', () {
      // One next-visit date per visit; Step 3 passes the soonest row.
      final today = DateTime.now();
      final child = DateTime(today.year, today.month, today.day + 2);
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: const {},
          isReferred: false,
          firstTimelineDate: child,
          assessmentTypes: const ['PNC_MOTHER', 'CHILDHOOD_VISIT'],
        ),
        child,
      );
    });

    test('next visit adds calendar days', () {
      // 2026-03-29 is a DST change in many zones: still midnight, +3 days.
      expect(
        VisitSummaryDetails.pncMotherNextVisitDate(
          DateTime(2026, 3, 28, 22, 30),
        ),
        DateTime(2026, 3, 31),
      );
    });

    test('ANC count unreadable: pre-filled history is left out', () {
      Map<String, dynamic> details({required bool unknown}) =>
          UnifiedPayloadMapper.decompose(
            CanonicalVisitData({
              ...calm,
              'parity': 2,
              'livingChildren': 2,
            }),
            {'pncMother'},
            pncHistoryUnknown: unknown,
          ).single.details;
      // Unknown is not "no ANC visits": nothing pre-filled is sent.
      expect(details(unknown: true).containsKey('pregnancyHistory'), isFalse);
      expect(details(unknown: false)['pregnancyHistory'],
          {'parity': 2, 'livingChildren': 2});
    });

    test('untagged rows keep their date beside another dated programme',
        () {
      final today = DateTime.now();
      final plus3 = DateTime(today.year, today.month, today.day + 3);
      const rows = [
        NabaFollowUpItem(
          activity: 'PNC check',
          timeline: '7 days',
          programme: 'PNC',
        ),
        NabaFollowUpItem(activity: 'Weigh the baby', timeline: '2 days'),
      ];
      final withChild = VisitSummaryDetails.followUpItemsForSummary(
        rows,
        assessmentTypes: const ['PNC_MOTHER', 'CHILDHOOD_VISIT'],
      );
      expect(withChild[0].resolvedDate, plus3);
      expect(withChild[1].resolvedDate, isNull);

      // PNC (with its outcome) only: untagged rows are PNC's.
      final pncOnly = VisitSummaryDetails.followUpItemsForSummary(
        rows,
        assessmentTypes: const ['PREGNANCYOUTCOME', 'PNC_MOTHER'],
      );
      expect(pncOnly.every((r) => r.resolvedDate == plus3), isTrue);
    });
  });

  group('PNC wire formats, as UHIS sends them', () {
    test('tablets consumed go out as text, as Spice phone fields do', () {
      for (final v in [2, 2.0, '2']) {
        final m = maternal({
          'ifaTabletsConsumed': v,
          'calciumTabletsConsumed': v,
        });
        expect(m['ifaTabletsConsumed'], '2', reason: '$v');
        expect(m['calciumTabletsConsumed'], '2', reason: '$v');
      }
    });

    test('a tablet gap is still found from the text count', () {
      final p = pnc({'ifaTabletsConsumed': 0, 'daysSinceDelivery': 2});
      expect(
        (p['pncGaps'] as List?)?.join(),
        contains('IFA'),
      );
    });

    test('no bgTakenOn: Spice sends it for NCD only', () {
      final m = maternal({'bloodSugar': 'random', 'randomBloodSugar': 6.0});
      expect(m['randomBloodSugar'], 6.0);
      expect(m.containsKey('bgTakenOn'), isFalse);
    });
  });
}
