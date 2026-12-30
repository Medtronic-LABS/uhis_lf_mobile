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
}
