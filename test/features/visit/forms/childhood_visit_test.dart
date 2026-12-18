import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/childhood_visit.dart';
import 'package:uhis_next/features/visit/forms/form_config.dart';
import 'package:uhis_next/features/visit/forms/rmnch_referral_facility.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';

import '../../../helpers/fake_form_deps.dart';

void main() {
  group('ChildhoodVisit', () {
    test('age bands match Spice exclusive if/else', () {
      expect(ChildhoodVisit.fieldVisible('hrsBreastFed', 0), isTrue);
      expect(ChildhoodVisit.fieldVisible('hrsBreastFed', 3), isTrue);
      expect(ChildhoodVisit.fieldVisible('hrsBreastFed', 4), isFalse);

      expect(ChildhoodVisit.fieldVisible('monthAdditionalFeedGiven', 7), isTrue);
      expect(ChildhoodVisit.fieldVisible('monthAdditionalFeedGiven', 11), isTrue);
      expect(ChildhoodVisit.fieldVisible('monthAdditionalFeedGiven', 6), isFalse);
      expect(ChildhoodVisit.fieldVisible('monthAdditionalFeedGiven', 12), isFalse);

      expect(ChildhoodVisit.fieldVisible('childBreastFeeding', 12), isTrue);
      expect(ChildhoodVisit.fieldVisible('receivedVaccine', 18), isFalse);
      expect(ChildhoodVisit.fieldVisible('receivedVaccine', 19), isTrue);
      expect(ChildhoodVisit.fieldVisible('childFeedLast24Hrs', 18), isTrue);
      expect(ChildhoodVisit.fieldVisible('childFeedLast24Hrs', 19), isFalse);
    });

    test('nextVisitDate matches Spice first-match when branches', () {
      final birth = DateTime(2025, 1, 15);
      // age 4 → +5 months (0..4 wins over 4..5)
      final at4 = ChildhoodVisit.nextVisitDate(ageInMonths: 4, birthDate: birth)!;
      expect(at4, DateTime(2025, 6, 15));
      final at5 = ChildhoodVisit.nextVisitDate(ageInMonths: 5, birthDate: birth)!;
      expect(at5, DateTime(2025, 10, 15));
      expect(
        ChildhoodVisit.nextVisitDate(ageInMonths: 16, birthDate: birth),
        isNull,
      );
    });

    test('weight ranges by age', () {
      expect(ChildhoodVisit.weightRangeKg(2), (1.1, 9.0));
      expect(ChildhoodVisit.weightRangeKg(10), (4.0, 15.0));
      expect(ChildhoodVisit.weightRangeKg(20), (6.0, 25.0));
    });

    test('childIllnessType wire ids match UHIS Symptoms entity table', () {
      expect(ChildhoodVisit.allChildIllnessOptionIds, hasLength(14));
      expect(ChildhoodVisit.allChildIllnessOptionIds.first, 'diarrhea');
      expect(ChildhoodVisit.allChildIllnessOptionIds.last, 'other');
    });

    test('childIllnessType age filter matches Spice AssessmentRMNCHFragment', () {
      final infant = ChildhoodVisit.childIllnessOptionIdsForAge(12);
      expect(infant, contains('diarrhea'));
      expect(infant, contains('pneumonia'));
      expect(infant, isNot(contains('cannotStandWalk')));

      final older = ChildhoodVisit.childIllnessOptionIdsForAge(24);
      expect(older, contains('cannotStandWalk'));
      expect(older, isNot(contains('convulsion')));
    });
  });

  group('UnifiedPayloadMapper childhood visit', () {
    test('pncChild emits CHILDHOOD_VISIT with Spice field ids', () {
      final data = CanonicalVisitData({
        'congenitalDefect': 'no',
        'weight': 6.5,
        'childFeedLast24Hrs': ['mothersBreastMilk'],
        'anyIllness': 'no',
      });
      final payloads = UnifiedPayloadMapper.decompose(data, {'pncChild'});
      expect(payloads, hasLength(1));
      expect(payloads.single.assessmentType, 'CHILDHOOD_VISIT');
      expect(payloads.single.details['weight'], 6.5);
      expect(payloads.single.details['congenitalDefect'], 'no');
      expect(payloads.single.details.containsKey('childWeight'), isFalse);
    });

    test('delivery visit does not emit CHILDHOOD_VISIT for seeded pncChild', () {
      final payloads = UnifiedPayloadMapper.decompose(
        const CanonicalVisitData({'deliveryOutcomeType': 'liveBirth'}),
        {'pregnancyOutcome', 'pncMother', 'pncChild'},
      );
      expect(
        payloads.map((p) => p.assessmentType),
        isNot(contains('CHILDHOOD_VISIT')),
      );
      expect(
        payloads.map((p) => p.assessmentType),
        isNot(contains('PNC_NEONATE')),
      );
    });

    test('pncNeonatal still emits PNC_NEONATE', () {
      final payloads = UnifiedPayloadMapper.decompose(
        const CanonicalVisitData({'isChildAlive': 'yes', 'childWeight': 3.2}),
        {'pncNeonatal'},
      );
      expect(payloads.single.assessmentType, 'PNC_NEONATE');
      expect(payloads.single.details['childWeight'], 3.2);
    });

    test('visitNo travels in details and lands on encounter.visitNumber', () {
      final details = UnifiedPayloadMapper.decompose(
        const CanonicalVisitData({
          'childVisitNumber': 3,
          'congenitalDefect': 'no',
        }),
        {'pncChild'},
      ).single.details;
      expect(details['visitNo'], 3);

      final request = LocalAssessmentEntity(
        id: 'c1',
        householdMemberLocalId: 7,
        assessmentType: 'CHILDHOOD_VISIT',
        assessmentDetails: jsonEncode(details),
      ).toApiRequest(provenance: null);

      expect(request['assessmentType'], 'CHILDHOOD_VISIT');
      expect(request['assessmentDetails']['pncChild']['visitNo'], 3);
      expect(request['encounter']['visitNumber'], 3);
    });

    test('childhood visit syncs without customStatus (no Spice branch)', () {
      final request = LocalAssessmentEntity(
        id: 'c2',
        householdMemberLocalId: 7,
        assessmentType: 'CHILDHOOD_VISIT',
        assessmentDetails: jsonEncode({'visitNo': 1}),
        isReferred: true,
        referralStatus: 'Referred',
      ).toApiRequest(provenance: null);

      expect(request['encounter'].containsKey('customStatus'), isFalse);
    });
  });

  group('Childhood visit labels', () {
    test('layout leaves labels to field_library (Spice question titles)',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final config = await FormConfig.load(rootBundle);
      final refs = config.forms['pncChild']!
          .expand((s) => s.fieldRefs)
          .toList();

      expect(refs.every((r) => r.fieldName == null), isTrue);
      expect(
        config.fields['hrsBreastFed']!.label,
        'Within how many hours after birth was breastfed?',
      );
      expect(config.fields['anyIllness']!.label, 'Any Illness/Complications');
      expect(
        config.fields['childIllnessType']!.label,
        'If any complication, specify',
      );
    });
  });

  group('Spice childhood referral and summary (LEAP-294)', () {
    test('referred: "Childhood Visit Signs - Childhood Visit  N"', () {
      // Spice ReferralResultGenerator + updateVisitCount: two spaces.
      expect(
        ChildhoodVisit.referredReasons(referred: true, visitNo: 3),
        ['Childhood Visit Signs - Childhood Visit  3'],
      );
    });

    test('not referred: visit label alone, still sent', () {
      expect(
        ChildhoodVisit.referredReasons(referred: false, visitNo: 1),
        ['Childhood Visit  1'],
      );
      expect(
        ChildhoodVisit.referredReasons(referred: false),
        ['Childhood Visit'],
      );
    });

    test('summary: referred → default facility id, else none', () {
      // Spice calculateOtherDetails at save; the child summary screen adds
      // nothing (picker and date hidden).
      expect(
        ChildhoodVisit.summary(
          referred: true,
          defaultSiteId: '981',
          nextVisitDate: '2027-03-01T00:00:00+00:00',
        ),
        {
          'nextVisitDate': '2027-03-01T00:00:00+00:00',
          'referralFacilityType': '981',
        },
      );
      expect(
        ChildhoodVisit.summary(referred: true),
        {'referralFacilityType': '-1'},
      );
      expect(
        ChildhoodVisit.summary(
          referred: false,
          defaultSiteId: '981',
          nextVisitDate: '2027-03-01T00:00:00+00:00',
        ),
        {'nextVisitDate': '2027-03-01T00:00:00+00:00'},
      );
      expect(ChildhoodVisit.summary(referred: false), isNull);
      // An empty default site id is missing, as null.
      expect(
        ChildhoodVisit.summary(referred: true, defaultSiteId: ''),
        {'referralFacilityType': '-1'},
      );
      // PR #818 review: blank is missing too, and a real id goes out trimmed.
      expect(
        ChildhoodVisit.summary(referred: true, defaultSiteId: '  '),
        {'referralFacilityType': '-1'},
      );
      expect(
        ChildhoodVisit.summary(referred: true, defaultSiteId: ' 981 '),
        {'referralFacilityType': '981'},
      );
    });

    test('childReferral "yes" with stray spaces or case still refers', () {
      for (final v in ['yes ', ' Yes', 'YES']) {
        final r = buildTestNotifier(
          draftDao: FakeAssessmentDraftDao(),
          activeFormTypes: const ['pncChild'],
        )
          ..updateField('childReferral', v)
          ..updateField('childVisitNumber', 2);
        final ref = r.computeReferralForTesting();
        expect(ref.referredBy, contains('CHILDHOOD_VISIT'), reason: v);
        expect(
          ref.reasons,
          ['Childhood Visit Signs - Childhood Visit  2'],
          reason: v,
        );
      }
    });

    test('unreferred child label stays off the visit-level reasons', () {
      // PNC mother referred (high BP), child not referred, on one visit.
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['pncMother', 'pncChild'],
      )
        ..updateField('systolic', 170)
        ..updateField('diastolic', 115)
        ..updateField('childReferral', 'no')
        ..updateField('childVisitNumber', 2);
      final r = n.computeReferralForTesting();
      expect(r.referred, isTrue, reason: '${r.reasons}');
      expect(r.referredBy, isNot(contains('CHILDHOOD_VISIT')));
      // Not a referral reason for the visit (Step 3 card, local referral)…
      expect(r.reasons.any((x) => x.startsWith('Childhood Visit')), isFalse);
      // …but still the child row's own referredReasons, as Spice stamps it.
      expect(r.reasonsByType['CHILDHOOD_VISIT'], ['Childhood Visit  2']);
    });

    test('a child-only visit shows no Step 3 facility picker', () {
      // Spice hides the PHU picker on the child summary; Leapwell's RMNCH
      // picker is ANC / PNC only and the NCD one NCD only.
      expect(
        RmnchReferralFacility.showOnStep3(
          programme: Programme.imci,
          isReferred: true,
          visitProgrammes: const {Programme.imci},
        ),
        isFalse,
      );
    });

    // After #814 merged: its PNC mother facility rule and the child's
    // no-facility rule share patchFor.
    test('PNC mother + child: only the PNC row gets the facility', () {
      Map<String, dynamic> patch(String type) => VisitSummaryDetails.patchFor(
            assessmentType: type,
            isReferred: true,
            referralFacilityType: 'uhfwc',
            referredSiteId: '55',
          );
      expect(patch('PNC_MOTHER'), {'referralFacilityType': 'uhfwc'});
      expect(patch('CHILDHOOD_VISIT'), isEmpty);
    });

    test('Step 3 adds no facility to a child row', () {
      final patch = VisitSummaryDetails.patchFor(
        assessmentType: 'CHILDHOOD_VISIT',
        isReferred: true,
        referralFacilityType: 'uhfwc',
        referredSiteId: '55',
      );
      expect(patch.containsKey('referralFacilityType'), isFalse);
      expect(patch.containsKey('referredSiteId'), isFalse);
      expect(
        VisitSummaryDetails.patchFor(
          assessmentType: 'CHILDHOOD_VISIT',
          isReferred: false,
        ),
        isEmpty,
      );
    });
  });
}
