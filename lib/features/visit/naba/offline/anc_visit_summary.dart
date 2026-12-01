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

/// The ANC standing actions every ANC plan carries: the near-term advice from
/// 36 weeks, then the four routine checks. Shared by the rule-based template
/// and the offline guideline plan so the two cannot drift. [weeks] is the
/// resolved gestational age (see `resolveNabaGestationalWeeks`).
List<NabaNextAction> ancBaselineActions(int? weeks) => [
  if (weeks != null && weeks >= 36)
    NabaNextAction(
      priority: 0,
      action: VisitFlowStrings.ancActionNearTerm,
      urgency: 'Now',
      programme: 'ANC',
    ),
  NabaNextAction(
    priority: 1,
    action: VisitFlowStrings.ancAction1,
    urgency: 'Today',
    programme: 'ANC',
  ),
  NabaNextAction(
    priority: 2,
    action: VisitFlowStrings.ancAction2,
    urgency: 'Today',
    programme: 'ANC',
  ),
  NabaNextAction(
    priority: 3,
    action: VisitFlowStrings.ancAction3,
    urgency: 'Today',
    programme: 'ANC',
  ),
  NabaNextAction(
    priority: 4,
    action: VisitFlowStrings.ancAction4,
    urgency: 'This week',
    programme: 'ANC',
  ),
];

/// The ANC follow-up every ANC plan carries: the next visit in four weeks.
NabaFollowUpItem ancBaselineFollowUp() => NabaFollowUpItem(
  activity: VisitFlowStrings.ancFollowUpActivity,
  timeline: VisitFlowStrings.followUpTimelineFourWeeks,
  programme: 'ANC',
);
