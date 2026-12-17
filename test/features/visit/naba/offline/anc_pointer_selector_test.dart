import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/clinical/anc_conditions.dart';
import 'package:uhis_next/core/clinical/guidelines/guideline_models.dart';
import 'package:uhis_next/core/clinical/referral_evaluator.dart';
import 'package:uhis_next/features/visit/models/anc_assessment.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_offline_contract.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_pointer_selector.dart';
import 'package:uhis_next/features/visit/naba/offline/programme_pointer_selector.dart';

/// Table-driven tests for spec §8 (rules A-K) against the vendored golden
/// ANC pack (fake-free guideline content, no patient data).
void main() {
  final golden =
      jsonDecode(
            File(
              'test/fixtures/naba/offline_golden_v1.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final pack = GuidelinePack.fromJson({
    ...(golden['pack'] as Map<String, dynamic>),
    'scopes': golden['scopes'],
  });
  const selector = AncPointerSelector();

  NabaRequest req({
    int? weeks = 20,
    List<String> programmes = const ['ANC'],
    List<String> reasons = const [],
    Map<String, dynamic> inputs = const {},
    int? age,
    List<NabaReferralAssessment> extra = const [],
    NabaVitalSnapshot? vitals,
  }) => NabaRequest(
    requestId: 'r',
    patientId: 'p',
    gestationalWeeks: weeks,
    activeProgrammes: programmes,
    referredReasons: reasons,
    ageYears: age,
    currentVitals: vitals,
    assessments: [
      if (programmes.contains('ANC'))
        NabaReferralAssessment(assessmentType: 'ANC', referralInputs: inputs),
      ...extra,
    ],
  );

  PointerSelection run(NabaRequest r, {GuidelinePack? with_}) =>
      selector.select(r, with_ ?? pack);

  List<String> ids(String suffixes) => [
    for (final s in suffixes.split(' ')) 'ANC-$s',
  ];

  List<String> checklistFor(int weeks) =>
      (golden['checklistIds'] as Map<String, dynamic>)['$weeks'].cast<String>();

  group('A. trimester checklist', () {
    for (var w = 1; w <= 45; w++) {
      test('week $w matches the golden checklist', () {
        final s = run(req(weeks: w));
        expect(s.checklist, checklistFor(w));
        expect(s.counselling, containsAll(checklistFor(w)));
        expect(s.gestationalWeeks, w);
      });
    }

    test('week 35+ has 21 items', () {
      expect(run(req(weeks: 36)).checklist, hasLength(21));
    });

    test('T1, T2 and T3 differ as the counselling sheet says', () {
      expect(
        run(req(weeks: 8)).checklist,
        ids('2.5 5.1 5.3 5.4 5.6 5.7 6.1 6.2'),
      );
      expect(
        run(req(weeks: 20)).checklist,
        ids('2.7 5.3 5.4 5.6 5.8 5.9 6.1 6.2'),
      );
      expect(
        run(req(weeks: 30)).checklist,
        ids('2.5 2.6 5.3 5.5 5.6 5.9 6.1 6.2'),
      );
    });
  });

  group('B. stage unknown', () {
    test('no checklist; the untagged default set', () {
      final s = run(req(weeks: null));
      expect(s.checklist, isEmpty);
      expect(s.dangerSigns, ids('7.1 7.3 7.4 7.7 7.9'));
      expect(s.counselling, ids('8.1 8.2 8.3 8.4 8.5'));
      expect(s.gestationalWeeks, isNull);
    });

    test('week 0 or negative counts as unknown', () {
      expect(run(req(weeks: 0)).checklist, isEmpty);
      expect(run(req(weeks: 0)).dangerSigns, ids('7.1 7.3 7.4 7.7 7.9'));
    });
  });

  group('C. programme resolution and registration-only', () {
    test('PWPROFILE only: scope from the pack, no checklist', () {
      final s = run(
        req(
          programmes: const ['PWPROFILE'],
          extra: const [
            NabaReferralAssessment(
              assessmentType: 'PWPROFILE',
              referralInputs: {},
            ),
          ],
        ),
      );
      expect(s.checklist, isEmpty);
      expect(s.counselling, ids('3.3 3.5 3.6'));
      expect(s.dangerSigns, isEmpty);
      expect(s.missingIds, isEmpty);
    });

    test('PWPROFILE spelled pw_profile resolves the same', () {
      final s = run(req(programmes: const ['pw_profile']));
      expect(s.counselling, ids('3.3 3.5 3.6'));
    });

    test('ANC plus PWPROFILE gets the whole pack', () {
      final s = run(req(programmes: const ['PWPROFILE', 'ANC']));
      expect(s.checklist, isNotEmpty);
    });

    test('out-of-scope ids are dropped silently, not reported missing', () {
      final s = run(
        req(
          programmes: const ['PWPROFILE'],
          reasons: const [AncConditions.dangerSigns],
        ),
      );
      expect(s.dangerSigns, isEmpty);
      expect(s.missingIds, isEmpty);
    });

    test('a visit with no ANC programme selects nothing', () {
      final s = run(req(programmes: const ['NCD']));
      expect(s.checklist, isEmpty);
      expect(s.counselling, isEmpty);
      expect(s.actions, isEmpty);
    });
  });

  group('D. danger signs', () {
    Map<String, dynamic> signs(List<String> names, {String field = '13To27'}) =>
        {'dangerSignsExperienced$field': names};

    final cases = <String, (Map<String, dynamic>, List<String>)>{
      'vaginal bleeding': (signs(['Vaginal bleeding']), ids('7.1 7.9')),
      'convulsions': (
        signs(['Fits/Convulsions'], field: '28To40'),
        ids('7.4 7.9'),
      ),
      'headache 12w': (
        signs([
          'Severe headaches/blurred vision/sudden swelling of face/ hands',
        ], field: '12'),
        ids('7.3 7.9'),
      ),
      'headache 13-27 (double space)': (
        signs([
          'Persistent headache or visual disturbances/  swelling of face/ hands',
        ]),
        ids('7.3 7.9'),
      ),
      'headache 28-40': (
        signs([
          'Severe headaches/ visual disturbances/ epigastric pain/ sudden swelling of face or hands',
        ], field: '28To40'),
        ids('7.3 7.9'),
      ),
      'fever cites 7.9 only (decision 2)': (
        signs(['High fever/ Pain or burining while urinating']),
        ids('7.9'),
      ),
      'fever 28-40': (
        signs(['Fever/ Foul semlling vaginal discharge'], field: '28To40'),
        ids('7.9'),
      ),
      'reduced fetal movement': (
        signs(['Reduced fetal movements']),
        ids('5.9 7.9'),
      ),
      'decreased fetal movement 28-40': (
        signs(['Decreased or absent fetal movements'], field: '28To40'),
        ids('5.9 7.9'),
      ),
      'abdominal pain: uncited, 7.9 only': (
        signs(['Severe abdominal pain'], field: '12'),
        ids('7.9'),
      ),
      'leaking fluid: 7.9 only': (
        signs(['Leaking of fluid from vagina']),
        ids('7.9'),
      ),
      'vomiting: 7.9 only': (
        signs(['Severe vomiting'], field: '12'),
        ids('7.9'),
      ),
      'breathing: 7.9 only': (
        signs(['Shortness of breath/dizziness'], field: '12'),
        ids('7.9'),
      ),
      'unknown value: 7.9 only': (signs(['Something new']), ids('7.9')),
      'Other counts as a real sign': (signs(['Other']), ids('7.9')),
      'several signs, document order': (
        signs(['Fits/Convulsions', 'Vaginal bleeding'], field: '28To40'),
        ids('7.1 7.4 7.9'),
      ),
    };
    cases.forEach((name, c) {
      test(name, () {
        final s = run(req(inputs: c.$1));
        expect(s.dangerSigns, c.$2);
        expect(s.referralGuidelineId, 'ANC-7.9');
        expect(s.actions.first.urgency, ActionUrgency.now);
        expect(s.actions.first.trigger, AncActionTriggers.dangerSigns);
        expect(s.actions.first.pointerIds, c.$2);
        expect(s.missingIds, isEmpty);
      });
    });

    group('signs that map to no pointer are reported by name', () {
      List<String> unmatched(List<String> ticked, {String field = '13To27'}) =>
          run(
            req(inputs: {'dangerSignsExperienced$field': ticked}),
          ).unmatchedDangerSigns;

      test('in the order ticked, once each', () {
        expect(
          unmatched([
            'Severe abdominal pain',
            'Vaginal bleeding',
            'Leaking of fluid from vagina',
            'Severe abdominal pain',
          ]),
          ['Severe abdominal pain', 'Leaking of fluid from vagina'],
        );
      });

      test('pointer-backed signs, Other, None and unknown values are not', () {
        expect(
          unmatched([
            'Vaginal bleeding',
            'Fits/Convulsions',
            'Other',
            'None',
            'Something new',
          ]),
          isEmpty,
        );
      });

      test('names match as the mapping does (case, spacing)', () {
        expect(unmatched(['  severe   ABDOMINAL pain']), [
          '  severe   ABDOMINAL pain'.trim(),
        ]);
      });

      test('none when no sign was ticked', () {
        expect(run(req()).unmatchedDangerSigns, isEmpty);
        expect(
          run(
            req(reasons: const [AncConditions.dangerSigns]),
          ).unmatchedDangerSigns,
          isEmpty,
        );
      });
    });

    test('a non-list field and a null item are ignored, not thrown', () {
      final s = run(
        req(
          inputs: {
            'dangerSignsExperienced12': 'Vaginal bleeding',
            'dangerSignsExperienced13To27': ['Vaginal bleeding', null],
            'dangerSignsExperienced28To40': 5,
          },
        ),
      );
      expect(s.dangerSigns, ids('7.1 7.9'));

      final none = run(
        req(
          inputs: {
            'dangerSignsExperienced12': 'Vaginal bleeding',
            'dangerSignsExperienced13To27': [null],
          },
        ),
      );
      expect(none.actions, isEmpty);
    });

    test('legacy ids 6 / 7 and None mean no danger sign', () {
      for (final inputs in <Map<String, dynamic>>[
        signs(['6'], field: '12'),
        signs(['7']),
        signs(['7'], field: '28To40'),
        signs(['None']),
        signs([]),
      ]) {
        final s = run(req(inputs: inputs));
        expect(s.referralGuidelineId, isNull, reason: '$inputs');
        expect(s.actions, isEmpty, reason: '$inputs');
      }
    });

    test('"6" is a real value outside the <=12w field', () {
      expect(run(req(inputs: signs(['6']))).dangerSigns, ids('7.9'));
    });

    test('the reason alone gives 7.9', () {
      final s = run(req(reasons: const [AncConditions.dangerSigns]));
      expect(s.dangerSigns, ids('7.9'));
      expect(s.referralGuidelineId, 'ANC-7.9');
    });
  });

  group('E. high BP / pre-eclampsia', () {
    for (final reason in [
      AncConditions.highBloodPressure,
      AncConditions.suspectedPreEclampsia,
      AncConditions.risingBpTrend,
    ]) {
      test('reason "$reason"', () {
        final s = run(req(reasons: [reason]));
        expect(s.dangerSigns, containsAll(ids('4.3 7.3 7.9')));
        expect(s.actions.single.pointerIds, ids('4.3 7.3 7.9'));
      });
    }

    test('pre-eclampsia is Now, plain high BP is Today', () {
      expect(
        run(
          req(reasons: const [AncConditions.suspectedPreEclampsia]),
        ).actions.single.urgency,
        ActionUrgency.now,
      );
      expect(
        run(
          req(reasons: const [AncConditions.highBloodPressure]),
        ).actions.single.urgency,
        ActionUrgency.today,
      );
    });

    test('BP 140/90 in referralInputs triggers without a reason', () {
      final s = run(
        req(
          inputs: {'bloodPressureSystolic': 142, 'bloodPressureDiastolic': 80},
        ),
      );
      expect(s.actions.single.trigger, AncActionTriggers.highBloodPressure);
      final d = run(
        req(
          inputs: {'bloodPressureSystolic': 120, 'bloodPressureDiastolic': 90},
        ),
      );
      expect(d.actions, hasLength(1));
    });

    test('BP below 140/90 does not', () {
      final s = run(
        req(
          inputs: {'bloodPressureSystolic': 139, 'bloodPressureDiastolic': 89},
        ),
      );
      expect(s.actions, isEmpty);
    });

    test('BP falls back to currentVitals', () {
      final s = run(
        req(
          vitals: const NabaVitalSnapshot(
            bloodPressureSystolic: 150,
            bloodPressureDiastolic: 95,
          ),
        ),
      );
      expect(s.actions.single.trigger, AncActionTriggers.highBloodPressure);
    });
  });

  group('F. anaemia', () {
    test('severe: counselling plus high-risk ids, Now', () {
      final s = run(req(reasons: const [AncConditions.severeAnaemia]));
      expect(s.counselling, containsAll(ids('5.2 5.3 6.3')));
      final a = s.actions.single;
      expect(a.urgency, ActionUrgency.now);
      expect(a.pointerIds, ids('3.5 3.6 5.2 5.3 6.3'));
      expect(s.referralGuidelineId, 'ANC-3.6');
    });

    for (final reason in [
      AncConditions.moderateAnaemia,
      AncConditions.mildAnaemia,
    ]) {
      test('$reason: Today, no high-risk ids', () {
        final s = run(req(reasons: [reason]));
        expect(s.counselling, containsAll(ids('5.2 5.3 6.3')));
        expect(s.actions.single.urgency, ActionUrgency.today);
        expect(s.actions.single.pointerIds, ids('5.2 5.3 6.3'));
        expect(s.referralGuidelineId, isNull);
      });
    }
  });

  group('G. high-risk characteristics (decision 4: pack thresholds only)', () {
    test('age under 18 cites 3.5/3.6', () {
      final s = run(req(reasons: const [AncConditions.highRiskAge], age: 17));
      expect(s.actions.single.pointerIds, ids('3.5 3.6'));
      expect(s.referralGuidelineId, 'ANC-3.6');
    });

    test('age 35 cites (pack: 35 or above)', () {
      expect(
        run(req(reasons: const [AncConditions.highRiskAge], age: 35)).actions,
        hasLength(1),
      );
    });

    test('age 30 does not meet the pack threshold: reason stands uncited', () {
      final s = run(req(reasons: const [AncConditions.highRiskAge], age: 30));
      expect(s.actions, isEmpty);
    });

    test('age unknown: not cited', () {
      expect(
        run(req(reasons: const [AncConditions.highRiskAge])).actions,
        isEmpty,
      );
    });

    test('height under 145 cites; absent height does not', () {
      expect(
        run(
          req(
            reasons: const [AncConditions.lowHeight],
            inputs: {'height': 140},
          ),
        ).actions,
        hasLength(1),
      );
      expect(
        run(req(reasons: const [AncConditions.lowHeight])).actions,
        isEmpty,
      );
    });

    test(
      'weight under 40 cites; 40-44 meets the app rule but not the pack',
      () {
        expect(
          run(
            req(
              reasons: const [AncConditions.lowWeight],
              inputs: {'weight': 39},
            ),
          ).actions,
          hasLength(1),
        );
        expect(
          run(
            req(
              reasons: const [AncConditions.lowWeight],
              inputs: {'weight': 42},
            ),
          ).actions,
          isEmpty,
        );
      },
    );

    test('weight falls back to currentVitals', () {
      expect(
        run(
          req(
            reasons: const [AncConditions.lowWeight],
            vitals: const NabaVitalSnapshot(weight: 38),
          ),
        ).actions,
        hasLength(1),
      );
    });

    test('high parity cannot be verified offline: uncited', () {
      expect(
        run(req(reasons: const [AncConditions.highParity])).actions,
        isEmpty,
      );
    });

    test('H/O convulsions (eclampsia) and H/O severe anaemia cite', () {
      for (final r in [
        AncConditions.historyConvulsions,
        AncConditions.historySevereAnaemia,
      ]) {
        expect(
          run(req(reasons: [r])).actions.single.pointerIds,
          ids('3.5 3.6'),
        );
      }
    });

    test('H/O PPH and H/O GDM are not in the pack list: uncited', () {
      for (final r in [AncConditions.historyPph, AncConditions.historyGdm]) {
        expect(run(req(reasons: [r])).actions, isEmpty);
      }
    });

    test('a danger sign keeps 7.9 as the referral guideline', () {
      final s = run(
        req(
          reasons: const [AncConditions.dangerSigns, AncConditions.highRiskAge],
          age: 17,
        ),
      );
      expect(s.referralGuidelineId, 'ANC-7.9');
    });
  });

  group('H. fetal growth', () {
    test('fundal height -> 4.5, weight gain -> 4.4', () {
      expect(
        run(
          req(reasons: const [AncConditions.abnormalFundalHeight]),
        ).counselling,
        contains('ANC-4.5'),
      );
      expect(
        run(req(reasons: const [AncConditions.abnormalWeightGain])).counselling,
        contains('ANC-4.4'),
      );
    });
  });

  group('I. care gaps', () {
    Map<String, dynamic> g(Map<String, dynamic> m) => m;

    test('TT incomplete after 20 weeks -> 5.8 (T2 visit), This week', () {
      final s = run(req(weeks: 24, inputs: g({'ttTdCompleted': 'no'})));
      final a = s.actions.singleWhere(
        (a) => a.trigger == AncActionTriggers.ttVaccination,
      );
      expect(a.pointerIds, ['ANC-5.8']);
      expect(a.urgency, ActionUrgency.thisWeek);
    });

    test('TT gap at week 30: 5.8 is T2-only, so the action stands uncited', () {
      final s = run(req(weeks: 30, inputs: g({'ttTdCompleted': 'no'})));
      final a = s.actions.singleWhere(
        (a) => a.trigger == AncActionTriggers.ttVaccination,
      );
      expect(a.pointerIds, isEmpty);
      expect(a.urgency, ActionUrgency.thisWeek);
      expect(
        s.missingIds,
        isEmpty,
        reason: '5.8 exists, it is just out of stage',
      );
    });

    test('TT complete or under 20 weeks: no gap', () {
      expect(
        run(req(weeks: 24, inputs: g({'ttTdCompleted': 'yes'}))).actions,
        isEmpty,
      );
      expect(
        run(req(weeks: 18, inputs: g({'ttTdCompleted': 'no'}))).actions,
        isEmpty,
      );
    });

    test('USG and doctor ANC not done after 36 weeks -> 2.6', () {
      final s = run(
        req(
          weeks: 38,
          inputs: g({'ultrasound': 'notDone', 'ancFromMedicalDoctor': 'no'}),
        ),
      );
      expect(
        s.actions
            .where((a) => a.pointerIds.contains('ANC-2.6'))
            .map((a) => a.trigger),
        [AncActionTriggers.ultrasound, AncActionTriggers.doctorAnc],
      );
    });

    test('no ANC visit number: no "fewer than 3 ANCs" advice', () {
      // Like the tablet counts: advice needs a recorded low count.
      final s = run(req(weeks: 37, inputs: g(const {})));
      expect(
        s.actions.any((a) => a.trigger == AncActionTriggers.fewAncVisits),
        isFalse,
      );
    });

    test('fewer than 3 ANC visits by 36 weeks -> 2.5', () {
      final s = run(req(weeks: 37, inputs: g({'ancVisitNumber': 2})));
      expect(
        s.actions
            .singleWhere((a) => a.trigger == AncActionTriggers.fewAncVisits)
            .pointerIds,
        ['ANC-2.5'],
      );
      final str = run(req(weeks: 37, inputs: g({'ancVisitNumber': '2'})));
      expect(
        str.actions.any((a) => a.trigger == AncActionTriggers.fewAncVisits),
        isTrue,
      );
    });

    test('IFA / calcium under 30 -> 5.2, 5.3 counselling', () {
      final s = run(req(inputs: g({'ifaTotalConsumed': 10})));
      expect(s.counselling, containsAll(ids('5.2 5.3')));
      final c = run(req(inputs: g({'calciumTotalConsumed': 29})));
      expect(c.counselling, containsAll(ids('5.2 5.3')));
      final ok = run(req(weeks: null, inputs: g({'ifaTotalConsumed': 30})));
      expect(ok.counselling, ids('8.1 8.2 8.3 8.4 8.5'));
    });

    test('facility not identified -> 8.2; home delivery -> 8.1, 8.2, 8.5', () {
      final n = run(
        req(inputs: g({'facilityIdentifiedForDelivery': 'notIdentified'})),
      );
      expect(n.actions.single.pointerIds, ['ANC-8.2']);
      final h = run(
        req(inputs: g({'facilityIdentifiedForDelivery': 'homeDelivery'})),
      );
      expect(h.actions.single.pointerIds, ids('8.1 8.2 8.5'));
      expect(h.actions.single.urgency, ActionUrgency.thisWeek);
    });
  });

  group('J. reasons with no pointer', () {
    for (final r in [
      AncConditions.suspectedDiabetes,
      AncConditions.mildFever,
      AncConditions.highFever,
      AncConditions.abnormalPulse,
      AncConditions.urinaryBilirubin,
    ]) {
      test('$r adds nothing', () {
        final base = run(req());
        final s = run(req(reasons: [r]));
        expect(s.actions, isEmpty);
        expect(s.dangerSigns, base.dangerSigns);
        expect(s.counselling, base.counselling);
      });
    }
  });

  group('K. measurements are not pointers', () {
    test('vitals and labs add no ids', () {
      final base = run(req());
      final s = run(
        req(vitals: const NabaVitalSnapshot(heartRate: 80, weight: 60)),
      );
      expect(s.counselling, base.counselling);
      expect(s.actions, isEmpty);
    });
  });

  group('ordering and de-duplication', () {
    test('lists are in document order without duplicates', () {
      final s = run(
        req(
          weeks: 24,
          reasons: const [
            AncConditions.severeAnaemia,
            AncConditions.abnormalWeightGain,
            AncConditions.abnormalFundalHeight,
          ],
          inputs: {'ifaTotalConsumed': 1},
        ),
      );
      final order = {
        for (var i = 0; i < pack.pointers.length; i++) pack.pointers[i].id: i,
      };
      for (final list in [s.counselling, s.dangerSigns, s.checklist]) {
        expect(list.toSet(), hasLength(list.length));
        final idx = [for (final id in list) order[id]!];
        expect([...idx]..sort(), idx);
      }
    });

    test('actions run Now, Today, This week', () {
      final s = run(
        req(
          weeks: 24,
          reasons: const [
            AncConditions.moderateAnaemia,
            AncConditions.dangerSigns,
          ],
          inputs: {
            'ttTdCompleted': 'no',
            'facilityIdentifiedForDelivery': 'homeDelivery',
          },
        ),
      );
      expect(s.actions.map((a) => a.urgency).toList(), [
        ActionUrgency.now,
        ActionUrgency.today,
        ActionUrgency.thisWeek,
        ActionUrgency.thisWeek,
      ]);
    });
  });

  group('uncited actions', () {
    test('a finding outside the visit pack keeps its action, uncited', () {
      final s = run(
        req(
          programmes: const ['PWPROFILE'],
          reasons: const [AncConditions.dangerSigns],
        ),
      );
      final a = s.actions.single;
      expect(a.trigger, AncActionTriggers.dangerSigns);
      expect(a.urgency, ActionUrgency.now);
      expect(a.pointerIds, isEmpty);
      expect(s.missingIds, isEmpty);
    });

    test('uncited actions still sort by urgency', () {
      final s = run(
        req(
          weeks: 30,
          reasons: const [AncConditions.dangerSigns],
          inputs: {'ttTdCompleted': 'no'},
          programmes: const ['ANC'],
        ),
      );
      expect(s.actions.first.urgency, ActionUrgency.now);
      expect(s.actions.last.trigger, AncActionTriggers.ttVaccination);
    });
  });

  group('missing ids', () {
    test('an id absent from the pack is dropped and returned, not logged', () {
      final trimmed = GuidelinePack(
        programme: pack.programme,
        packVersion: pack.packVersion,
        packHash: pack.packHash,
        source: pack.source,
        pointers: [
          for (final p in pack.pointers)
            if (p.id != 'ANC-7.9') p,
        ],
        scopes: pack.scopes,
      );
      final s = run(
        req(reasons: const [AncConditions.dangerSigns]),
        with_: trimmed,
      );
      expect(s.missingIds, {'ANC-7.9'});
      expect(s.actions.single.pointerIds, isEmpty);
      expect(s.dangerSigns, isEmpty);
      expect(s.referralGuidelineId, isNull);
    });
  });

  group('every emitted id exists in the golden pack', () {
    test('across a battery covering every rule', () {
      final all = {for (final p in pack.pointers) p.id};
      final requests = <NabaRequest>[
        for (var w = 0; w <= 45; w++) req(weeks: w == 0 ? null : w),
        req(
          weeks: 24,
          reasons: [
            AncConditions.dangerSigns,
            AncConditions.suspectedPreEclampsia,
            AncConditions.highBloodPressure,
            AncConditions.risingBpTrend,
            AncConditions.severeAnaemia,
            AncConditions.moderateAnaemia,
            AncConditions.mildAnaemia,
            AncConditions.highRiskAge,
            AncConditions.lowHeight,
            AncConditions.lowWeight,
            AncConditions.historyConvulsions,
            AncConditions.historySevereAnaemia,
            AncConditions.abnormalFundalHeight,
            AncConditions.abnormalWeightGain,
          ],
          age: 17,
          inputs: {
            'height': 100,
            'weight': 30,
            'ttTdCompleted': 'no',
            'ultrasound': 'notDone',
            'ancFromMedicalDoctor': 'no',
            'ancVisitNumber': 1,
            'ifaTotalConsumed': 1,
            'calciumTotalConsumed': 1,
            'facilityIdentifiedForDelivery': 'homeDelivery',
            'dangerSignsExperienced13To27': [
              'Vaginal bleeding',
              'Fits/Convulsions',
              'Reduced fetal movements',
            ],
          },
        ),
        req(
          weeks: 38,
          inputs: {
            'ttTdCompleted': 'no',
            'ultrasound': 'notDone',
            'ancFromMedicalDoctor': 'no',
            'ancVisitNumber': 1,
            'facilityIdentifiedForDelivery': 'notIdentified',
          },
        ),
        req(programmes: const ['PWPROFILE']),
      ];
      for (final r in requests) {
        final s = run(r);
        expect(s.missingIds, isEmpty);
        final emitted = {
          ...s.checklist,
          ...s.counselling,
          ...s.dangerSigns,
          for (final a in s.actions) ...a.pointerIds,
          ?s.referralGuidelineId,
        };
        expect(
          all.containsAll(emitted),
          isTrue,
          reason: '${emitted.difference(all)}',
        );
      }
    });

    test('danger-sign options and the mapping agree both ways', () {
      final lib = jsonDecode(
        File('assets/forms/field_library.json').readAsStringSync(),
      );
      final names = <String>{};
      void walk(Object? o) {
        if (o is Map) {
          final id = o['id'];
          if (id is String && id.startsWith('dangerSignsExperienced')) {
            for (final opt in (o['optionsList'] as List)) {
              names.add(
                AncPointerSelector.normaliseOption(
                  (opt as Map)['name'] as String,
                ),
              );
            }
          }
          o.values.forEach(walk);
        } else if (o is List) {
          o.forEach(walk);
        }
      }

      walk(lib);
      final mapped = {
        for (final n in AncPointerSelector.mappedDangerSignOptions)
          AncPointerSelector.normaliseOption(n),
      };
      expect(names, isNotEmpty);
      // Every mapping key is a real option ...
      expect(
        names.containsAll(mapped),
        isTrue,
        reason: '${mapped.difference(names)}',
      );
      // ... and every real option is mapped (uncited signs map to []) or "None".
      expect(
        names.difference(mapped).difference({'none'}),
        isEmpty,
        reason: 'unmapped danger-sign options',
      );
    });
  });

  group('real AncReferralEvaluator output feeds the selector', () {
    List<String> reasons(AncReferralResult r) => [
      ...r.emergencyConditions,
      ...r.nonEmergencyConditions,
    ];

    test('pre-eclampsia from BP 150/95 and oedema', () {
      final r = AncReferralEvaluator.evaluate(
        const AncAssessment(
          medicalHistoryPhysicalExamination: MedicalHistoryPhysicalExamination(
            bloodPressureSystolic: 150,
            bloodPressureDiastolic: 95,
            oedema: 'present',
          ),
        ),
      );
      expect(
        r.emergencyConditions,
        contains(AncConditions.suspectedPreEclampsia),
      );

      final s = run(req(reasons: reasons(r)));

      expect(s.actions.single.trigger, AncActionTriggers.highBloodPressure);
      expect(s.actions.single.urgency, ActionUrgency.now);
      expect(s.dangerSigns, containsAll(ids('4.3 7.3 7.9')));
    });

    test('severe anaemia from Hb 6', () {
      final r = AncReferralEvaluator.evaluate(
        const AncAssessment(
          pointOfCareInvestigations: PointOfCareInvestigations(hemoglobin: 6),
        ),
      );

      final s = run(req(reasons: reasons(r)));

      expect(s.actions.single.trigger, AncActionTriggers.anaemia);
      expect(s.actions.single.pointerIds, ids('3.5 3.6 5.2 5.3 6.3'));
    });

    test('danger signs, plus an abnormal pulse that adds no pointer', () {
      final r = AncReferralEvaluator.evaluate(
        const AncAssessment(
          dangerSignsRiskIdentification: DangerSignsRiskIdentification(
            dangerSignsExperienced13To27: ['Vaginal bleeding'],
          ),
        ),
        pulseBpm: 120,
      );
      expect(
        r.emergencyConditions,
        containsAll([AncConditions.dangerSigns, AncConditions.abnormalPulse]),
      );

      final s = run(
        req(
          reasons: reasons(r),
          inputs: {
            'dangerSignsExperienced13To27': ['Vaginal bleeding'],
          },
        ),
      );

      expect(s.dangerSigns, ids('7.1 7.9'));
      expect(s.referralGuidelineId, 'ANC-7.9');
    });

    test('high-risk age, short spacing and rising BP', () {
      final r = AncReferralEvaluator.evaluate(
        const AncAssessment(),
        patientAgeYears: 17,
        yearsFromLastBirth: 1,
        risingBpTrend: true,
        historyOfConvulsions: true,
      );

      final s = run(req(reasons: reasons(r), age: 17));

      expect(
        s.actions.map((a) => a.trigger),
        containsAll([
          AncActionTriggers.highBloodPressure,
          AncActionTriggers.highRisk,
        ]),
      );
      expect(
        s.actions
            .firstWhere((a) => a.trigger == AncActionTriggers.highRisk)
            .pointerIds,
        ids('3.5 3.6'),
      );
    });

    test('care gaps from evaluateGaps agree with the selector', () {
      final gaps = AncReferralEvaluator.evaluateGaps(
        gestationalAgeWeeks: 24,
        ttTdCompleted: 'no',
        ifaTotalConsumed: 5,
        facilityIdentifiedForDelivery: 'homeDelivery',
      );
      expect(gaps.gaps, contains(AncConditions.gapTtIncomplete));
      expect(gaps.gaps, contains(AncConditions.gapPlannedHomeDelivery));

      final s = run(
        req(
          weeks: 24,
          inputs: {
            'ttTdCompleted': 'no',
            'ifaTotalConsumed': 5,
            'facilityIdentifiedForDelivery': 'homeDelivery',
          },
        ),
      );

      expect(
        s.actions.map((a) => a.trigger),
        containsAll([
          AncActionTriggers.ttVaccination,
          AncActionTriggers.homeDelivery,
        ]),
      );
      expect(s.counselling, containsAll(ids('5.2 5.3')));
    });
  });

  group('contract tie', () {
    test('every cited id is a contract id, across many requests', () {
      final requests = <NabaRequest>[
        for (var w = 0; w <= 45; w += 3) req(weeks: w),
        req(weeks: null),
        for (final option in AncPointerSelector.mappedDangerSignOptions)
          req(
            reasons: const [AncConditions.dangerSigns],
            inputs: {
              'dangerSignsExperienced13To27': [option],
              'dangerSignsExperienced28To40': [option],
              'dangerSignsExperienced12': [option],
            },
          ),
        req(reasons: const [AncConditions.suspectedPreEclampsia]),
        req(reasons: const [AncConditions.highBloodPressure]),
        req(
          inputs: {'bloodPressureSystolic': 150, 'bloodPressureDiastolic': 95},
        ),
        req(reasons: const [AncConditions.severeAnaemia]),
        req(reasons: const [AncConditions.mildAnaemia]),
        req(
          age: 16,
          reasons: const [
            AncConditions.highRiskAge,
            AncConditions.lowHeight,
            AncConditions.lowWeight,
            AncConditions.historyConvulsions,
            AncConditions.historySevereAnaemia,
          ],
          inputs: {'height': 140, 'weight': 35},
        ),
        req(
          reasons: const [
            AncConditions.abnormalFundalHeight,
            AncConditions.abnormalWeightGain,
          ],
        ),
        for (final w in [20, 26, 38])
          req(
            weeks: w,
            inputs: {
              'ttTdCompleted': 'no',
              'ultrasound': 'no',
              'ancFromMedicalDoctor': 'no',
              'ifaTotalConsumed': 5,
              'calciumTotalConsumed': 5,
              'facilityIdentifiedForDelivery': 'homeDelivery',
              'ancVisitNumber': 1,
            },
          ),
      ];
      for (final r in requests) {
        final s = run(r);
        final cited = <String>{
          ...s.counselling,
          ...s.dangerSigns,
          for (final a in s.actions) ...a.pointerIds,
          ?s.referralGuidelineId,
        };
        final allowed = {
          ...AncOfflineContract.sectionById.keys,
          ...s.checklist,
        };
        expect(allowed.containsAll(cited), isTrue, reason: '$cited');
        expect(s.missingIds, isEmpty);
      }
    });
  });
}
