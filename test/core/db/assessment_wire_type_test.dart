import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';

/// Every assessmentType Leapwell pushes must be one the backend's
/// exact-match switch accepts (fhir-mapper AssessmentServiceImpl
/// createAssessment, Constants.*). An unknown type is accepted by sync but
/// saves nothing on the server, so nothing on the device shows the loss.
void main() {
  // Source: Spice backend fhir-mapper
  // assessment/service/impl/AssessmentServiceImpl.java, createAssessment
  // `switch (assessmentType)` on Constants.* (checked 2026-12-18;
  // OTHER_SERVICES on upstream/uhis-dev 2026-12-22). Update
  // this set when that switch changes.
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
    'OTHER_SERVICES',
    'OTHER_SYMPTOMS',
    'PNC_MOTHER',
    'PNC_NEONATE',
    'PREGNANCYOUTCOME',
    'PWPROFILE',
    'TB',
  };

  // Aliases _wireType accepts, beyond the literal types found in lib/ below.
  const storedTypes = [
    'ANC',
    'CATARACT',
    'CHILDHOOD_VISIT',
    'CHILD_MENU',
    'CHILD_IMMUNIZATION',
    'EYE_CARE',
    'eye_care',
    'EYECARE',
    'EYE',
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

  // Every literal `assessmentType: '…'` in lib/ (the mapper's payloads and
  // the other save paths), so a new type is checked without editing a list.
  test('every assessment type saved in lib/ is a backend type', () {
    final pattern = RegExp(r"assessmentType: '([A-Za-z_]+)'");
    final found = <String>{
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File && f.path.endsWith('.dart'))
          for (final m in pattern.allMatches(f.readAsStringSync()))
            m.group(1)!,
    };
    // Guards the scan itself: it must see the mapper's types.
    expect(found, containsAll(['ANC', 'NCD', 'CHILDHOOD_VISIT', 'ICCM']));
    for (final type in found) {
      final request = LocalAssessmentEntity(
        id: 'w-$type',
        householdMemberLocalId: 1,
        patientId: 'p1',
        assessmentType: type,
        assessmentDetails: '{}',
      ).toApiRequest(provenance: null);
      expect(backendTypes, contains(request['assessmentType']), reason: type);
    }
  });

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
