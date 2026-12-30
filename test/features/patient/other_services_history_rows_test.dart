import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/patient/member_detail_repository.dart';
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

    test('referred: no row, the reasons already list the Yes answers', () {
      final rows = Map.fromEntries(otherServicesHistoryRows(
        reasons: 'Diarrhea or vomiting, Eye problem',
        referred: true,
        facilityKey: 'Physician',
        answers: {
          'screeningQuestions': {
            'osQ2Diarrhea': 'Yes',
            'osQ13EyeProblem': 'Yes',
          },
        },
      ));
      expect(
        rows.containsKey(OtherServicesStrings.symptomsReported),
        isFalse,
      );
    });

    test('synced only (no answers): no row, as in Spice', () {
      expect(
        withAnswers({'osQ14OthersDescription': 'Ear pain'})
            .containsKey(OtherServicesStrings.symptomsReported),
        isFalse,
      );
    });
  });

  group('Care history list row', () {
    MemberAssessment visit({String? notes, String? status}) =>
        MemberAssessment(
          id: 'os-1',
          type: 'OTHER_SERVICES',
          date: DateTime(2026, 12, 30, 9),
          status: status,
          notes: notes,
          rawJson: {
            'referralStatus': ?status,
            'referralReason': ?notes,
          },
        );

    test('shows the service name, not a made-up past illness', () {
      final row = timelineSummaryFor(visit(
        notes: 'Diarrhea or vomiting, Fever or body temperature above 100°F',
        status: 'Referred',
      ));
      expect(row.emoji, '🦠');
      expect(row.title, ProgrammeLabels.of(Programme.otherServices));
      expect(row.description, isNull);
      expect(row.badge, isNull);
    });

    test('not referred: the service name too', () {
      final row = timelineSummaryFor(visit(notes: 'Not Referred'));
      expect(row.title, ProgrammeLabels.of(Programme.otherServices));
      expect(row.description, isNull);
    });
  });
}
