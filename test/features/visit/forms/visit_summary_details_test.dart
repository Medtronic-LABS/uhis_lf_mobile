import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';

void main() {
  group('VisitSummaryDetails.patchFor', () {
    final date = DateTime.utc(2026, 8, 15);

    test('ANC always stamps nextVisitDate', () {
      final patch = VisitSummaryDetails.patchFor(
        assessmentType: 'ANC',
        nextVisitDate: date,
        isReferred: false,
      );
      expect(patch['nextVisitDate'], '2026-08-15T00:00:00+00:00');
      expect(patch.containsKey('referralFacilityType'), isFalse);
    });

    test('ANC referred adds referralFacilityType option id', () {
      final patch = VisitSummaryDetails.patchFor(
        assessmentType: 'ANC',
        nextVisitDate: date,
        isReferred: true,
        referralFacilityType: 'uhfwc',
      );
      expect(patch['nextVisitDate'], isNotNull);
      // Spice Done remaps spinner option id → summary.referralFacilityType.
      expect(patch['referralFacilityType'], 'uhfwc');
    });

    test('NCD stamps nextVisitDate only when referred', () {
      expect(
        VisitSummaryDetails.patchFor(
          assessmentType: 'NCD',
          nextVisitDate: date,
          isReferred: false,
        ),
        isEmpty,
      );
      final referred = VisitSummaryDetails.patchFor(
        assessmentType: 'NCD',
        nextVisitDate: date,
        isReferred: true,
        referralFacilityType: 'Upazila Health Complex',
      );
      expect(referred['nextVisitDate'], '2026-08-15T00:00:00+00:00');
      expect(referred['referralFacilityType'], 'Upazila Health Complex');
    });

    test('TB does not stamp nextVisitDate', () {
      final patch = VisitSummaryDetails.patchFor(
        assessmentType: 'TB',
        nextVisitDate: date,
        isReferred: true,
        referralFacilityType: 'Community Clinic',
        referredSiteId: 'site-1',
      );
      expect(patch.containsKey('nextVisitDate'), isFalse);
      expect(patch['referralFacilityType'], 'Community Clinic');
      // Spice TB rides Other Services, whose summary has no site.
      expect(patch.containsKey('referredSiteId'), isFalse);
    });

    test('referredSiteId is kept only for NCD and CATARACT', () {
      Map<String, dynamic> patch(String type) => VisitSummaryDetails.patchFor(
            assessmentType: type,
            nextVisitDate: date,
            isReferred: true,
            referralFacilityType: 'Community Clinic',
            referredSiteId: 'site-1',
          );
      expect(patch('NCD')['referredSiteId'], 'site-1');
      expect(patch('CATARACT')['referredSiteId'], 'site-1');
      expect(patch('ANC').containsKey('referredSiteId'), isFalse);
      expect(patch('ICCM').containsKey('referredSiteId'), isFalse);
    });

    test('CHILDHOOD_VISIT keeps its age-band stamp from submit', () {
      // Spice hides the date on the childhood summary: Step 3 never
      // replaces the birth + months date stamped at form submit.
      for (final d in [null, date]) {
        expect(
          VisitSummaryDetails.patchFor(
            assessmentType: 'CHILDHOOD_VISIT',
            nextVisitDate: d,
            isReferred: false,
          ),
          isEmpty,
        );
      }
    });

    test('EYE_CARE gets no nextVisitDate or Step 3 referral facility', () {
      // Spice saves eye care with a null referral result, so its summary
      // keeps the "-1" facility type stamped at submit.
      final patch = VisitSummaryDetails.patchFor(
        assessmentType: 'EYE_CARE',
        nextVisitDate: date,
        isReferred: true,
        referralFacilityType: 'Community Clinic',
      );
      expect(patch, isEmpty);
    });

    test('FAMILY_PLANNING does not stamp nextVisitDate', () {
      final patch = VisitSummaryDetails.patchFor(
        assessmentType: 'FAMILY_PLANNING',
        nextVisitDate: date,
        isReferred: false,
      );
      expect(patch, isEmpty);
    });

    test('PWPROFILE gets no referral keys on a referred visit', () {
      // PW + NCD visit where NCD refers: Step 3 Accept passes the visit's
      // referral to every row, but PW is never referred.
      final patch = VisitSummaryDetails.patchFor(
        assessmentType: 'PWPROFILE',
        isReferred: true,
        referralFacilityType: 'Community Clinic',
        referredSiteId: '42',
      );
      expect(patch, isEmpty);
      expect(
        VisitSummaryDetails.patchFor(
          assessmentType: 'NCD',
          isReferred: true,
          referralFacilityType: 'Community Clinic',
          referredSiteId: '42',
        ),
        containsPair('referredSiteId', '42'),
      );
    });

    test('PWPROFILE does not stamp nextVisitDate', () {
      final patch = VisitSummaryDetails.patchFor(
        assessmentType: 'PWPROFILE',
        nextVisitDate: date,
        isReferred: false,
      );
      expect(patch, isEmpty);
    });

    test('CATARACT stamps nextVisitDate only when referred', () {
      expect(
        VisitSummaryDetails.patchFor(
          assessmentType: 'CATARACT',
          nextVisitDate: date,
          isReferred: false,
        ),
        isEmpty,
      );
      expect(
        VisitSummaryDetails.patchFor(
          assessmentType: 'CATARACT',
          nextVisitDate: date,
          isReferred: true,
          referralFacilityType: 'Community Clinic',
        )['nextVisitDate'],
        '2026-08-15T00:00:00+00:00',
      );
    });
  });

  group('VisitSummaryDetails follow-up summary UI', () {
    test('filters family planning follow-up rows', () {
      const items = [
        NabaFollowUpItem(
          activity: 'ANC visit',
          timeline: 'In 4 weeks',
          programme: 'ANC',
        ),
        NabaFollowUpItem(
          activity: 'FP counselling',
          timeline: 'In 2 weeks',
          programme: 'FAMILY_PLANNING',
        ),
      ];
      final filtered = VisitSummaryDetails.followUpItemsForSummary(items);
      expect(filtered, hasLength(1));
      expect(filtered.first.programme, 'ANC');
    });

    test('filters PW registration follow-up rows', () {
      const items = [
        NabaFollowUpItem(
          activity: 'ANC visit',
          timeline: 'In 4 weeks',
          programme: 'ANC',
        ),
        NabaFollowUpItem(
          activity: 'Return for ANC',
          timeline: 'In 4 weeks',
          programme: 'PWPROFILE',
        ),
      ];
      final filtered = VisitSummaryDetails.followUpItemsForSummary(items);
      expect(filtered, hasLength(1));
      expect(filtered.first.programme, 'ANC');
    });

    test('skips generic follow-up fallback on FP-only visits', () {
      expect(
        VisitSummaryDetails.shouldAddGenericFollowUpFallback(
          programmes: {Programme.familyPlanning},
        ),
        isFalse,
      );
      expect(
        VisitSummaryDetails.shouldAddGenericFollowUpFallback(
          programmes: {Programme.anc, Programme.familyPlanning},
        ),
        isTrue,
      );
    });

    test('skips generic follow-up fallback on PW-only visits', () {
      expect(
        VisitSummaryDetails.shouldAddGenericFollowUpFallback(
          programmes: {Programme.pw},
        ),
        isFalse,
      );
      expect(
        VisitSummaryDetails.shouldAddGenericFollowUpFallback(
          programmes: {Programme.pw, Programme.anc},
        ),
        isTrue,
      );
    });

    test('skips generic follow-up fallback on eye-care-only visits', () {
      expect(
        VisitSummaryDetails.shouldAddGenericFollowUpFallback(
          programmes: {Programme.eyeCare},
        ),
        isFalse,
      );
    });

    test('skips generic follow-up fallback on cataract-only visits', () {
      expect(
        VisitSummaryDetails.shouldAddGenericFollowUpFallback(
          programmes: {Programme.cataract},
        ),
        isFalse,
      );
    });

    test('filters eye care and cataract follow-up rows', () {
      const items = [
        NabaFollowUpItem(
          activity: 'Return',
          timeline: 'In 4 weeks',
          programme: 'EYE_CARE',
        ),
        NabaFollowUpItem(
          activity: 'Camp review',
          timeline: 'In 5 days',
          programme: 'CATARACT',
        ),
      ];
      expect(VisitSummaryDetails.followUpItemsForSummary(items), isEmpty);
    });

    test('eye-care-only visit drops untagged NABA follow-up rows', () {
      const items = [
        NabaFollowUpItem(
          activity: 'Routine review',
          timeline: 'In 4 weeks',
        ),
      ];
      expect(
        VisitSummaryDetails.followUpItemsForSummary(
          items,
          programmes: {Programme.eyeCare},
          primaryProgramme: Programme.eyeCare,
        ),
        isEmpty,
      );
      expect(
        VisitSummaryDetails.followUpItemsForSummary(
          items,
          assessmentTypes: const ['EYE_CARE'],
        ),
        isEmpty,
      );
    });

    test('resolveStep3FollowUpDate eye-care-only is always null', () {
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: {Programme.eyeCare},
          isReferred: true,
          programmeDefault: DateTime.utc(2026, 9, 1),
        ),
        isNull,
      );
    });

    test('resolveStep3FollowUpDate cataract-only when not referred', () {
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: {Programme.cataract},
          isReferred: false,
          programmeDefault: DateTime.utc(2026, 9, 1),
        ),
        isNull,
      );
    });

    test('resolveStep3FollowUpDate cataract-only when referred uses default',
        () {
      final defaultDate = DateTime.utc(2026, 9, 6);
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: {Programme.cataract},
          primaryProgramme: Programme.cataract,
          isReferred: true,
          programmeDefault: defaultDate,
        ),
        defaultDate,
      );
    });

    test('PO-only visit hides Step 3 follow-up (Spice PO summary parity)', () {
      const poOnly = ['PREGNANCY_OUTCOME'];
      expect(
        VisitSummaryDetails.shouldScheduleStep3FollowUp(
          programmes: {Programme.anc},
          isReferred: false,
          assessmentTypes: poOnly,
        ),
        isFalse,
      );
      expect(
        VisitSummaryDetails.followUpItemsForSummary(
          const [
            NabaFollowUpItem(
              activity: 'ANC visit',
              timeline: 'In 4 weeks',
              programme: 'ANC',
            ),
          ],
          programmes: {Programme.anc},
          assessmentTypes: poOnly,
        ),
        isEmpty,
      );
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: {Programme.anc},
          isReferred: false,
          programmeDefault: DateTime.utc(2026, 9, 1),
          assessmentTypes: poOnly,
        ),
        isNull,
      );
    });

    test('PO+PNC keeps PNC follow-up and drops ANC rows', () {
      const poPnc = ['PREGNANCY_OUTCOME', 'PNC_MOTHER'];
      expect(
        VisitSummaryDetails.shouldScheduleStep3FollowUp(
          programmes: {Programme.anc, Programme.pnc},
          isReferred: false,
          assessmentTypes: poPnc,
        ),
        isTrue,
      );
      final filtered = VisitSummaryDetails.followUpItemsForSummary(
        const [
          NabaFollowUpItem(
            activity: 'ANC visit',
            timeline: 'In 4 weeks',
            programme: 'ANC',
          ),
          NabaFollowUpItem(
            activity: 'PNC visit',
            timeline: 'In 7 days',
            programme: 'PNC',
          ),
        ],
        programmes: {Programme.anc, Programme.pnc},
        assessmentTypes: poPnc,
      );
      expect(filtered, hasLength(1));
      expect(filtered.first.programme, 'PNC');
    });
  });

  group('ANC next visit (Spice bindAncSummary: today + 28)', () {
    final in28 = VisitSummaryDetails.ancNextVisitDate();
    const week = NabaFollowUpItem(
      activity: 'ANC follow-up',
      timeline: '1 week',
      programme: 'ANC',
    );

    test('ancNextVisitDate counts calendar days', () {
      expect(
        VisitSummaryDetails.ancNextVisitDate(DateTime(2026, 12, 21, 15)),
        DateTime(2027, 1, 18),
      );
    });

    test('ANC and untagged rows show +28 on an ANC-only visit', () {
      final rows = VisitSummaryDetails.followUpItemsForSummary(
        const [
          week,
          NabaFollowUpItem(activity: 'Check', timeline: '7 days'),
        ],
        assessmentTypes: const ['ANC'],
      );
      expect(rows.map((r) => r.resolvedDate), [in28, in28]);
    });

    test('untagged rows keep their date when another programme is on', () {
      final rows = VisitSummaryDetails.followUpItemsForSummary(
        const [
          week,
          NabaFollowUpItem(activity: 'Fever check', timeline: '2 days'),
        ],
        assessmentTypes: const ['ANC', 'ICCM'],
      );
      expect(rows[0].resolvedDate, in28);
      expect(rows[1].resolvedDate, isNull);
    });

    test('Communicable Diseases (undated) keeps the visit ANC-only', () {
      final rows = VisitSummaryDetails.followUpItemsForSummary(
        const [
          week,
          NabaFollowUpItem(activity: 'Check', timeline: '7 days'),
        ],
        assessmentTypes: const ['ANC', 'other_services'],
      );
      expect(rows.map((r) => r.resolvedDate), [in28, in28]);
    });

    test('no dated row: resolve gives +28; the SK pick still wins', () {
      DateTime? resolve({DateTime? sk}) =>
          VisitSummaryDetails.resolveStep3FollowUpDate(
            programmes: const {Programme.anc},
            isReferred: false,
            skSelected: sk,
            assessmentTypes: const ['ANC'],
          );
      expect(resolve(), in28);
      expect(resolve(sk: DateTime(2027, 1, 2)), DateTime(2027, 1, 2));
    });

    test('PNC on the visit: ANC rows still dropped, PNC +3 kept', () {
      final rows = VisitSummaryDetails.followUpItemsForSummary(
        const [week],
        assessmentTypes: const ['ANC', 'PNC_MOTHER'],
      );
      expect(rows, isEmpty);
    });
  });

  group('NCD not referred (Spice: no next visit date)', () {
    const ncdRow = NabaFollowUpItem(
      activity: 'NCD follow-up',
      timeline: '2 weeks',
      programme: 'NCD',
    );

    test('NCD-only visit: no rows, no schedule, no date', () {
      expect(
        VisitSummaryDetails.followUpItemsForSummary(
          const [
            ncdRow,
            NabaFollowUpItem(activity: 'Check', timeline: '7 days'),
          ],
          assessmentTypes: const ['NCD'],
        ),
        isEmpty,
      );
      expect(
        VisitSummaryDetails.shouldScheduleStep3FollowUp(
          programmes: const {Programme.ncd},
          isReferred: false,
          assessmentTypes: const ['NCD'],
        ),
        isFalse,
      );
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: const {Programme.ncd},
          isReferred: false,
          firstTimelineDate: DateTime(2027, 1, 7),
          assessmentTypes: const ['NCD'],
        ),
        isNull,
      );
    });

    test('another dated programme keeps its own and untagged rows', () {
      final rows = VisitSummaryDetails.followUpItemsForSummary(
        const [
          ncdRow,
          NabaFollowUpItem(activity: 'Fever check', timeline: '2 days'),
          NabaFollowUpItem(
            activity: 'TB',
            timeline: '2 weeks',
            programme: 'TB',
          ),
        ],
        assessmentTypes: const ['NCD', 'TB'],
      );
      expect(rows.map((r) => r.activity), ['Fever check', 'TB']);
    });

    test('with Communicable Diseases (undated): still no rows or schedule',
        () {
      const types = ['NCD', 'other_services'];
      expect(
        VisitSummaryDetails.followUpItemsForSummary(
          const [
            ncdRow,
            NabaFollowUpItem(activity: 'Check', timeline: '7 days'),
          ],
          assessmentTypes: types,
        ),
        isEmpty,
      );
      expect(
        VisitSummaryDetails.shouldScheduleStep3FollowUp(
          programmes: const {Programme.ncd, Programme.otherServices},
          isReferred: false,
          assessmentTypes: types,
        ),
        isFalse,
      );
    });

    test('NCD referred is unchanged: +5 and scheduled', () {
      expect(
        VisitSummaryDetails.shouldScheduleStep3FollowUp(
          programmes: const {Programme.ncd},
          isReferred: true,
          assessmentTypes: const ['NCD'],
        ),
        isTrue,
      );
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: const {Programme.ncd},
          isReferred: true,
          assessmentTypes: const ['NCD'],
          ncdReferred: true,
        ),
        VisitSummaryDetails.ncdReferredNextVisitDate(),
      );
    });
  });

  group('child visit next visit (Spice age band from birth)', () {
    const tomorrow = NabaFollowUpItem(
      activity: 'Vaccines',
      timeline: '1 day',
      programme: 'CHILD_IMMUNIZATION',
    );

    test('childNextVisitDate follows the bands', () {
      final now = DateTime(2026, 12, 31);
      DateTime? next(DateTime dob) =>
          VisitSummaryDetails.childNextVisitDate(dob, now);
      // 4 months → birth + 5; 5 → + 9; 6 → + 12; 12 → + 15.
      expect(next(DateTime(2026, 8, 20)), DateTime(2027, 1, 20));
      expect(next(DateTime(2026, 7, 20)), DateTime(2027, 4, 20));
      expect(next(DateTime(2026, 6, 20)), DateTime(2027, 6, 20));
      expect(next(DateTime(2025, 12, 20)), DateTime(2027, 3, 20));
      // 13 months and over, or no birth date: no next visit.
      expect(next(DateTime(2025, 11, 20)), isNull);
      expect(VisitSummaryDetails.childNextVisitDate(null, now), isNull);
    });

    test('child-only visit: one row with the band date, not NABA\'s', () {
      final band = DateTime(2027, 6, 20);
      for (final types in [
        const ['CHILDHOOD_VISIT'],
        const ['CHILD_IMMUNIZATION'],
        const ['CHILD_IMMUNIZATION', 'CHILDHOOD_VISIT'],
      ]) {
        final rows = VisitSummaryDetails.followUpItemsForSummary(
          const [tomorrow],
          isReferred: true,
          assessmentTypes: types,
          childNextVisit: band,
        );
        expect(rows.single.resolvedDate, band, reason: '$types');
        expect(
          VisitSummaryDetails.resolveStep3FollowUpDate(
            programmes: const {Programme.imci},
            isReferred: true,
            skSelected: DateTime(2027, 1, 2),
            firstTimelineDate: DateTime(2027, 1, 1),
            programmeDefault: DateTime(2027, 1, 3),
            assessmentTypes: types,
            childNextVisit: band,
          ),
          band,
          reason: '$types',
        );
      }
    });

    test('child-only visit past the last band: no row, no date', () {
      expect(
        VisitSummaryDetails.followUpItemsForSummary(
          const [tomorrow],
          assessmentTypes: const ['CHILDHOOD_VISIT'],
        ),
        isEmpty,
      );
      expect(
        VisitSummaryDetails.resolveStep3FollowUpDate(
          programmes: const {Programme.imci},
          isReferred: false,
          firstTimelineDate: DateTime(2027, 1, 1),
          programmeDefault: DateTime(2027, 1, 3),
          assessmentTypes: const ['CHILDHOOD_VISIT'],
        ),
        isNull,
      );
    });

    test('beside another dated programme the usual rules apply', () {
      expect(
        VisitSummaryDetails.isChildOnlyVisit(
          assessmentTypes: const ['CHILDHOOD_VISIT', 'PNC_MOTHER'],
        ),
        isFalse,
      );
      expect(
        VisitSummaryDetails.isChildOnlyVisit(
          assessmentTypes: const ['CHILDHOOD_VISIT', 'OTHER_SERVICES'],
        ),
        isTrue,
      );
    });
  });
}
