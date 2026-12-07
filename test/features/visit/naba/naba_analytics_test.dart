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

NabaResponse _withPack(String version, DateTime? fetchedAt) => NabaResponse(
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
  guidelinePacks: [
    NabaGuidelinePackRef(
      programme: 'ANC',
      packVersion: '2026.2',
      fetchedAt: fetchedAt,
    ),
  ],
);

void main() {
  group('offlinePackAgeDays', () {
    final now = DateTime(2026, 12, 1, 8);

    test('whole days since the pack was downloaded', () {
      expect(
        offlinePackAgeDays(
          _withPack(NabaModelVersion.offlineGuideline, DateTime(2026, 11, 20)),
          now,
        ),
        11,
      );
      expect(
        offlinePackAgeDays(
          _withPack(NabaModelVersion.offlineGuideline, now),
          now,
        ),
        0,
      );
    });

    test('never negative (clock moved back)', () {
      expect(
        offlinePackAgeDays(
          _withPack(NabaModelVersion.offlineGuideline, DateTime(2026, 12, 5)),
          now,
        ),
        0,
      );
    });

    test('null unless an offline guideline plan with a download time', () {
      expect(
        offlinePackAgeDays(
          _withPack(NabaModelVersion.offlineGuideline, null),
          now,
        ),
        isNull,
      );
      expect(
        offlinePackAgeDays(
          _withPack(NabaModelVersion.ruleBasedFallback, DateTime(2026, 11, 20)),
          now,
        ),
        isNull,
      );
      expect(
        offlinePackAgeDays(
          _withPack('naba-spice-next-ai-1', DateTime(2026, 11, 20)),
          now,
        ),
        isNull,
      );
    });

    test('the parameter name is fixed vocabulary', () {
      expect(AnalyticsParam.packAgeDays, 'pack_age_days');
    });
  });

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
