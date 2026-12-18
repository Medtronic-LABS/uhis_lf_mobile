import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';

/// Pregnancy outcome (`PREGNANCYOUTCOME`) against Spice's
/// pregnancy_outcome_workflow_form.json and
/// ReferralResultGenerator.calculatePregnancyOutcomeStatus.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> po(Map<String, dynamic> values) =>
      UnifiedPayloadMapper.decompose(CanonicalVisitData(values), {
        'pregnancyOutcome',
      }).single.details;

  group('assessmentDetails', () {
    test('ANC visits with other providers is text, birth counts doubles', () {
      // Spice: ancVisitsOtherProviders is inputType 3 (phone), kept as the
      // typed text; liveBirthNumbers is inputType 2 (number), a Double.
      final d = po({
        'ancVisitsOtherProviders': 3,
        'deliveryOutcomeType': 'liveBirth',
        'liveBirthNumbers': 1,
        'stillbirthNumbers': 0,
      });
      expect(d['ancServicesBirthPreparedness'], {
        'ancVisitsOtherProviders': '3',
      });
      final outcomes = d['deliveryOutcomes'] as Map;
      expect(outcomes['liveBirthNumbers'], 1.0);
      expect(outcomes['stillbirthNumbers'], 0.0);
    });

    test('a non-finite ANC visit count is left out, not thrown on', () {
      final d = po({
        'ancVisitsOtherProviders': double.nan,
        'deliveryOutcomeType': 'liveBirth',
      });
      expect(d.containsKey('ancServicesBirthPreparedness'), isFalse);
    });

    test('ANC visits text: 3.0 and " 3 " both send "3"', () {
      Object? visits(Object v) =>
          (po({'ancVisitsOtherProviders': v})['ancServicesBirthPreparedness']
              as Map)['ancVisitsOtherProviders'];
      expect(visits(3.0), '3');
      expect(visits(' 3 '), '3');
      expect(visits(0), '0');
    });
  });

  group('referral', () {
    // PNC referred on the same delivery visit.
    const visit = VisitReferral(
      referred: true,
      reasons: ['High risk mother - PNC Visit  1'],
      referredBy: {'PNC_MOTHER'},
      reasonsByType: {
        'PNC_MOTHER': ['High risk mother - PNC Visit  1'],
      },
    );

    test('PO always sends Family Planning Consult, never referred', () {
      for (final type in ['PREGNANCY_OUTCOME', 'PREGNANCYOUTCOME']) {
        final row = UnifiedFormNotifier.referralForAssessment(
          assessmentType: type,
          referral: visit,
        );
        expect(row.isReferred, isFalse, reason: type);
        expect(row.reasons, ['Family Planning Consult'], reason: type);
      }
      // The PNC row keeps its own referral.
      final pnc = UnifiedFormNotifier.referralForAssessment(
        assessmentType: 'PNC_MOTHER',
        referral: visit,
      );
      expect(pnc.isReferred, isTrue);
    });

    test('Step 3 never stamps a referral facility on PO', () {
      // Spice calculateOtherDetails: no Referred status, no summary.
      expect(
        VisitSummaryDetails.patchFor(
          assessmentType: 'PREGNANCYOUTCOME',
          nextVisitDate: DateTime(2026, 12, 20),
          isReferred: true,
          referralFacilityType: 'uhfwc',
          referredSiteId: '12',
        ),
        isEmpty,
      );
    });
  });
}
