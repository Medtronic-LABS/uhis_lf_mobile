import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/assessment_repository.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/form_config.dart';
import 'package:uhis_next/features/visit/forms/form_type_resolver.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';
import 'package:uhis_next/features/visit/forms/unified_section_rules.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';

/// Communicable Diseases (`OTHER_SERVICES`) against Spice's
/// other_services_workflow_form.json, FormResultComposer and the
/// fhir-mapper's createOtherServicesAssessment.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the programme opens the other_services form', () {
    expect(FormTypeResolver.resolve(['otherServices']), ['other_services']);
    expect(Programme.fromTag('OTHER_SERVICES'), Programme.otherServices);
    expect(Programme.otherServices.wireTag, 'OTHER_SERVICES');
  });

  group('form', () {
    test('14 mandatory questions, then the Others description', () async {
      final config = await FormConfig.load(rootBundle);
      final ids = [
        for (final s in config.forms['other_services']!)
          for (final f in s.fieldRefs) f.id,
      ];
      expect(ids.length, 15);
      expect(ids.last, 'osQ14OthersDescription');
      expect(
        config.fields['osQ14OthersDescription']!.maxLength,
        250,
      );
    });

    test('the description shows only when Others is Yes', () async {
      final config = await FormConfig.load(rootBundle);
      bool visible(String? others) => FieldVisibilityRules.isFieldVisible(
            field: config.fields['osQ14OthersDescription']!,
            data: CanonicalVisitData({'osQ14Others': ?others}),
            rulesByTargetId: config.visibilityRulesByTargetId,
            formType: 'other_services',
          );
      expect(visible(null), isFalse);
      expect(visible('no'), isFalse);
      expect(visible('yes'), isTrue);
    });
  });

  group('assessmentDetails', () {
    Map<String, dynamic> details(Map<String, dynamic> values) =>
        UnifiedPayloadMapper.decompose(CanonicalVisitData(values), {
          'other_services',
        }).single.details;

    test('answers under screeningQuestions', () {
      final d = details({
        'osQ1Fever': 'yes',
        'osQ2Diarrhea': 'no',
        'osQ14Others': 'yes',
        'osQ14OthersDescription': ' Boils ',
        'unrelatedField': 'x',
      });
      expect(d, {
        'screeningQuestions': {
          'osQ1Fever': 'yes',
          'osQ2Diarrhea': 'no',
          'osQ14Others': 'yes',
          'osQ14OthersDescription': 'Boils',
        },
      });
    });

    test('a stale description is dropped when Others is No', () {
      final d = details({
        'osQ14Others': 'no',
        'osQ14OthersDescription': 'typed before switching to No',
      });
      expect(
        (d['screeningQuestions'] as Map).containsKey('osQ14OthersDescription'),
        isFalse,
      );
    });
  });

  group('wire assessment', () {
    LocalAssessmentEntity entity({
      required bool referred,
      String? otherDetails,
    }) =>
        LocalAssessmentEntity(
          id: 'a1',
          referenceId: 1,
          householdMemberLocalId: 1,
          memberId: 'm1',
          householdId: 'h1',
          patientId: 'p1',
          villageId: '204',
          assessmentType: 'OTHER_SERVICES',
          assessmentDetails: jsonEncode({
            'screeningQuestions': {'osQ10CoughTwoWeeks': 'yes'},
          }),
          isReferred: referred,
          referralStatus: referred ? 'Referred' : null,
          referredReasons: jsonEncode(
            referred
                ? ['Cough lasting more than 2 weeks', 'Rapid weight loss']
                : ['Not Referred'],
          ),
          otherDetails: otherDetails,
          createdAt: DateTime.utc(2026, 12, 29, 6),
        );

    test('wrapped under other_services; no customStatus', () {
      final r = entity(
        referred: true,
        otherDetails: jsonEncode({'referralFacilityType': 'UHFWC'}),
      ).toApiRequest(provenance: null);
      expect(r['assessmentType'], 'OTHER_SERVICES');
      expect(r['assessmentDetails'], {
        'other_services': {
          'screeningQuestions': {'osQ10CoughTwoWeeks': 'yes'},
        },
      });
      expect(r['patientStatus'], 'Referred');
      expect(
        r['referredReasons'],
        'Cough lasting more than 2 weeks, Rapid weight loss',
      );
      expect(r['summary'], {'referralFacilityType': 'UHFWC'});
      expect((r['encounter'] as Map)['customStatus'], isNull);
    });

    test('not referred syncs as Recovered with "Not Referred"', () {
      final r = entity(referred: false).toApiRequest(provenance: null);
      expect(r['patientStatus'], 'Recovered');
      expect(r['referredReasons'], 'Not Referred');
      expect(r.containsKey('summary') && r['summary'] != null, isFalse);
    });
  });

  group('Step 3 summary patch', () {
    Map<String, dynamic> patch({
      required bool referred,
      String? picked,
    }) =>
        VisitSummaryDetails.patchFor(
          assessmentType: 'OTHER_SERVICES',
          nextVisitDate: DateTime(2027, 1, 5),
          isReferred: referred,
          referralFacilityType: 'visit-wide-facility',
          referredSiteId: 'site-1',
          otherServicesFacilityType: picked,
        );

    test('only its own picked facility; no date or site id', () {
      expect(
        patch(referred: true, picked: 'PSP Camp'),
        {'referralFacilityType': 'PSP Camp'},
      );
    });

    test('nothing when not referred or nothing picked', () {
      expect(patch(referred: false, picked: 'PSP Camp'), isEmpty);
      expect(patch(referred: true), isEmpty);
    });

    test('a Communicable Diseases-only visit schedules no follow-up', () {
      expect(
        VisitSummaryDetails.shouldScheduleStep3FollowUp(
          programmes: {Programme.otherServices},
          isReferred: true,
          assessmentTypes: ['OTHER_SERVICES'],
        ),
        isFalse,
      );
      expect(
        VisitSummaryDetails.shouldScheduleStep3FollowUp(
          programmes: {Programme.otherServices, Programme.ncd},
          isReferred: true,
          assessmentTypes: ['OTHER_SERVICES', 'NCD'],
        ),
        isTrue,
      );
    });
  });

  group('done today (Spice hides the service)', () {
    final now = DateTime(2026, 12, 29, 10);

    test('a visit earlier today counts', () {
      expect(
        AssessmentRepository.anyVisitToday([DateTime(2026, 12, 29, 0, 5)], now),
        isTrue,
      );
    });

    test('yesterday late evening does not', () {
      expect(
        AssessmentRepository.anyVisitToday(
          [DateTime(2026, 12, 28, 23, 59)],
          now,
        ),
        isFalse,
      );
      expect(AssessmentRepository.anyVisitToday(const [], now), isFalse);
    });
  });

  test('the form divider is labelled Communicable Diseases, not the id', () {
    // Before, the label fell back to formType.toUpperCase(): OTHER_SERVICES.
    expect(
      UnifiedFormStrings.programmeBadgeLabel('other_services'),
      'Communicable Diseases',
    );
  });
}
