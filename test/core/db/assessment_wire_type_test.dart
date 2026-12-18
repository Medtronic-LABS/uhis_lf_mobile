import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';

/// Every assessmentType Leapwell pushes must be one the backend's
/// exact-match switch accepts (fhir-mapper AssessmentServiceImpl
/// createAssessment, Constants.*). An unknown type is accepted by sync but
/// saves nothing on the server, so nothing on the device shows the loss.
void main() {
  const backendTypes = {
    'ANC',
    'CATARACT',
    'CBS',
    'CHILD_IMMUNIZATION',
    'CHILDHOOD_VISIT',
    'EYE_CARE',
    'FAMILY_PLANNING',
    'ICCM',
    'NCD',
    'OTHER_SYMPTOMS',
    'PNC_MOTHER',
    'PNC_NEONATE',
    'PREGNANCYOUTCOME',
    'PWPROFILE',
    'TB',
  };

  // Types UnifiedPayloadMapper stores, plus the aliases _wireType accepts.
  // EYE_CARE is left out here: LEAP-292 (#817) fixes it.
  const storedTypes = [
    'ANC',
    'CATARACT',
    'CHILDHOOD_VISIT',
    'CHILD_MENU',
    'CHILD_IMMUNIZATION',
    'FAMILY_PLANNING',
    'FP',
    'ICCM',
    'IMCI',
    'NCD',
    'PNC_MOTHER',
    'PNC_NEONATE',
    'PNC_CHILD',
    'PREGNANCY_OUTCOME',
    'PREGNANCYOUTCOME',
    'PWPROFILE',
    'TB',
  ];

  for (final type in storedTypes) {
    test('$type is pushed as a backend type', () {
      final request = LocalAssessmentEntity(
        id: 'w-$type',
        householdMemberLocalId: 1,
        patientId: 'p1',
        assessmentType: type,
        assessmentDetails: jsonEncode(<String, dynamic>{}),
      ).toApiRequest(provenance: null);
      expect(backendTypes, contains(request['assessmentType']));
    });
  }

  test('child visit and ICCM use Spice\'s uppercased menu ids', () {
    String wire(String t) => LocalAssessmentEntity(
          id: 'w',
          householdMemberLocalId: 1,
          patientId: 'p1',
          assessmentType: t,
          assessmentDetails: '{}',
        ).toApiRequest(provenance: null)['assessmentType'] as String;
    expect(wire('CHILDHOOD_VISIT'), 'CHILDHOOD_VISIT');
    expect(wire('ICCM'), 'ICCM');
  });
}
