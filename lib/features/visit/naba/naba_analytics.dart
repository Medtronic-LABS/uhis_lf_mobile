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
