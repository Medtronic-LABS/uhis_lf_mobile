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
}
