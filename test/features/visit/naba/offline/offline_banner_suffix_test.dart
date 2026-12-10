import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/constants/app_strings.dart';

import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/offline/offline_banner_suffix.dart';

NabaResponse _naba(
  String version, {
  List<NabaGuidelinePackRef> packs = const [],
}) => NabaResponse(
  requestId: 'v',
  modelVersion: version,
  generatedAt: 'n',
  rationale: NabaRationale(
    guidelineIds: const [],
    sourceObservations: const [],
    modelVersion: version,
    confidence: 0.7,
    humanReviewRequired: true,
  ),
  visitSummary: const NabaVisitSummary(title: 't', summary: 's'),
  guidelinePacks: packs,
);

void main() {
  test('the offline guideline plan appends the pack version', () {
    expect(
      offlineBannerSuffix(
        _naba(
          NabaModelVersion.offlineGuideline,
          packs: const [
            NabaGuidelinePackRef(programme: 'ANC', packVersion: '2026.2'),
          ],
        ),
      ),
      ' · 2026.2',
    );
  });

  test('the download date follows the version as dd-MM-yyyy', () {
    expect(
      offlineBannerSuffix(
        _naba(
          NabaModelVersion.offlineGuideline,
          packs: [
            NabaGuidelinePackRef(
              programme: 'ANC',
              packVersion: '2026.2',
              fetchedAt: DateTime(2026, 12, 1, 23, 59),
            ),
          ],
        ),
      ),
      ' · 2026.2 · 01-12-2026',
    );
  });

  test('no pack ref, no suffix', () {
    expect(
      offlineBannerSuffix(_naba(NabaModelVersion.offlineGuideline)),
      isNull,
    );
  });

  test('the legacy fallback banner is unchanged', () {
    expect(
      offlineBannerSuffix(
        _naba(
          NabaModelVersion.ruleBasedFallback,
          packs: const [
            NabaGuidelinePackRef(programme: 'ANC', packVersion: '2026.2'),
          ],
        ),
      ),
      isNull,
    );
  });

  test('an online response has no suffix', () {
    expect(offlineBannerSuffix(_naba('naba-spice-next-ai-1')), isNull);
  });

  test('the suffix format lives in ComposerStrings', () {
    expect(ComposerStrings.offlineBannerPackSuffix('2026.2'), ' · 2026.2');
    expect(
      ComposerStrings.offlineBannerPackSuffix('2026.2', '01-12-2026'),
      ' · 2026.2 · 01-12-2026',
    );
  });
}
