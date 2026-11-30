import '../../../../core/clinical/assessment_thresholds.dart';
import '../../../../core/constants/app_strings.dart';
import '../naba_models.dart';

/// The ANC card's one-paragraph vitals summary, shared by the rule-based
/// fallback and the offline guideline care plan.
String ancVitalsSummary(NabaVitalSnapshot? v, List<NabaLabResult> labs) {
  if (v == null) return VisitFlowStrings.ancVitalsNoData;
  final systolic = v.bloodPressureSystolic;
  final diastolic = v.bloodPressureDiastolic;
  final bpPart = (systolic != null && diastolic != null)
      ? VisitFlowStrings.bpPartFor(systolic, diastolic)
      : VisitFlowStrings.bpAssessedFallback;
  final wtPart = v.weight != null
      ? VisitFlowStrings.weightPartFor(v.weight!.toStringAsFixed(1))
      : '';
  final hb = labs.firstWhere(
    (l) => l.name == 'Hemoglobin',
    orElse: () => const NabaLabResult(name: '', value: '', unit: ''),
  );
  final hbPart = hb.name.isNotEmpty
      ? VisitFlowStrings.hbPartFor(hb.value, hb.abnormal)
      : '';
  final bpHigh = systolic != null && systolic >= bpHighSystolic;
  final status = bpHigh
      ? VisitFlowStrings.ancStatusHigh
      : VisitFlowStrings.ancStatusNormal;
  return '$bpPart$wtPart$hbPart. $status';
}
