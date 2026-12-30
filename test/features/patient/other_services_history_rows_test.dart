import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/patient/patient_context_screen.dart';

/// Communicable Diseases rows in the Care history sheet (Spice
/// MemberAssessmentHistoryAdapterUtil, OTHER_SERVICES).
void main() {
  Map<String, String> rows({
    Object? reasons,
    required bool referred,
    String? facility,
  }) =>
      Map.fromEntries(otherServicesHistoryRows(
        reasons: reasons,
        referred: referred,
        facilityKey: facility,
      ));

  test('referred, synced: reasons as sent, and the facility', () {
    expect(
      rows(
        reasons: 'Cough lasting more than 2 weeks, Rapid weight loss',
        referred: true,
        facility: 'TB Diagnostic Center',
      ),
      {
        OtherServicesStrings.reasonForReferral:
            'Cough lasting more than 2 weeks, Rapid weight loss',
        OtherServicesStrings.referredTo:
            OtherServicesStrings.facilityTbDiagnosticCenter,
      },
    );
  });

  test('referred, on the phone: JSON list of reasons', () {
    expect(
      rows(
        reasons: jsonEncode(['Eye problem']),
        referred: true,
        facility: 'PSP Camp',
      )[OtherServicesStrings.reasonForReferral],
      'Eye problem',
    );
  });

  test('referred without a picked facility shows --', () {
    expect(
      rows(reasons: 'Eye problem', referred: true, facility: '-1')[
          OtherServicesStrings.referredTo],
      '--',
    );
    expect(
      rows(reasons: 'Eye problem', referred: true)[
          OtherServicesStrings.referredTo],
      '--',
    );
  });

  test('not referred: Not Referred, no Referred To row', () {
    expect(rows(referred: false), {
      OtherServicesStrings.reasonForReferral: OtherServicesStrings.notReferred,
    });
  });

  group('Symptoms Reported (Leapwell)', () {
    Map<String, String> withAnswers(
      Map<String, dynamic> raw, {
      bool referred = false,
    }) =>
        Map.fromEntries(otherServicesHistoryRows(
          reasons: null,
          referred: referred,
          answers: raw,
        ));

    test('saved on the phone: the Yes answers, after the reason', () {
      final rows = otherServicesHistoryRows(
        reasons: null,
        referred: false,
        answers: {
          'screeningQuestions': {
            'osQ1Fever': 'Yes',
            'osQ8Convulsions': 'No',
          },
        },
      );
      expect(rows.map((e) => e.key), [
        OtherServicesStrings.reasonForReferral,
        OtherServicesStrings.symptomsReported,
      ]);
      expect(rows.last.value, 'Fever or body temperature above 100°F');
    });

    test('all No: None', () {
      expect(
        withAnswers({
          'screeningQuestions': {'osQ1Fever': 'No', 'osQ2Diarrhea': 'No'},
        })[OtherServicesStrings.symptomsReported],
        OtherServicesStrings.noSymptoms,
      );
    });

    test('inside other_services, or flat', () {
      final nested = withAnswers({
        'other_services': {
          'screeningQuestions': {'osQ2Diarrhea': 'Yes'},
        },
      });
      final flat = withAnswers({'osQ2Diarrhea': 'Yes'});
      expect(nested[OtherServicesStrings.symptomsReported],
          'Diarrhea or vomiting');
      expect(flat[OtherServicesStrings.symptomsReported],
          'Diarrhea or vomiting');
    });

    test('synced only (no answers): no row, as in Spice', () {
      expect(
        withAnswers({'osQ14OthersDescription': 'Ear pain'})
            .containsKey(OtherServicesStrings.symptomsReported),
        isFalse,
      );
    });
  });
}
