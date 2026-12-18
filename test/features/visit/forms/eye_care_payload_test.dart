import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';

/// Eye care against Spice's (UHIS SK_API_Payloads 12_eyecare /
/// 13_eyecare_with_glasses and QA DATA_COMPARISON_REPORT §11.14).
void main() {
  LocalAssessmentEntity entity({String? otherDetails}) =>
      LocalAssessmentEntity(
        id: 'e1',
        householdMemberLocalId: 1,
        patientId: 'p1',
        assessmentType: 'EYE_CARE',
        assessmentDetails: jsonEncode({
          'eyeCare': {
            'eyeTestOutcomes': ['presbyopia'],
            'haveTheGlassesBeenSold': 'yes',
            'glassPower': '1.5',
          },
          'generalInformation': <String, dynamic>{},
        }),
        otherDetails: otherDetails,
      );

  test('wire type is EYE_CARE; details stay under eye_care', () {
    // Spice saves menu.uppercase(): the backend only matches EYE_CARE.
    final request = entity().toApiRequest(provenance: null);
    expect(request['assessmentType'], 'EYE_CARE');
    final details = request['assessmentDetails'] as Map;
    expect(details.keys, ['eye_care']);
    expect((details['eye_care'] as Map)['eyeCare'], {
      'eyeTestOutcomes': ['presbyopia'],
      'haveTheGlassesBeenSold': 'yes',
      'glassPower': '1.5',
    });
  });

  test('summary: organisation site and "-1" facility type', () {
    final summary = UnifiedFormNotifier.eyeCareSummary('981');
    expect(summary, {'referredSite': '981', 'referralFacilityType': '-1'});
    final request = entity(otherDetails: jsonEncode(summary))
        .toApiRequest(provenance: null);
    expect(request['summary'], {
      'referredSite': '981',
      'referralFacilityType': '-1',
    });
  });

  test('summary without an organisation still sends "-1"', () {
    expect(UnifiedFormNotifier.eyeCareSummary(null), {
      'referralFacilityType': '-1',
    });
    expect(UnifiedFormNotifier.eyeCareSummary(''), {
      'referralFacilityType': '-1',
    });
  });

  test('never referred, even when another programme refers', () {
    final row = UnifiedFormNotifier.referralForAssessment(
      assessmentType: 'EYE_CARE',
      referral: const VisitReferral(
        referred: true,
        reasons: ['Overdue vaccine'],
        referredBy: {'EYE_CARE'},
        reasonsByType: {
          'EYE_CARE': ['Overdue vaccine'],
        },
      ),
    );
    expect(row.isReferred, isFalse);
    expect(row.reasons, isNull);

    // Step 3 referral (e.g. EPI overdue) must not stamp a facility on it.
    final patch = VisitSummaryDetails.patchFor(
      assessmentType: 'EYE_CARE',
      isReferred: true,
      referralFacilityType: 'upazila',
      referredSiteId: '55',
    );
    expect(patch.containsKey('referralFacilityType'), isFalse);
    expect(patch.containsKey('referredSiteId'), isFalse);
  });
}
