import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';

/// Eye care against Spice's (UHIS SK_API_Payloads 12_eyecare /
/// 13_eyecare_with_glasses and QA DATA_COMPARISON_REPORT §11.14).
void main() {
  LocalAssessmentEntity entity({
    String? otherDetails,
    String type = 'EYE_CARE',
  }) =>
      LocalAssessmentEntity(
        id: 'e1',
        householdMemberLocalId: 1,
        patientId: 'p1',
        assessmentType: type,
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
    final summary = VisitSummaryDetails.eyeCareSummary('981');
    expect(summary, {'referredSite': '981', 'referralFacilityType': '-1'});
    final request = entity(otherDetails: jsonEncode(summary))
        .toApiRequest(provenance: null);
    expect(request['summary'], {
      'referredSite': '981',
      'referralFacilityType': '-1',
    });
  });

  test('summary without an organisation still sends "-1"', () {
    expect(VisitSummaryDetails.eyeCareSummary(null), {
      'referralFacilityType': '-1',
    });
    expect(VisitSummaryDetails.eyeCareSummary(''), {
      'referralFacilityType': '-1',
    });
  });

  test('never referred, even when another programme refers', () {
    // Child immunisation refers this visit (overdue vaccine); eye care is
    // on the same visit and must stay unreferred.
    const referral = VisitReferral(
      referred: true,
      reasons: ['Overdue vaccine'],
      referredBy: {'CHILD_IMMUNIZATION'},
      reasonsByType: {
        'CHILD_IMMUNIZATION': ['Overdue vaccine'],
      },
    );
    final epi = UnifiedFormNotifier.referralForAssessment(
      assessmentType: 'CHILD_IMMUNIZATION',
      referral: referral,
    );
    expect(epi.isReferred, isTrue);
    final row = UnifiedFormNotifier.referralForAssessment(
      assessmentType: 'EYE_CARE',
      referral: referral,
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

  test('never referred under any spelling of eye care', () {
    const referral = VisitReferral(
      referred: true,
      reasons: ['x'],
      referredBy: {'eye_care', 'EYECARE', 'EYE'},
      reasonsByType: {},
    );
    for (final t in ['eye_care', 'EYECARE', 'EYE', 'Eye_Care']) {
      expect(VisitSummaryDetails.isNeverReferred(t), isTrue, reason: t);
      expect(
        UnifiedFormNotifier.referralForAssessment(
          assessmentType: t,
          referral: referral,
        ).isReferred,
        isFalse,
        reason: t,
      );
      expect(
        VisitSummaryDetails.patchFor(
          assessmentType: t,
          isReferred: true,
          referralFacilityType: 'upazila',
          referredSiteId: '55',
        ),
        isEmpty,
        reason: t,
      );
    }
    expect(VisitSummaryDetails.isNeverReferred('NCD'), isFalse);
    expect(VisitSummaryDetails.isNeverReferred('FP'), isTrue);
  });

  // After #814 merged: its PNC mother facility rule and eye care's
  // never-referred rule share patchFor.
  test('PNC mother + eye care: only the PNC row gets the facility', () {
    Map<String, dynamic> patch(String type) => VisitSummaryDetails.patchFor(
          assessmentType: type,
          isReferred: true,
          referralFacilityType: 'upazila',
          referredSiteId: '55',
        );
    expect(patch('PNC_MOTHER'), {'referralFacilityType': 'upazila'});
    expect(patch('EYE_CARE'), isEmpty);
    expect(patch('eye care'), isEmpty);
  });

  group('rows saved before this fix', () {
    test('lowercase eye_care goes out as EYE_CARE with "-1"', () {
      final request = entity(
        type: 'eye_care',
        otherDetails: jsonEncode({'referredSite': '981'}),
      ).toApiRequest(provenance: null);
      expect(request['assessmentType'], 'EYE_CARE');
      expect(request['summary'], {
        'referredSite': '981',
        'referralFacilityType': '-1',
      });
    });

    test('no summary at all still sends "-1"', () {
      final request = entity(type: 'eye_care').toApiRequest(provenance: null);
      expect(request['summary'], {'referralFacilityType': '-1'});
    });

    // PR #817 review: a combined-visit row saved before the fix may carry
    // a Step 3 facility. Eye care is never referred, so it is dropped.
    test('a Step 3 facility on an old row is replaced by "-1"', () {
      final request = entity(
        otherDetails: jsonEncode({
          'referredSite': '981',
          'referralFacilityType': 'upazila',
          'referredSiteId': '55',
          'nextVisitDate': '2026-12-20T00:00:00+00:00',
        }),
      ).toApiRequest(provenance: null);
      expect(request['summary'], {
        'referredSite': '981',
        'referralFacilityType': '-1',
      });
    });

    test('Step 3 stamps no next visit date for any eye care spelling', () {
      for (final t in ['EYE_CARE', 'EYECARE', 'eye care', 'EYE']) {
        expect(
          VisitSummaryDetails.patchFor(
            assessmentType: t,
            nextVisitDate: DateTime(2026, 12, 20),
            isReferred: false,
          ),
          isEmpty,
          reason: t,
        );
      }
    });

    test('every eye care spelling goes out as EYE_CARE under eye_care', () {
      for (final t in ['EYE_CARE', 'eye_care', 'EYECARE', 'EyeCare', 'EYE',
          'eye care']) {
        final request = entity(type: t).toApiRequest(provenance: null);
        expect(request['assessmentType'], 'EYE_CARE', reason: t);
        final details = request['assessmentDetails'] as Map;
        expect(details.keys, ['eye_care'], reason: t);
        expect(request['summary'], {'referralFacilityType': '-1'}, reason: t);
      }
    });

    test('other types are not given a summary', () {
      final request = LocalAssessmentEntity(
        id: 'n1',
        householdMemberLocalId: 1,
        patientId: 'p1',
        assessmentType: 'NCD',
        assessmentDetails: '{}',
      ).toApiRequest(provenance: null);
      expect(request.containsKey('summary'), isFalse);
    });
  });
}
