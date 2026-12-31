import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/clinical/cvd_risk_calculator.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';

/// NCD against Spice's CVDRiskCalculator, CommonUtils BMI and the BD NCD
/// summary next visit (QA data comparison report §2 #3/#3b, §11.13).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<CvdRiskModel> table;
  setUpAll(() async => table = await CvdRiskCalculator.loadTable());

  final now = DateTime(2026, 12, 16);
  DateTime born(int years) => DateTime(now.year - years, 6, 1);

  CvdRiskResult? score({
    required int age,
    String gender = 'male',
    required double bmi,
    required int sbp,
    bool smoker = false,
  }) =>
      CvdRiskCalculator.calculate(
        table: table,
        dateOfBirth: born(age),
        gender: gender,
        bmi: bmi,
        avgSystolic: sbp,
        isSmoker: smoker,
        now: now,
      );

  group('CVD risk chart', () {
    test('the bundled backend chart loads', () {
      expect(table, hasLength(28));
    });

    test('scores match the chart bands', () {
      final r = score(age: 52, bmi: 27.4, sbp: 145)!;
      expect(r.score, 7);
      expect(r.level, 'Low risk');
      expect(r.display, '7% - Low risk');
      expect(score(age: 72, bmi: 36, sbp: 190)!.score, 32);
      expect(
        score(age: 42, gender: 'Female', bmi: 19, sbp: 110, smoker: true)!
            .score,
        3,
      );
    });

    test('band edges: 24.99 and 25, 139 and 140', () {
      expect(score(age: 42, bmi: 24.99, sbp: 139)!.score, 2);
      expect(score(age: 42, bmi: 24.99, sbp: 140)!.score,
          isNot(score(age: 42, bmi: 24.99, sbp: 139)!.score));
      expect(score(age: 42, bmi: 25, sbp: 139), isNotNull);
    });

    test('under 40 uses the nearest band, 40-44', () {
      expect(score(age: 30, bmi: 22, sbp: 125)!.score,
          score(age: 42, bmi: 22, sbp: 125)!.score);
    });

    test('anything but female scores as male', () {
      expect(score(age: 52, gender: 'other', bmi: 27.4, sbp: 145)!.score, 7);
    });

    test('a woman stored as F or f uses the female rows', () {
      final female =
          score(age: 42, gender: 'Female', bmi: 19, sbp: 110, smoker: true);
      for (final g in ['F', 'f', ' female ']) {
        expect(
          score(age: 42, gender: g, bmi: 19, sbp: 110, smoker: true)!.score,
          female!.score,
          reason: g,
        );
      }
    });

    test('unknown gender: no score rather than the male rows', () {
      expect(CvdRiskCalculator.chartSex(null), isNull);
      expect(CvdRiskCalculator.chartSex(''), isNull);
      expect(score(age: 52, gender: '', bmi: 27.4, sbp: 145), isNull);
      expect(
        CvdRiskCalculator.calculate(
          table: table,
          dateOfBirth: born(52),
          gender: null,
          bmi: 27.4,
          avgSystolic: 145,
          isSmoker: false,
          now: now,
        ),
        isNull,
      );
    });

    test('no score without age, BMI or systolic', () {
      expect(
        CvdRiskCalculator.calculate(
          table: table,
          dateOfBirth: null,
          gender: 'male',
          bmi: 27,
          avgSystolic: 145,
          isSmoker: false,
        ),
        isNull,
      );
      expect(
        CvdRiskCalculator.calculate(
          table: table,
          dateOfBirth: born(52),
          gender: 'male',
          bmi: 27,
          avgSystolic: null,
          isSmoker: false,
        ),
        isNull,
      );
    });

    // PR #816 review: inputs Spice's mandatory, range-checked form never
    // lets through give no score rather than a valid-looking one.
    // LEAP-288: Spice hides smoking from the 2nd NCD visit on and scores
    // the missing answer as a non-smoker (`isRegularSmoker ?: false`).
    test('unknown smoking status: scored as a non-smoker', () {
      final unknown = CvdRiskCalculator.calculate(
        table: table,
        dateOfBirth: born(52),
        gender: 'male',
        bmi: 27.4,
        avgSystolic: 145,
        isSmoker: null,
        now: now,
      );
      expect(unknown, isNotNull);
      final nonSmoker = score(age: 52, bmi: 27.4, sbp: 145)!;
      expect(unknown!.score, nonSmoker.score);
      expect(unknown.level, nonSmoker.level);
    });

    test('BMI or systolic of zero or less: no score', () {
      expect(score(age: 52, bmi: 0, sbp: 145), isNull);
      expect(score(age: 52, bmi: -3, sbp: 145), isNull);
      expect(score(age: 52, bmi: 27.4, sbp: 0), isNull);
      expect(score(age: 52, bmi: 27.4, sbp: -1), isNull);
    });

    test('a date of birth after today: no score', () {
      CvdRiskResult? withDob(DateTime dob) => CvdRiskCalculator.calculate(
            table: table,
            dateOfBirth: dob,
            gender: 'male',
            bmi: 27.4,
            avgSystolic: 145,
            isSmoker: false,
            now: now,
          );
      expect(withDob(now.add(const Duration(days: 1))), isNull);
      expect(withDob(DateTime(2030, 1, 1)), isNull);
      // Born today is age 0: Spice's nearest band, still scored.
      expect(withDob(now), isNotNull);
    });

    test('age is completed years', () {
      final dob = DateTime(1980, 12, 17);
      expect(CvdRiskCalculator.completedYears(dob, DateTime(2026, 12, 16)),
          45);
      expect(CvdRiskCalculator.completedYears(dob, DateTime(2026, 12, 17)),
          46);
    });
  });

  group('NCD payload', () {
    Map<String, dynamic> ncd(
      Map<String, dynamic> values, {
      DateTime? dob,
      String? gender = 'male',
    }) =>
        UnifiedPayloadMapper.decompose(
          CanonicalVisitData(values),
          {'ncd'},
          memberDateOfBirth: dob,
          memberGender: gender,
          cvdRiskTable: table,
        ).single.details;

    final visit = {
      'bpLogDetails': [
        {'systolic': 150, 'diastolic': 95},
        {'systolic': 140, 'diastolic': 85},
      ],
      'height': 165,
      'weight': 75,
      'isRegularSmoker': false,
    };

    test('sends cvdRiskScore, cvdRiskLevel and cvdRiskScoreDisplay', () {
      // BMI 27.55 from height/weight, average systolic 145.
      final d = ncd(visit, dob: DateTime(1974, 3, 1));
      final age = CvdRiskCalculator.completedYears(
        DateTime(1974, 3, 1),
        DateTime.now(),
      );
      final expected = CvdRiskCalculator.calculate(
        table: table,
        dateOfBirth: DateTime(1974, 3, 1),
        gender: 'male',
        bmi: 27.55,
        avgSystolic: 145,
        isSmoker: false,
      )!;
      expect(age, greaterThanOrEqualTo(40));
      expect(d['cvdRiskScore'], expected.score);
      expect(d['cvdRiskLevel'], expected.level);
      expect(d['cvdRiskScoreDisplay'], expected.display);
    });

    test('no CVD fields without a date of birth or BP', () {
      expect(ncd(visit).containsKey('cvdRiskScore'), isFalse);
      final noBp = Map<String, dynamic>.of(visit)..remove('bpLogDetails');
      expect(
        ncd(noBp, dob: DateTime(1974, 3, 1)).containsKey('cvdRiskScore'),
        isFalse,
      );
    });

    test('BMI uses Spice\'s 2 decimals', () {
      expect(UnifiedPayloadMapper.spiceBmi(165, 75), 27.55);
      expect(UnifiedPayloadMapper.spiceBmi(156, 89), 36.57);
      expect(UnifiedPayloadMapper.spiceBmi(0, 60), isNull);
    });

    // LEAP-288: Spice scores a missing or non-yes smoking answer as a
    // non-smoker (`getSmokerType`, `?: false`); follow-ups hide the
    // question, so every one of them is scored this way.
    test('smoking absent or not a yes/no answer: non-smoker score', () {
      final dob = DateTime(1974, 3, 1);
      final nonSmoker =
          ncd({...visit, 'isRegularSmoker': false}, dob: dob)['cvdRiskScore'];
      expect(nonSmoker, isNotNull);
      final absent = Map<String, dynamic>.of(visit)
        ..remove('isRegularSmoker');
      expect(ncd(absent, dob: dob)['cvdRiskScore'], nonSmoker);
      expect(
        ncd({...visit, 'isRegularSmoker': null}, dob: dob)['cvdRiskScore'],
        nonSmoker,
      );
      expect(
        ncd({...visit, 'isRegularSmoker': 'maybe'}, dob: dob)['cvdRiskScore'],
        nonSmoker,
      );
      // A smoker answer still scores.
      expect(
        ncd({...visit, 'isRegularSmoker': true}, dob: dob)['cvdRiskScore'],
        isNotNull,
      );
    });

    // LEAP-260 QA: UHIS sends biometric.bmi whenever height and weight are
    // entered; the form's own BMI field can be empty.
    test('biometric.bmi falls back to height/weight', () {
      final d = ncd(visit);
      expect((d['biometric'] as Map)['bmi'], 27.55);
      final given = ncd({...visit, 'bmi': 30.1});
      expect((given['biometric'] as Map)['bmi'], 30.1);
    });

    test('weight 0 gives no BMI and no CVD fields', () {
      expect(UnifiedPayloadMapper.spiceBmi(165, 0), isNull);
      expect(UnifiedPayloadMapper.spiceBmi(165, -5), isNull);
      final d = ncd({...visit, 'weight': 0}, dob: DateTime(1974, 3, 1));
      expect(d.containsKey('cvdRiskScore'), isFalse);
      expect((d['biometric'] as Map?)?['bmi'], isNull);
    });
  });

  group('referred NCD next visit', () {
    const types = ['NCD'];
    final in5 = VisitSummaryDetails.ncdReferredNextVisitDate();

    test('NCD and untagged rows show today + 5, others keep theirs', () {
      final rows = VisitSummaryDetails.followUpItemsForSummary(
        const [
          NabaFollowUpItem(
            activity: 'NCD follow-up',
            timeline: '2 weeks',
            programme: 'NCD',
          ),
          NabaFollowUpItem(activity: 'Check', timeline: '7 days'),
          NabaFollowUpItem(
            activity: 'TB',
            timeline: '2 weeks',
            programme: 'TB',
          ),
        ],
        isReferred: true,
        assessmentTypes: types,
        ncdReferred: true,
      );
      expect(rows[0].resolvedDate, in5);
      expect(rows[1].resolvedDate, in5);
      expect(rows[2].resolvedDate, isNull);
    });

    test('untagged rows keep their date when another programme is on', () {
      final rows = VisitSummaryDetails.followUpItemsForSummary(
        const [
          NabaFollowUpItem(
            activity: 'NCD follow-up',
            timeline: '2 weeks',
            programme: 'NCD',
          ),
          NabaFollowUpItem(activity: 'Fever check', timeline: '2 days'),
        ],
        isReferred: true,
        assessmentTypes: const ['NCD', 'IMCI'],
        ncdReferred: true,
      );
      expect(rows[0].resolvedDate, in5);
      expect(rows[1].resolvedDate, isNull);
    });

    test('NCD not referred, ANC referred: no NCD +5', () {
      // Spice dates only a referred NCD (NCDAssessmentSummaryFragment).
      const rows = [
        NabaFollowUpItem(
          activity: 'NCD follow-up',
          timeline: '2 weeks',
          programme: 'NCD',
        ),
        NabaFollowUpItem(
          activity: 'ANC',
          timeline: '4 weeks',
          programme: 'ANC',
        ),
      ];
      final out = VisitSummaryDetails.followUpItemsForSummary(
        rows,
        isReferred: true,
        assessmentTypes: const ['NCD', 'ANC'],
      );
      // The unreferred NCD row goes; ANC keeps Spice's +28.
      expect(out.map((r) => r.programme), ['ANC']);
      expect(out.single.resolvedDate, VisitSummaryDetails.ancNextVisitDate());
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: const {},
          isReferred: true,
          programmeDefault: DateTime(2027, 1, 13),
          assessmentTypes: const ['NCD', 'ANC'],
        ),
        VisitSummaryDetails.ancNextVisitDate(),
      );
    });

    test('Step 3 gets NCD\'s own referral, not the visit\'s', () {
      const ncd = NabaReferralAssessment(
        assessmentType: 'NCD',
        referralInputs: {},
        referred: true,
      );
      expect(ncd.referred, isTrue);
      // Local only: never sent to NABA.
      expect(ncd.toJson().containsKey('referred'), isFalse);
      expect(
        const NabaReferralAssessment(
          assessmentType: 'NCD',
          referralInputs: {},
        ).referred,
        isFalse,
      );
    });

    test('default is today + 5; the SK pick still wins', () {
      DateTime? resolve({DateTime? sk}) =>
          VisitSummaryDetails.resolveStep3FollowUpDate(
            programmes: const {},
            isReferred: true,
            skSelected: sk,
            programmeDefault: DateTime(2030),
            assessmentTypes: types,
            ncdReferred: true,
          );
      expect(resolve(), in5);
      expect(resolve(sk: DateTime(2027, 1, 2)), DateTime(2027, 1, 2));
    });

    // After #814 merged: PNC's +3 default and the referred NCD's +5 on one
    // visit. One date is sent for the visit, so the sooner one wins.
    test('PNC mother + referred NCD: soonest of +3, +5 and the timeline', () {
      final today = DateTime.now();
      DateTime? resolve({DateTime? first, DateTime? sk}) =>
          VisitSummaryDetails.resolveStep3FollowUpDate(
            programmes: const {},
            isReferred: true,
            skSelected: sk,
            firstTimelineDate: first,
            programmeDefault: DateTime(2030),
            assessmentTypes: const ['PNC_MOTHER', 'NCD'],
            ncdReferred: true,
          );
      // No row dated: PNC's +3 beats NCD's +5.
      expect(resolve(), VisitSummaryDetails.pncMotherNextVisitDate());
      // A later row does not push the referred NCD past +5.
      expect(
        resolve(first: DateTime(today.year, today.month, today.day + 28)),
        in5,
      );
      // A sooner row is kept; the SK pick still wins.
      final soon = DateTime(today.year, today.month, today.day + 1);
      expect(resolve(first: soon), soon);
      expect(resolve(sk: DateTime(2027, 2, 2)), DateTime(2027, 2, 2));
    });

    test('+5 is always a candidate: a later ANC row does not push it', () {
      final today = DateTime.now();
      DateTime? resolve(DateTime first) =>
          VisitSummaryDetails.resolveStep3FollowUpDate(
            programmes: const {},
            isReferred: true,
            firstTimelineDate: first,
            assessmentTypes: const ['NCD', 'ANC'],
            ncdReferred: true,
          );
      // NABA gave only an ANC row, about four weeks out.
      expect(
        resolve(DateTime(today.year, today.month, today.day + 28)),
        in5,
      );
      // A sooner date from another programme is still kept.
      final soon = DateTime(today.year, today.month, today.day + 2);
      expect(resolve(soon), soon);
    });

    test('+5 adds calendar days', () {
      // 2026-03-29 is a DST change in many zones: still midnight, +5 days.
      expect(
        VisitSummaryDetails.ncdReferredNextVisitDate(
          DateTime(2026, 3, 27, 22, 30),
        ),
        DateTime(2026, 4, 1),
      );
    });

    test('Spice date: today + 5 at midnight', () {
      expect(
        VisitSummaryDetails.ncdReferredNextVisitDate(
          DateTime(2026, 12, 16, 15, 30),
        ),
        DateTime(2026, 12, 21),
      );
    });
  });
}
