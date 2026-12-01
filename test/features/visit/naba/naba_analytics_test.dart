import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/analytics/analytics_events.dart';
import 'package:uhis_next/features/visit/naba/naba_analytics.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';

NabaResponse _naba(String version) => NabaResponse(
  requestId: 'v',
  modelVersion: version,
  generatedAt: 'now',
  rationale: NabaRationale(
    guidelineIds: const [],
    sourceObservations: const [],
    modelVersion: version,
    confidence: 0.7,
    humanReviewRequired: true,
  ),
  visitSummary: const NabaVisitSummary(title: 't', summary: 's'),
);

void main() {
  test('the offline guideline value is fixed vocabulary', () {
    expect(AnalyticsValue.offlineGuideline, 'offline_guideline');
    expect(AnalyticsValue.offlineTemplate, 'offline_template');
  });

  test('an offline error is its own value', () {
    expect(AnalyticsValue.offlineError, 'offline_error');
    expect(
      nabaSummaryResult(
        _naba(NabaModelVersion.ruleBasedFallback),
        offlineError: true,
      ),
      AnalyticsValue.offlineError,
    );
  });

  test('an offline guideline plan reports offline_guideline', () {
    expect(
      nabaSummaryResult(_naba(NabaModelVersion.offlineGuideline)),
      AnalyticsValue.offlineGuideline,
    );
  });

  test('the rule-based fallback reports offline_template', () {
    expect(
      nabaSummaryResult(_naba(NabaModelVersion.ruleBasedFallback)),
      AnalyticsValue.offlineTemplate,
    );
  });

  test('an AI response reports success, whatever model it names', () {
    expect(
      nabaSummaryResult(_naba('naba-spice-next-ai-1')),
      AnalyticsValue.success,
    );
    expect(nabaSummaryResult(_naba('')), AnalyticsValue.success);
  });
}
