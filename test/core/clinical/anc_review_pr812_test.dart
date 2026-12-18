import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/clinical/anc_conditions.dart';
import 'package:uhis_next/core/clinical/anc_spice_labels.dart';
import 'package:uhis_next/core/clinical/assessment_thresholds.dart';
import 'package:uhis_next/core/clinical/briefing_rules/anc_briefing_rules.dart';
import 'package:uhis_next/core/clinical/briefing_rules/pnc_briefing_rules.dart';
import 'package:uhis_next/core/clinical/referral_evaluator.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/core/sync/offline_sync_service.dart';
import 'package:uhis_next/features/visit/forms/visit_summary_details.dart';

/// PR #812 review: Hb 0 ("not tested"), "Other" in the briefing, and
/// danger signs with no Spice label.
void main() {
  setUp(() => AppLocale.current = AppLanguage.english);

  List<String> ancCodes(Map<String, dynamic> latest) => evaluateAncFindings(
        latest: latest,
        previous: null,
        ancVisitCount: 1,
        hasKnownHypertension: false,
      ).map((f) => f.code).toList();

  group('Hb 0 is "not tested", never severe anaemia', () {
    test('measuredHemoglobin drops 0 and blanks, keeps a reading', () {
      expect(measuredHemoglobin(0), isNull);
      expect(measuredHemoglobin('0'), isNull);
      expect(measuredHemoglobin(''), isNull);
      expect(measuredHemoglobin(null), isNull);
      expect(measuredHemoglobin(7.5), 7.5);
      expect(measuredHemoglobin('9'), 9.0);
    });

    test('PNC referral: 0 adds no anaemia, 7 is severe (Spice)', () {
      final none = PncReferralEvaluator.evaluate(
        hasDangerSigns: false,
        hemoglobinGdL: 0,
      );
      expect(none.urgentConditions, isEmpty);
      expect(none.nonUrgentConditions, isEmpty);

      final severe = PncReferralEvaluator.evaluate(
        hasDangerSigns: false,
        hemoglobinGdL: 7,
      );
      expect(severe.urgentConditions, ['Severe anaemia (Hb <8 g/dL)']);
    });

    test('ANC briefing: 0 gives no anaemia finding', () {
      final codes = ancCodes({
        'pointOfCareInvestigations': {'hemoglobin': 0},
      });
      expect(codes.where((c) => c.contains('naemia')), isEmpty);
      expect(
        ancCodes({
          'pointOfCareInvestigations': {'hemoglobin': 7},
        }),
        contains('anc.severeAnaemia'),
      );
    });

    test('PNC briefing: 0 gives no severe anaemia finding', () {
      final findings = evaluatePncFindings(
        latest: {
          'maternalHealthAssessment': {'hemoglobin': 0},
        },
        pncVisitCount: 1,
      );
      expect(
        findings.map((f) => f.code),
        isNot(contains('pnc.severeAnaemia')),
      );
    });
  });

  group('briefing: "Other" is not a danger sign', () {
    for (final (field, otherId) in [
      ('dangerSignsExperienced12', '7'),
      ('dangerSignsExperienced13To27', '8'),
      ('dangerSignsExperienced28To40', '8'),
    ]) {
      test('$field: id $otherId and code "other" are skipped', () {
        for (final other in [otherId, 'other']) {
          expect(
            ancCodes({
              'dangerSignsRiskIdentification': {
                field: [other],
              },
            }),
            isNot(contains('anc.dangerSign')),
          );
        }
      });
    }

    test('a real sign next to Other is still reported', () {
      expect(
        ancCodes({
          'dangerSignsRiskIdentification': {
            'dangerSignsExperienced28To40': ['8', '2'],
          },
        }),
        contains('anc.dangerSign'),
      );
    });
  });

  group('danger signs with no Spice label', () {
    const generic = 'Danger signs present::বিপদ চিহ্ন রয়েছে';
    const fits = 'Fits/Convulsions:: খিঁচুনি';

    List<String> urgent(List<String> signs) =>
        AncSpiceLabels.highRisk(
          emergency: const [AncConditions.dangerSigns],
          nonEmergency: const [],
          dangerSigns: {'dangerSignsExperienced28To40': signs},
        )['URGENT'] ??
        const [];

    test('mapped and unmapped together: both are kept', () {
      expect(urgent(['fits', 'legacySign']), [fits, generic]);
    });

    test('all mapped: no generic label', () {
      expect(urgent(['fits']), [fits]);
    });

    test('Other / None alongside a mapped sign add nothing', () {
      expect(urgent(['fits', 'other', 'none']), [fits]);
    });
  });

  group('second review', () {
    test('synced Hb 0 is no reading, so no Band 1 anaemia', () {
      Map<String, dynamic>? vitals(Object hb) =>
          OfflineSyncService.vitalsFromAssessmentRawForTesting({
            'observations': {'hemoglobin': hb, 'weight': 50},
          });
      expect(vitals(0)!.containsKey('hemoglobin'), isFalse);
      expect(vitals('0')!.containsKey('hemoglobin'), isFalse);
      expect(vitals(6.5)!['hemoglobin'], 6.5);
    });

    test('Step 3: a row\'s own referral wins, else the visit\'s', () {
      bool stamp(bool row, bool any, bool visit) =>
          VisitSummaryDetails.summaryReferred(
            rowReferred: row,
            anyRowReferred: any,
            visitReferred: visit,
          );
      // NCD + ANC, only ANC refers: NCD gets no facility.
      expect(stamp(false, true, true), isFalse);
      expect(stamp(true, true, true), isTrue);
      // EPI overdue vaccine: no row referred, Step 3 refers the visit.
      expect(stamp(false, false, true), isTrue);
      expect(stamp(false, false, false), isFalse);
    });
  });
}
