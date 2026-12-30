import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/clinical/other_services_referral.dart';

/// Spice OtherServicesReferralEvaluator: eight rules over the 14 Yes/No
/// screening answers.
void main() {
  OtherServicesReferralResult eval(Map<String, dynamic> yes) =>
      OtherServicesReferral.evaluate(
        {
          for (final id in OtherServicesReferral.questionIds) id: 'no',
          ...yes,
        },
        notReferredLabel: 'Not Referred',
      );

  test('all No: not referred, the one reason is the label', () {
    final r = eval({});
    expect(r.referred, isFalse);
    expect(r.matchedLogicIds, isEmpty);
    expect(r.facilityOptions, isEmpty);
    expect(r.reasons, ['Not Referred']);
    expect(r.message, OtherServicesMessage.notReferred);
  });

  test('cough over 2 weeks (L1): TB message, TB centre first', () {
    final r = eval({'osQ10CoughTwoWeeks': 'yes'});
    expect(r.matchedLogicIds, ['L1']);
    expect(r.facilityOptions, [
      OtherServicesReferral.tbDiagnosticCenter,
      OtherServicesReferral.upazilaHealthComplex,
    ]);
    expect(r.message, OtherServicesMessage.referTb);
    expect(r.reasons, ['Cough lasting more than 2 weeks']);
  });

  test('L1 also on weight loss with afternoon fever, not either alone', () {
    expect(eval({'osQ11WeightLoss': 'yes'}).referred, isFalse);
    expect(eval({'osQ12AfternoonFever': 'yes'}).referred, isFalse);
    expect(
      eval({'osQ11WeightLoss': 'yes', 'osQ12AfternoonFever': 'yes'})
          .matchedLogicIds,
      ['L1'],
    );
  });

  test('fever alone refers nobody; fever with cough is L3', () {
    expect(eval({'osQ1Fever': 'yes'}).referred, isFalse);
    final r = eval({'osQ1Fever': 'yes', 'osQ5Cough': 'yes'});
    expect(r.matchedLogicIds, ['L3']);
    expect(r.message, OtherServicesMessage.referredFurther);
  });

  test('rapid breathing with fever matches L2 and L3', () {
    final r = eval({'osQ7RapidBreathing': 'yes', 'osQ1Fever': 'yes'});
    expect(r.matchedLogicIds, ['L2', 'L3']);
    // Merged, first-seen order, no repeats.
    expect(r.facilityOptions, [
      OtherServicesReferral.upazilaHealthComplex,
      OtherServicesReferral.districtHospital,
      OtherServicesReferral.physician,
    ]);
  });

  test('diarrhoea (L5) offers community-level facilities first', () {
    expect(eval({'osQ2Diarrhea': 'yes'}).facilityOptions, [
      OtherServicesReferral.communityClinic,
      OtherServicesReferral.uhfwc,
      OtherServicesReferral.physician,
      OtherServicesReferral.upazilaHealthComplex,
      OtherServicesReferral.districtHospital,
    ]);
  });

  test('eye problem (L8) offers PSP Camp', () {
    expect(
      eval({'osQ13EyeProblem': 'yes'}).facilityOptions.first,
      OtherServicesReferral.pspCamp,
    );
  });

  test('convulsions and Others never refer on their own', () {
    expect(eval({'osQ8Convulsions': 'yes'}).referred, isFalse);
    expect(
      eval({'osQ14Others': 'yes', 'osQ14OthersDescription': 'Boils'})
          .referred,
      isFalse,
    );
  });

  test('when referred, every Yes is a reason, plus the Others text', () {
    final r = eval({
      'osQ3HeadacheFever': 'YES',
      'osQ8Convulsions': 'yes',
      'osQ14Others': 'yes',
      'osQ14OthersDescription': '  Boils  ',
    });
    expect(r.matchedLogicIds, ['L4']);
    expect(r.reasons, [
      'Headache and fever',
      'Convulsions/seizures with fever',
      'Boils',
    ]);
  });

  test('TB message wins whenever L1 is among the matches', () {
    final r = eval({'osQ2Diarrhea': 'yes', 'osQ10CoughTwoWeeks': 'yes'});
    expect(r.matchedLogicIds, ['L1', 'L5']);
    expect(r.message, OtherServicesMessage.referTb);
  });

  group('reportedSymptoms', () {
    List<String>? symptoms(Map<String, dynamic> a) =>
        OtherServicesReferral.reportedSymptoms(a, othersLabel: 'Others');

    test('a Yes that refers nobody still shows (fever alone)', () {
      final a = {
        for (final id in OtherServicesReferral.questionIds) id: 'no',
        'osQ1Fever': 'yes',
      };
      expect(eval(a).referred, isFalse);
      expect(symptoms(a), ['Fever or body temperature above 100°F']);
    });

    test('form order, and Others gives its description', () {
      expect(
        symptoms({
          'osQ13EyeProblem': 'Yes',
          'osQ2Diarrhea': 'yes',
          'osQ14Others': 'yes',
          'osQ14OthersDescription': 'Ear pain',
        }),
        ['Diarrhea or vomiting', 'Eye problem', 'Ear pain'],
      );
    });

    test('Others with no description gives the label', () {
      expect(symptoms({'osQ14Others': 'yes'}), ['Others']);
    });

    test('all No: empty', () {
      expect(
        symptoms({
          for (final id in OtherServicesReferral.questionIds) id: 'no',
        }),
        isEmpty,
      );
    });

    test('no answers (a synced visit): null', () {
      expect(symptoms({'osQ14OthersDescription': 'Ear pain'}), isNull);
      expect(symptoms(const {}), isNull);
    });
  });
}
