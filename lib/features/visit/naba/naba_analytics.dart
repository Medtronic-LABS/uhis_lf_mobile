import '../../../core/analytics/analytics_events.dart';
import 'naba_models.dart';

/// The `result` value of the `ai_summary_generated` event for [naba]: where
/// the Step 3 plan came from. Fixed vocabulary only, no visit content.
/// [offlineError] marks a template plan reached through an unexpected offline
/// failure (a bug), kept apart from the ordinary template.
String nabaSummaryResult(NabaResponse naba, {bool offlineError = false}) =>
    offlineError
    ? AnalyticsValue.offlineError
    : switch (naba.modelVersion) {
        NabaModelVersion.offlineGuideline => AnalyticsValue.offlineGuideline,
        NabaModelVersion.ruleBasedFallback => AnalyticsValue.offlineTemplate,
        _ => AnalyticsValue.success,
      };

/// Whole days between the download of the guideline pack behind an offline
/// guideline plan and [now]; null for any other plan or an unknown download
/// time. A count only, never visit content.
int? offlinePackAgeDays(NabaResponse naba, DateTime now) {
  if (naba.modelVersion != NabaModelVersion.offlineGuideline) return null;
  if (naba.guidelinePacks.isEmpty) return null;
  final fetched = naba.guidelinePacks.first.fetchedAt;
  if (fetched == null) return null;
  final days = now.difference(fetched).inDays;
  return days < 0 ? 0 : days;
}
