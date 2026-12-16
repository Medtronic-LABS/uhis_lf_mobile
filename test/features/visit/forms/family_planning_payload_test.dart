import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/form_config.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';
import 'package:uhis_next/features/visit/forms/unified_section_rules.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';

/// Family Planning (`FAMILY_PLANNING`) against Spice's
/// family_planning_form.json, AssessmentViewModel (rename to
/// `familyPlanning`), AssessmentStatusGenerator and the server's
/// FamilyPlanningDTO (LEAP-286).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> fp(Map<String, dynamic> values) =>
      UnifiedPayloadMapper.decompose(CanonicalVisitData(values), {
        'family_planning',
      }).single.details;

  group('assessmentDetails', () {
    test('matches FamilyPlanningDTO: string count, DOB, method list', () {
      expect(
        fp({
          // Spice's inputType 3 (phone) is stored as text, not a Double.
          'numberOfLivingChildren': 2,
          'ageOfLastChild': '2024-05-01',
          'desireForChildrenInFuture': 'yesAfter2Yrs',
          'familyPlanningMethods': 'pills',
        }),
        {
          'numberOfLivingChildren': '2',
          'ageOfLastChild': '2024-05-01T00:00:00+00:00',
          'desireForChildrenInFuture': 'yesAfter2Yrs',
          'familyPlanningMethods': ['pills'],
        },
      );
    });

    test('no age of last child when she has no living children', () {
      expect(
        fp({
          'numberOfLivingChildren': 0,
          'desireForChildrenInFuture': 'unsure',
          'familyPlanningMethods': 'none',
        }).containsKey('ageOfLastChild'),
        isFalse,
      );
    });
  });

  group('wire assessment', () {
    LocalAssessmentEntity entity(String method) => LocalAssessmentEntity(
      id: 'a1',
      referenceId: 328323,
      householdMemberLocalId: 1,
      memberId: '959762',
      householdId: '959768',
      patientId: '1',
      villageId: '204',
      assessmentType: 'FAMILY_PLANNING',
      assessmentDetails: jsonEncode({
        'numberOfLivingChildren': '1',
        'desireForChildrenInFuture': 'noMoreChildren',
        'familyPlanningMethods': [method],
      }),
      isReferred: false,
      referralStatus: 'Recovered',
      createdAt: DateTime.utc(2026, 12, 15, 6, 51, 36),
    );

    test('wrapped under familyPlanning, Recovered, no episode or visit no',
        () {
      final request = entity('iud').toApiRequest(provenance: null);
      final encounter = request['encounter'] as Map;

      expect(request['assessmentType'], 'FAMILY_PLANNING');
      expect(request['patientStatus'], 'Recovered');
      expect(encounter['referred'], false);
      expect(encounter.containsKey('pregnancyEpisodeId'), isFalse);
      expect(encounter.containsKey('visitNumber'), isFalse);
      expect(request['assessmentDetails'], {
        'familyPlanning': {
          'numberOfLivingChildren': '1',
          'desireForChildrenInFuture': 'noMoreChildren',
          'familyPlanningMethods': ['iud'],
        },
      });
    });

    test('status follows AssessmentStatusGenerator', () {
      Object? status(String m) =>
          (entity(m).toApiRequest(provenance: null)['encounter']
              as Map)['customStatus'];
      expect(status('condoms'), ['USING_MODERN_FP']);
      expect(status('none'), ['NOT_USING_MODERN_FP']);
    });
  });

  group('referral', () {
    test('FP is never referred, even on a referred visit', () {
      // Android has no FP referral; a referred FP row would make the
      // server open a FAMILY_PLANNING referral ticket.
      final r = UnifiedFormNotifier.referralForAssessment(
        assessmentType: 'FAMILY_PLANNING',
        visitReferred: true,
        visitReasons: const ['High BP'],
      );
      expect(r.isReferred, isFalse);
      expect(r.reasons, isNull);
    });

    test('PW stays never referred; other programmes take the visit referral',
        () {
      expect(
        UnifiedFormNotifier.referralForAssessment(
          assessmentType: 'PWPROFILE',
          visitReferred: true,
          visitReasons: const ['High BP'],
        ).isReferred,
        isFalse,
      );
      final ncd = UnifiedFormNotifier.referralForAssessment(
        assessmentType: 'NCD',
        visitReferred: true,
        visitReasons: const ['High BP'],
      );
      expect(ncd.isReferred, isTrue);
      expect(ncd.reasons, ['High BP']);
    });

    test('Step 3 Accept adds no referral keys to FP on a referred visit', () {
      // applyStep3Summary passes the visit's referral to every row.
      expect(
        VisitSummaryDetails.patchFor(
          assessmentType: 'FAMILY_PLANNING',
          isReferred: true,
          referralFacilityType: 'Community Clinic',
          referredSiteId: '42',
        ),
        isEmpty,
      );
    });
  });

  group('age of last child', () {
    test('is mandatory on the FP layout, as on Spice', () {
      final layouts =
          jsonDecode(
                File('assets/forms/layout_manifests.json').readAsStringSync(),
              )
              as List;
      final fpLayout = layouts.cast<Map>().firstWhere(
        (l) => l['formType'] == 'family_planning',
      );
      final ref = [
        for (final s in fpLayout['sections'] as List)
          for (final r in (s as Map)['fieldRefs'] as List)
            if (r is Map && r['id'] == 'ageOfLastChild') r,
      ].single;
      expect(ref['isMandatory'], isTrue);
    });

    test('shows only with 1+ living children (hidden is never required)',
        () async {
      final config = await FormConfig.load(rootBundle);
      bool visible(Object? children) => FieldVisibilityRules.isFieldVisible(
        field: config.fields['ageOfLastChild']!,
        data: CanonicalVisitData({'numberOfLivingChildren': ?children}),
        rulesByTargetId: config.visibilityRulesByTargetId,
        formType: 'family_planning',
      );
      expect(visible(null), isFalse);
      expect(visible('0'), isFalse);
      expect(visible('1'), isTrue);
      expect(visible('3'), isTrue);
    });
  });
}
