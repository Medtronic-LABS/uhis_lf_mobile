import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/clinical/anc_conditions.dart';
import 'package:uhis_next/core/clinical/anc_spice_labels.dart';
import 'package:uhis_next/core/clinical/briefing_rules/anc_briefing_rules.dart';
import 'package:uhis_next/core/clinical/referral_evaluator.dart';
import 'package:uhis_next/core/i18n/app_date_format.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/core/risk/cataract_status.dart';
import 'package:uhis_next/core/risk/ncd_status.dart';
import 'package:uhis_next/core/risk/anc_status.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/form_config.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';
import 'package:uhis_next/features/visit/forms/unified_section_rules.dart';
import 'package:uhis_next/features/visit/models/anc_assessment.dart';

import '../../../helpers/fake_form_deps.dart';

/// ANC against UHIS Spice's rmnch_anc_visit.json, ANCAssessmentEvaluator,
/// ANCReferralEnum, AssessmentRMNCHFragment (summary, danger signs) and
/// AssessmentStatusGenerator (LEAP-287).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await AppDateFormat.ensureInitialised();
  });

  Map<String, dynamic> summary(
    Map<String, dynamic> values, {
    DateTime? dob,
  }) {
    final details = UnifiedPayloadMapper.decompose(
      CanonicalVisitData({
        'gestationalAge': 30,
        'visitNo': 2,
        'ttTdCompleted': 'yes',
        'ifaTotalConsumed': '30',
        'calciumTotalConsumed': '30',
        ...values,
      }),
      {'anc'},
      memberDateOfBirth: dob,
    ).single.details;
    return (details['summary'] as Map?)?.cast<String, dynamic>() ?? {};
  }

  List<String> urgent(Map<String, dynamic> s) =>
      ((s['highRiskPregnantWoman'] as Map?)?['URGENT'] as List?)
          ?.cast<String>() ??
      const [];
  List<String> nonUrgent(Map<String, dynamic> s) =>
      ((s['highRiskPregnantWoman'] as Map?)?['NON_URGENT'] as List?)
          ?.cast<String>() ??
      const [];

  group('danger signs', () {
    test('each sign is its own URGENT entry, as Spice lists them', () {
      final s = summary({
        'dangerSignsExperienced28To40': ['fits', 'vaginalBleeding'],
      });
      expect(urgent(s), [
        'Fits/Convulsions:: খিঁচুনি',
        'Vaginal bleeding::মাসিকের রাস্তা দিয়ে রক্তপাত',
      ]);
    });

    test('"Other" is NON_URGENT, not an urgent danger sign', () {
      final s = summary({
        'dangerSignsExperienced28To40': ['other'],
      });
      expect(urgent(s), isEmpty);
      expect(nonUrgent(s), ['Other Danger Signs::অন্যান্য বিপদ চিহ্ন']);
      expect(AncStatus.status({'summary': s}), [
        AncStatus.highRiskPwNonEmergency,
      ]);
    });

    test('"None" adds nothing', () {
      expect(
        summary({
          'dangerSignsExperienced28To40': ['none'],
        }),
        isEmpty,
      );
    });

    test('options carry the Spice codes the wire sends', () async {
      final config = await FormConfig.load(rootBundle);
      final options = config.fields['dangerSignsExperienced13To27']!.options;
      expect(FieldOption.find('leakingFluid', options)?.id, '1');
      expect(options.map((o) => o.wireValue), [
        'vaginalBleeding',
        'leakingFluid',
        'regularContractions',
        'persistentHeadache',
        'epigastricPain',
        'highFever',
        'reducedFetalMovements',
        'none',
        'other',
      ]);
    });

    test('each sign label is its option name::cultureValue', () async {
      final config = await FormConfig.load(rootBundle);
      for (final field in AncSpiceLabels.dangerSignFieldIds) {
        for (final o in config.fields[field]!.options) {
          if (o.value == 'none' || o.value == 'other') continue;
          expect(
            AncSpiceLabels.dangerSignEntries({
              field: [o.value],
            }),
            ['${o.name}::${o.cultureValue}'],
            reason: '$field ${o.value}',
          );
        }
      }
    });
  });

  group('conditions from the form', () {
    test('chronic illness: untreated is URGENT, treated NON_URGENT', () {
      // Spice judges each illness: DM treated, asthma not.
      final s = summary({
        'pregnantWomanExistingIllness': ['dm', 'asthma'],
        'pregnantWomanOnTreatment': ['dm'],
      });
      expect(urgent(s), [
        'PW not on treatment for existing chronic illnesses::'
            'দীর্ঘমেয়াদী রোগে চিকিৎসাবিহীন গর্ভবতী মা',
      ]);
      expect(nonUrgent(s), [
        'PW with existing chronic illnesses with treatment::'
            'দীর্ঘমেয়াদী রোগে চিকিৎসাধীন গর্ভবতী মা',
      ]);
    });

    test('HTN alone is not a chronic illness for this rule', () {
      expect(
        summary({
          'pregnantWomanExistingIllness': ['htn'],
        }),
        isEmpty,
      );
    });

    test('several past complications give one H/O entry', () {
      final s = summary({
        'visitNo': 1,
        'gravida': 2,
        'previousPregnancyComplications': [
          'convulsions',
          'gestational_diabetes',
        ],
      });
      expect(nonUrgent(s), [
        'H/O Preg related medical complications::গর্ভকালীন জটিলতার ইতিহাস',
      ]);
    });

    group('high risk due to age / birth spacing (Spice)', () {
      const label = 'High risk PW due to age/birth spacing::'
          'বয়স/স্বল্প জন্মবিরতি কারণে উচ্চ ঝুঁকিপূর্ণ গর্ভবতী মা';
      DateTime yearsAgo(int y, {int days = 0}) {
        final now = DateTime.now();
        return DateTime(now.year - y, now.month, now.day - days);
      }

      String date(DateTime d) => d.toIso8601String().substring(0, 10);

      test('age under 18 or over 35', () {
        expect(nonUrgent(summary({}, dob: yearsAgo(17))), [label]);
        expect(nonUrgent(summary({}, dob: yearsAgo(36))), [label]);
        expect(nonUrgent(summary({}, dob: yearsAgo(25))), isEmpty);
        // No date of birth on record: no age rule.
        expect(nonUrgent(summary({})), isEmpty);
      });

      test('parity over 3', () {
        expect(nonUrgent(summary({'parity': 4})), [label]);
        expect(nonUrgent(summary({'parity': '3'})), isEmpty);
      });

      test('last child under 2 years, picked as a date or typed', () {
        expect(
          nonUrgent(summary({'ageOfLastChild': date(yearsAgo(1))})),
          [label],
        );
        expect(nonUrgent(summary({'ageOfLastChild': '1'})), [label]);
        expect(
          nonUrgent(summary({'ageOfLastChild': date(yearsAgo(3))})),
          isEmpty,
        );
      });

      test('sets HIGH_RISK_PW_NON_EMERGENCY', () {
        expect(AncStatus.status({'summary': summary({'parity': 5})}), [
          AncStatus.highRiskPwNonEmergency,
        ]);
      });
    });

    test('fundal height is checked only at 24–36 weeks, and not 0', () {
      const abnormal =
          'Abnormal fundal height::অস্বাভাবিক জরায়ুর উচ্চতা';
      List<String> at(int ga, num fh) =>
          urgent(summary({'gestationalAge': ga, 'fundalHeight': fh}));
      expect(at(16, 12), isEmpty); // too early: Spice skips it
      expect(at(38, 30), isEmpty); // too late
      expect(at(28, 0), isEmpty); // not measured
      expect(at(28, 22), [abnormal]);
      expect(at(24, 21), [abnormal]); // both edges included
      expect(at(36, 39), [abnormal]);
      expect(at(28, 30), isEmpty); // within ± 2 cm
    });

    test('albumin N/A is not "present" (no pre-eclampsia)', () {
      final s = summary({
        'systolic': 150,
        'diastolic': 95,
        'urinaryAlbumin': 'NA',
      });
      expect(urgent(s), isEmpty);
      // Leapwell-only rule kept (R1), in the same English::Bengali form.
      expect(nonUrgent(s), ['High blood pressure::উচ্চ রক্তচাপ']);
    });

    test('only "present" counts as abnormal albumin', () {
      expect(AncSpiceRules.isPresent('present'), isTrue);
      expect(AncSpiceRules.isPresent('Present'), isTrue); // older rows
      expect(AncSpiceRules.isPresent('absent'), isFalse);
      expect(AncSpiceRules.isPresent('NA'), isFalse);
      expect(AncSpiceRules.isPresent(null), isFalse);
    });

    test('albumin present with high BP is suspected pre-eclampsia', () {
      final s = summary({
        'systolic': 150,
        'diastolic': 95,
        'urinaryAlbumin': 'present',
      });
      expect(urgent(s), [
        'Suspected Pre-eclampsia::সম্ভাব্য প্রি-এক্লাম্পসিয়া',
      ]);
      expect(AncStatus.status({'summary': s}), [
        AncStatus.highRiskPwEmergency,
      ]);
    });
  });

  group('patient sheet shows one language', () {
    tearDown(() => AppLocale.current = AppLanguage.bangla);
    const risk = {
      'URGENT': ['Severe Anemia::মারাত্মক রক্তশূন্যতা'],
      'NON_URGENT': ['Mild Fever::হালকা জ্বর', 'High blood pressure'],
    };

    test('English', () {
      AppLocale.current = AppLanguage.english;
      expect(
        AncSpiceLabels.displayText(risk),
        'Severe Anemia, Mild Fever, High blood pressure',
      );
    });

    test('Bengali, falling back to the label when it has no ::', () {
      AppLocale.current = AppLanguage.bangla;
      expect(
        AncSpiceLabels.displayText(risk),
        'মারাত্মক রক্তশূন্যতা, হালকা জ্বর, High blood pressure',
      );
      expect(
        AncSpiceLabels.displayText([
          'Planned for Home Delivery::ঘরে প্রসবের পরিকল্পনা করা হয়েছে',
        ]),
        'ঘরে প্রসবের পরিকল্পনা করা হয়েছে',
      );
      expect(AncSpiceLabels.displayText(const <String>[]), isNull);
    });
  });

  test('gaps use Spice labels', () {
    final s = summary({'gestationalAge': 38, 'ttTdCompleted': 'no'});
    expect(s['gapsInAnc'], [
      'TT vaccination incomplete::টিটি টিকার ডোজ সম্পন্ন হয়নি',
      'Less than 3 ANCs completed at end of 36 weeks::'
          'গর্ভাবস্থার ৩৬ সপ্তাহ শেষে ৩টি বা তার কম এএনসি সম্পন্ন হয়েছে',
    ]);
  });

  test('referred reasons end in "ANC Visit  N" (two spaces)', () {
    expect(
      AncStatus.referredReasons(hasHighRisk: true, hasGaps: true, visitNo: 3),
      ['High risk pregnant woman', 'Gaps in ANC - ANC Visit  3'],
    );
    expect(
      AncStatus.referredReasons(hasHighRisk: false, hasGaps: false, visitNo: 1),
      ['ANC Visit  1'],
    );
  });

  test('Hb and urine tests are mandatory on the ANC layout', () {
    final json = File('assets/forms/layout_manifests.json').readAsStringSync();
    final layouts = jsonDecode(json) as List;
    final anc = layouts.cast<Map>().firstWhere((l) => l['formType'] == 'anc');
    final refs = {
      for (final s in anc['sections'] as List)
        for (final r in (s as Map)['fieldRefs'] as List)
          if (r is Map) r['id']: r['isMandatory'],
    };
    expect(refs['hemoglobin'], isTrue);
    expect(refs['urinaryAlbumin'], isTrue);
    expect(refs['urinaryBilirubin'], isTrue);
    // Spice: mandatory once shown (from 24 weeks).
    expect(refs['fundalHeight'], isTrue);
    // Spice rmnch_anc_visit.json: tablets consumed are mandatory when shown.
    expect(refs['folicAcidTotalConsumed'], isTrue);
    expect(refs['ifaTotalConsumed'], isTrue);
    expect(refs['calciumTotalConsumed'], isTrue);
  });

  test('cataract row keeps NCD status reasons when NCD is on the visit',
      () {
    // Review: with both forms, NCD files "High BP" under NCD; the
    // cataract status still needs it for UNCONTROLLED_BP.
    final n = buildTestNotifier(
      draftDao: FakeAssessmentDraftDao(),
      activeFormTypes: const ['ncd', 'cataract'],
    );
    n
      ..updateField('systolic', 170)
      ..updateField('diastolic', 100);
    final visit = n.computeReferralForTesting();
    expect(visit.reasonsByType['CATARACT'], isNull);

    // submit() passes NCD's reasons (ncdReasons) to the cataract status.
    final reasons = visit.reasonsByType['NCD'] ?? const <String>[];
    expect(reasons, contains(NcdStatus.reasonHighBp));
    expect(
      CataractStatus.status(
        {'ncdServiceProvided': 'yes'},
        referredReasons: reasons,
      ),
      contains(NcdStatus.uncontrolledBp),
    );
  });

  test('ANC referral is not copied to the NCD row', () {
    final n = buildTestNotifier(
      draftDao: FakeAssessmentDraftDao(),
      activeFormTypes: const ['pwProfile', 'anc', 'ncd'],
    );
    final lmp = DateTime.now()
        .subtract(const Duration(days: 14 * 7))
        .toIso8601String()
        .substring(0, 10);
    n
      ..updateField('lmp', lmp)
      ..updateField('hemoglobin', 6.5);

    final visit = n.computeReferralForTesting();
    expect(visit.referred, isTrue);
    expect(visit.referredBy, {'ANC'});

    final ncd = UnifiedFormNotifier.referralForAssessment(
      assessmentType: 'NCD',
      referral: visit,
    );
    expect(ncd.isReferred, isFalse);
    expect(ncd.reasons, isNull);

    final anc = UnifiedFormNotifier.referralForAssessment(
      assessmentType: 'ANC',
      referral: visit,
    );
    expect(anc.isReferred, isTrue);
    expect(anc.reasons, isNotEmpty);
  });

  group('gestational age (review round 6)', () {
    String lmpDaysAgo(int days) => DateTime.now()
        .subtract(Duration(days: days))
        .toIso8601String()
        .substring(0, 10);

    test('the ANC rules get GA from the LMP the form stores', () {
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['pwProfile', 'anc'],
      );
      n.updateField('lmp', lmpDaysAgo(30 * 7 + 3));
      expect(n.ancGestationalAgeWeeks, closeTo(30.43, 0.01));
      expect(n.data.getValue('gestationalAge'), isNull);

      // 20 cm at 30 weeks: abnormal fundal height, so high risk.
      n.updateField('fundalHeight', 20);
      expect(
        n.computeReferralForTesting().reasonsByType['ANC'],
        contains('High risk pregnant woman'),
      );
      n.updateField('fundalHeight', 30);
      expect(
        n.computeReferralForTesting().reasonsByType['ANC'],
        isNot(contains('High risk pregnant woman')),
      );
    });

    test('part weeks are kept, as Spice does', () {
      final now = DateTime(2026, 12, 17);
      final ga = AncSpiceRules.gestationalAgeWeeks(
        lmp: now.subtract(const Duration(days: 36 * 7 + 3)),
        now: now,
      )!;
      expect(ga, closeTo(36.43, 0.01));
      // At 36w3d Spice no longer checks fundal height.
      expect(AncSpiceRules.isFundalHeightAbnormal(30, ga), isFalse);
      expect(AncSpiceRules.isFundalHeightAbnormal(30, 36), isTrue);
      expect(AncSpiceRules.gestationalAgeWeeks(wholeWeeks: 20), 20);
    });

    test('the payload mapper uses the GA it is given', () {
      final details = UnifiedPayloadMapper.decompose(
        const CanonicalVisitData({
          'visitNo': 2,
          'ttTdCompleted': 'no',
          'ifaTotalConsumed': '30',
          'calciumTotalConsumed': '30',
        }),
        {'anc'},
        gestationalAgeWeeks: 22.5,
      ).single.details;
      expect(
        (details['summary'] as Map)['gapsInAnc'],
        ['TT vaccination incomplete::টিটি টিকার ডোজ সম্পন্ন হয়নি'],
      );
    });
  });

  group('gaps that differ from Spice (review round 6)', () {
    List<String> gaps({
      double? ga,
      int? previous = 5,
      int? ifa = 30,
      int? calcium = 30,
      String? facility,
    }) =>
        AncReferralEvaluator.evaluateGaps(
          gestationalAgeWeeks: ga,
          ttTdCompleted: 'yes',
          ifaTotalConsumed: ifa,
          calciumTotalConsumed: calcium,
          facilityIdentifiedForDelivery: facility,
          previousAncVisits: previous,
        ).gaps;

    test('fewer than 3 ANCs counts the visits saved before this one', () {
      expect(gaps(ga: 37, previous: 2), [AncConditions.gapFewAncVisits]);
      expect(gaps(ga: 37, previous: 3), isEmpty);
      // The mapper derives it from this visit's number.
      expect(
        summary({'gestationalAge': 37, 'visitNo': 3})['gapsInAnc'],
        isNotEmpty,
      );
      expect(summary({'gestationalAge': 37, 'visitNo': 4})['gapsInAnc'],
          isNull);
    });

    test('facility not identified only from 13 weeks', () {
      expect(gaps(ga: 12, facility: 'notIdentified'), isEmpty);
      expect(
        gaps(ga: 13, facility: 'notIdentified'),
        [AncConditions.gapDeliveryFacilityNotIdentified],
      );
    });

    test('IFA / calcium left empty is a gap when the field is shown', () {
      expect(gaps(ga: 20, ifa: null, calcium: null), [
        AncConditions.gapInadequateIfa,
        AncConditions.gapInadequateCalcium,
      ]);
      // A hidden field is never a gap (the caller passes the form's call).
      expect(
        AncReferralEvaluator.evaluateGaps(
          gestationalAgeWeeks: 10,
          ttTdCompleted: 'yes',
          ifaShown: false,
          calciumShown: false,
        ).gaps,
        isEmpty,
      );
    });
  });

  test('a value of 0 (not measured) raises nothing', () {
    final s = summary({
      'pulse': 0,
      'hemoglobin': 0,
      'height': 0,
      'weight': 0,
      'fundalHeight': 0,
    });
    expect(s['highRiskPregnantWoman'], isNull);
  });

  group('danger signs stored as Spice maps', () {
    const none = {'id': '7', 'name': 'None', 'value': 'none'};
    const other = {'id': '8', 'name': 'Other', 'value': 'other'};
    const fits = {'id': '1', 'name': 'Fits', 'value': 'fits'};

    test('payload: None adds nothing, Other is non-urgent', () {
      expect(
        summary({
          'dangerSignsExperienced28To40': [none],
        })['highRiskPregnantWoman'],
        isNull,
      );
      final s = summary({
        'dangerSignsExperienced28To40': [other],
      });
      expect(urgent(s), isEmpty);
      expect(nonUrgent(s), ['Other Danger Signs::অন্যান্য বিপদ চিহ্ন']);
    });

    test('payload: an urgent sign stored as a map gets its own label', () {
      expect(
        urgent(summary({
          'dangerSignsExperienced28To40': [fits],
        })),
        ['Fits/Convulsions:: খিঁচুনি'],
      );
    });

    test('referral: None is not urgent', () {
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['anc'],
      );
      n.updateField('dangerSignsExperienced28To40', [none]);
      expect(
        n.computeReferralForTesting().reasonsByType['ANC'],
        isNot(contains('High risk pregnant woman')),
      );
    });

    test('the briefing reads them without crashing', () {
      final findings = evaluateAncFindings(
        latest: {
          'dangerSignsRiskIdentification': {
            'dangerSignsExperienced28To40': [none, fits],
          },
        },
        previous: null,
        ancVisitCount: 1,
        hasKnownHypertension: false,
      );
      expect(
        findings.where((f) => f.code == 'anc.dangerSign'),
        hasLength(1),
      );
    });

    test('the shared helper reads value, else id', () {
      expect(
        AncSpiceRules.dangerSignTokens([
          none,
          {'id': '3'},
          'fits',
          '',
        ]),
        ['none', '3', 'fits'],
      );
      expect(
        DangerSignsRiskIdentification(
          dangerSignsExperienced28To40: AncSpiceRules.dangerSignTokens([none]),
        ).hasDangerSigns,
        isFalse,
      );
    });
  });

  test('age of last child saved as epoch milliseconds is a date', () {
    final now = DateTime(2026, 12, 17);
    final born = DateTime(2025, 12, 1);
    final r = AncSpiceRules.highRiskPregnancyInputs(
      ageOfLastChild: born.millisecondsSinceEpoch,
      now: now,
    );
    expect(r.yearsFromLastBirth, 1);
    expect(
      AncSpiceRules.highRiskPregnancyInputs(ageOfLastChild: '3', now: now)
          .yearsFromLastBirth,
      3,
    );
    expect(
      AncSpiceRules.highRiskPregnancyInputs(
        ageOfLastChild: '2025-12-01',
        now: now,
      ).yearsFromLastBirth,
      1,
    );
  });

  group('patient sheet reads synced rows', () {
    setUp(() => AppLocale.current = AppLanguage.english);
    tearDown(() => AppLocale.current = AppLanguage.bangla);

    test('JSON text from the server is decoded', () {
      const raw = '{"URGENT":["High Fever::তীব্র জ্বর"],'
          '"NON_URGENT":["Mild Anemia::হালকা রক্তশূন্যতা"]}';
      final t = AncSpiceLabels.highRiskText(raw);
      expect(t.urgent, 'High Fever');
      expect(t.nonUrgent, 'Mild Anemia');
      expect(
        AncSpiceLabels.displayText('["Planned for Home Delivery::ঘরে"]'),
        'Planned for Home Delivery',
      );
    });

    test('urgent and non-urgent stay in separate rows', () {
      final t = AncSpiceLabels.highRiskText({
        'NON_URGENT': ['Mild Fever::হালকা জ্বর'],
      });
      expect(t.urgent, isNull);
      expect(t.nonUrgent, 'Mild Fever');
    });

    test('a value that is not a list does not throw', () {
      expect(
        AncSpiceLabels.highRiskText({'URGENT': 'High Fever::তীব্র জ্বর'})
            .urgent,
        'High Fever',
      );
      expect(AncSpiceLabels.displayText(42), '42');
      expect(AncSpiceLabels.displayText('{not json'), '{not json');
    });
  });

  group('part-week visibility (review round 7)', () {
    const empty = CanonicalVisitData({});
    bool shown(String id, double ga) =>
        FieldVisibilityRules.isAncFieldShown(
          id,
          empty,
          gestationalAgeWeeks: ga,
        );
    const w12d3 = 12 + 3 / 7;

    test('at 12w3d IFA/calcium show and folic acid hides, as in Spice', () {
      expect(shown('ifaTotalConsumed', w12d3), isTrue);
      expect(shown('calciumTotalConsumed', w12d3), isTrue);
      expect(shown('folicAcidTotalConsumed', w12d3), isFalse);
      expect(shown('ifaTotalConsumed', 12), isFalse);
      expect(shown('folicAcidTotalConsumed', 12), isTrue);
    });

    test('danger-sign groups stay on whole weeks: always one asked', () {
      // Spice asks none at 12w1d–12w6d and 27w1d–27w6d.
      expect(shown('dangerSignsExperienced12', w12d3), isTrue);
      expect(shown('dangerSignsExperienced13To27', w12d3), isFalse);
      expect(shown('dangerSignsExperienced13To27', 27 + 3 / 7), isTrue);
      expect(shown('dangerSignsExperienced28To40', 27 + 3 / 7), isFalse);
      expect(shown('dangerSignsExperienced28To40', 40 + 3 / 7), isTrue);
    });

    Map<String, dynamic> details(double ga, Map<String, dynamic> values) =>
        UnifiedPayloadMapper.decompose(
          CanonicalVisitData({'visitNo': 2, 'ttTdCompleted': 'yes', ...values}),
          {'anc'},
          gestationalAgeWeeks: ga,
        ).single.details;
    List<Object?> gapsAt(double ga, Map<String, dynamic> values) =>
        ((details(ga, values)['summary'] as Map?)?['gapsInAnc'] as List?) ??
        const [];
    final ifaGap = AncSpiceLabels.gaps([AncConditions.gapInadequateIfa]);

    test('no IFA gap at 12w3d when IFA is valid; a gap when left empty', () {
      final valid = {'ifaTotalConsumed': '30', 'calciumTotalConsumed': '30'};
      expect(gapsAt(w12d3, valid), isEmpty);
      expect(gapsAt(w12d3, {'calciumTotalConsumed': '30'}), ifaGap);
      // At 12w0d the field is hidden, so an empty one is no gap.
      expect(gapsAt(12, {}), isEmpty);
    });
  });

  group('past complications only on visit 1 (review round 7)', () {
    const complications = {
      'gravida': 2,
      'previousPregnancyComplications': ['convulsions'],
    };
    const hoLabel =
        'H/O Preg related medical complications::গর্ভকালীন জটিলতার ইতিহাস';
    Map<String, dynamic> anc(int visit) => UnifiedPayloadMapper.decompose(
          CanonicalVisitData({
            'gestationalAge': 30,
            'visitNo': visit,
            'ttTdCompleted': 'yes',
            'ifaTotalConsumed': '30',
            'calciumTotalConsumed': '30',
            ...complications,
          }),
          {'anc'},
        ).single.details;
    Map<String, dynamic> medHx(Map<String, dynamic> d) =>
        (d['medicalHistoryPhysicalExamination'] as Map? ?? d)
            .cast<String, dynamic>();

    test('visit 2 with them pre-filled: no H/O entry, none in payload', () {
      final d = anc(2);
      expect(nonUrgent((d['summary'] as Map? ?? {}).cast()), isEmpty);
      expect(medHx(d).containsKey('previousPregnancyComplications'), isFalse);
    });

    test('visit 1 with gravida 2: the H/O entry is there', () {
      final d = anc(1);
      expect(nonUrgent((d['summary'] as Map).cast()), [hoLabel]);
      expect(medHx(d)['previousPregnancyComplications'], ['convulsions']);
    });

    test('one GA source: route weeks reach the rules via the seed', () async {
      // Reviewer case: no LMP on file, the route says 10 weeks. The form
      // hides IFA/calcium at 10 weeks, so the rules must not see a gap.
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['anc'],
      );
      expect(n.ancGestationalAgeWeeks, isNull);
      await n.loadPregnancyData(seedWeeks: 10);
      expect(n.ancGestationalAgeWeeks, 10);
      n.updateField('ttTdCompleted', 'yes');
      expect(n.computeReferralForTesting().referred, isFalse);
    });

    test('the referral check agrees on visit 2', () {
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['anc'],
      );
      n
        ..updateField('ancVisitNumber', 2)
        ..updateField('gravida', 2)
        ..updateField('previousPregnancyComplications', ['convulsions'])
        ..updateField('ifaTotalConsumed', '30')
        ..updateField('calciumTotalConsumed', '30')
        ..updateField('ttTdCompleted', 'yes');
      expect(n.computeReferralForTesting().referred, isFalse);
      n.updateField('ancVisitNumber', 1);
      expect(
        n.computeReferralForTesting().reasonsByType['ANC'],
        contains('High risk pregnant woman - ANC Visit  1'),
      );
    });
  });

  // LEAP-288 follow-up: the data comparison report's remaining ANC gaps.
  group('report gaps: BMI, supplements, visits with other providers', () {
    Map<String, dynamic> anc(
      Map<String, dynamic> values, {
      required double? ga,
      int visit = 1,
    }) =>
        UnifiedPayloadMapper.decompose(
          CanonicalVisitData({'ancVisitNumber': visit, ...values}),
          {'anc'},
          gestationalAgeWeeks: ga,
        ).single.details;
    Map<String, dynamic>? section(Map<String, dynamic> p, String k) =>
        (p[k] as Map?)?.cast<String, dynamic>();

    test('visit 1 before 12 weeks: BMI and its category, as UHIS', () {
      // UHIS: bmi 19.53, bmiCategory "Normal Weight".
      final p = anc({'height': 160, 'weight': 50}, ga: 10);
      expect(section(p, 'medicalHistoryPhysicalExamination')?['bmi'], 19.53);
      expect(p['bmiCategory'], 'Normal Weight');
    });

    test('BMI field hidden (visit 2, or 12 weeks on): no BMI sent', () {
      final values = {'height': 160, 'weight': 50, 'bmi': 19.53};
      for (final p in [
        anc(values, ga: 10, visit: 2),
        anc(values, ga: 12),
      ]) {
        expect(
          section(p, 'medicalHistoryPhysicalExamination')
              ?.containsKey('bmi'),
          isNot(isTrue),
        );
        expect(p.containsKey('bmiCategory'), isFalse);
      }
    });

    test('BMI category uses Spice getBMIInformation bands', () {
      const cases = [
        (18.49, 'Under Weight'),
        (18.5, 'Normal Weight'),
        (24.99, 'Normal Weight'),
        (25.0, 'Over Weight'),
        (29.99, 'Over Weight'),
        (30.0, 'Obese'),
        (34.99, 'Obese'),
        (35.0, 'Extremely Obese'),
      ];
      for (final (bmi, label) in cases) {
        expect(UnifiedPayloadMapper.spiceBmiCategory(bmi), label,
            reason: '$bmi');
      }
    });

    test('supplements: only those the form shows at this age', () {
      const counts = {
        'folicAcidProvided': 10,
        'folicAcidTotalConsumed': 10,
        'ifaProvided': 10,
        'ifaTotalConsumed': 10,
        'calciumProvided': 10,
        'calciumTotalConsumed': 10,
      };
      // Early pregnancy: folic acid only (UHIS sent no IFA / calcium).
      final early = section(anc(counts, ga: 10), 'vaccinationAndSupplements');
      expect(early?.keys.toSet(),
          {'folicAcidProvided', 'folicAcidTotalConsumed'});
      // After 12 weeks: IFA and calcium, no folic acid.
      final later = section(
        anc(counts, ga: 20, visit: 2),
        'vaccinationAndSupplements',
      );
      expect(later?.keys.toSet(), {
        'ifaProvided',
        'ifaTotalConsumed',
        'calciumProvided',
        'calciumTotalConsumed',
      });
      // Exactly 12 weeks: folic acid (<= 12) shows, IFA / calcium (> 12)
      // do not.
      final atTwelve =
          section(anc(counts, ga: 12.0), 'vaccinationAndSupplements');
      expect(atTwelve?.keys.toSet(),
          {'folicAcidProvided', 'folicAcidTotalConsumed'});
      // Unknown GA: the form shows all three, so all three go out.
      final unknown =
          section(anc(counts, ga: null), 'vaccinationAndSupplements');
      expect(unknown?.keys.toSet(), counts.keys.toSet());
    });

    test('ancVisitsOtherProviders goes out as the typed text', () {
      for (final v in [3, 3.0, '3']) {
        final p = anc({'ancVisitsOtherProviders': v}, ga: 30, visit: 2);
        expect(
          section(p, 'ancServicesBirthPreparedness')?[
              'ancVisitsOtherProviders'],
          '3',
          reason: '$v',
        );
      }
    });
  });

  group('ANC wire formats, as UHIS sends them', () {
    Map<String, dynamic> anc(
      Map<String, dynamic> values, {
      required double ga,
      int visit = 2,
    }) =>
        UnifiedPayloadMapper.decompose(
          CanonicalVisitData({'ancVisitNumber': visit, ...values}),
          {'anc'},
          gestationalAgeWeeks: ga,
        ).single.details;
    Map<String, dynamic>? section(Map<String, dynamic> p, String k) =>
        (p[k] as Map?)?.cast<String, dynamic>();

    test('tablet counts go out as text, as Spice phone fields do', () {
      final p = anc({'ifaTotalConsumed': 30, 'calciumProvided': 30.0},
          ga: 20);
      final v = section(p, 'vaccinationAndSupplements');
      expect(v?['ifaTotalConsumed'], '30');
      expect(v?['calciumProvided'], '30');
    });

    test('ancVisitDate is the date at midnight UTC, no time', () {
      final date = anc(const {}, ga: 20)['ancVisitDate'] as String?;
      expect(date, matches(RegExp(r'^\d{4}-\d{2}-\d{2}T00:00:00\+00:00$')));
    });

    test('pulse is a decimal, as Spice inputType 8192', () {
      final p = anc({'pulse': 80}, ga: 20);
      final exam = section(p, 'medicalHistoryPhysicalExamination');
      expect(exam?['pulse'], isA<double>());
      expect(exam?['pulse'], 80.0);
    });

    test('fundalHeightUnit is sent even before fundal height is asked', () {
      for (final ga in [10.0, 30.0]) {
        final exam =
            section(anc(const {}, ga: ga), 'medicalHistoryPhysicalExamination');
        expect(exam?['fundalHeightUnit'], 'cm', reason: '$ga weeks');
      }
    });

    test('danger signs: only the group shown at this age, none empty', () {
      final p = anc({
        'dangerSignsExperienced12': <String>[],
        'dangerSignsExperienced13To27': ['vaginalBleeding'],
      }, ga: 20);
      final signs = p.values
          .whereType<Map>()
          .where((m) => m.keys.any((k) => '$k'.startsWith('dangerSigns')))
          .expand((m) => m.keys)
          .map((k) => '$k')
          .where((k) => k.startsWith('dangerSignsExperienced'))
          .toSet();
      expect(signs, {'dangerSignsExperienced13To27'});
    });
  });
}
