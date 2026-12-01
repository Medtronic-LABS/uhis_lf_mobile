import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_visit_summary.dart';

void main() {
  test('no vitals: the no-data text', () {
    expect(ancVitalsSummary(null, const []), VisitFlowStrings.ancVitalsNoData);
  });

  test('BP, weight and haemoglobin, normal BP', () {
    final s = ancVitalsSummary(
      const NabaVitalSnapshot(
        bloodPressureSystolic: 118,
        bloodPressureDiastolic: 76,
        weight: 58.44,
      ),
      const [NabaLabResult(name: 'Hemoglobin', value: '11.8', unit: 'g/dL')],
    );
    expect(
      s,
      '${VisitFlowStrings.bpPartFor(118, 76)}'
      '${VisitFlowStrings.weightPartFor('58.4')}'
      '${VisitFlowStrings.hbPartFor('11.8', false)}. '
      '${VisitFlowStrings.ancStatusNormal}',
    );
  });

  test('systolic 140 or more reads as high', () {
    final s = ancVitalsSummary(
      const NabaVitalSnapshot(
        bloodPressureSystolic: 140,
        bloodPressureDiastolic: 90,
      ),
      const [],
    );
    expect(s, endsWith(VisitFlowStrings.ancStatusHigh));
  });

  test('missing diastolic falls back to the assessed text', () {
    final s = ancVitalsSummary(
      const NabaVitalSnapshot(bloodPressureSystolic: 120),
      const [],
    );
    expect(s, startsWith(VisitFlowStrings.bpAssessedFallback));
  });

  group('ANC baseline plan shared by the template and the offline plan', () {
    test('week 36 and later adds the near-term action, Now', () {
      for (final w in [36, 37, 41]) {
        final actions = ancBaselineActions(w);
        expect(actions.first.action, VisitFlowStrings.ancActionNearTerm);
        expect(actions.first.urgency, 'Now');
        expect(actions, hasLength(5));
      }
    });

    test(
      'week 35, unknown or zero weeks has only the four standing actions',
      () {
        for (final w in [35, null, 0]) {
          final actions = ancBaselineActions(w);
          expect(actions, hasLength(4), reason: '$w');
          expect(actions.map((a) => a.action), [
            VisitFlowStrings.ancAction1,
            VisitFlowStrings.ancAction2,
            VisitFlowStrings.ancAction3,
            VisitFlowStrings.ancAction4,
          ]);
          expect(actions.map((a) => a.urgency), [
            'Today',
            'Today',
            'Today',
            'This week',
          ]);
        }
      },
    );

    test('every action is ANC', () {
      expect(ancBaselineActions(37).every((a) => a.programme == 'ANC'), isTrue);
    });

    test('the follow-up is the four-week ANC visit', () {
      final f = ancBaselineFollowUp();
      expect(f.activity, VisitFlowStrings.ancFollowUpActivity);
      expect(f.timeline, VisitFlowStrings.followUpTimelineFourWeeks);
      expect(f.programme, 'ANC');
    });
  });
}
