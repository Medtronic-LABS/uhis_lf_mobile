import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/preferences/ai_feature_toggles_notifier.dart';
import 'package:uhis_next/features/visit/naba/naba_effective.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';

NabaResponse _naba(String version, {String counselling = 'c'}) => NabaResponse(
      requestId: 'v',
      modelVersion: version,
      generatedAt: 'now',
      rationale: NabaRationale(
        guidelineIds: const ['ANC-1.1'],
        sourceObservations: const [],
        modelVersion: version,
        confidence: 0.7,
        humanReviewRequired: true,
      ),
      visitSummary: const NabaVisitSummary(title: 't', summary: 's'),
      counselling: [counselling],
      citations: const {
        'counselling': [
          ['ANC-1.1'],
        ],
      },
      whatsappSummary: 'w-$version',
    );

void main() {
  final allOn = AiFeatureToggles.defaults();
  final allOff = allOn.copyWith(
    step3SummaryEnabled: false,
    step3ReferralAlertEnabled: false,
    step3WhatsAppEnabled: false,
  );
  final local = _naba('rule-based-fallback', counselling: 'local');

  test('all toggles on: the fetched response unchanged', () {
    final fetched = _naba('naba-spice-next-ai-1');
    expect(effectiveNaba(fetched, allOn, () => local), same(fetched));
  });

  test('toggles off: an AI response is replaced by local content', () {
    final fetched = _naba('naba-spice-next-ai-1');
    final out = effectiveNaba(fetched, allOff, () => local);
    expect(out.counselling, ['local']);
    expect(out.whatsappSummary, 'w-rule-based-fallback');
    expect(out.citations, isEmpty);
  });

  test('toggles off: the legacy fallback is blended as today', () {
    final fetched = _naba('rule-based-fallback', counselling: 'fb');
    final out = effectiveNaba(fetched, allOff, () => local);
    expect(out.counselling, ['local']);
  });

  test('toggles off: the offline guideline plan IS the local content', () {
    final fetched = _naba(NabaModelVersion.offlineGuideline);
    final out = effectiveNaba(fetched, allOff, () => local);
    expect(out, same(fetched));
  });

  test('the local builder is not run when nothing needs it', () {
    var built = 0;
    NabaResponse builder() {
      built++;
      return local;
    }

    effectiveNaba(_naba(NabaModelVersion.offlineGuideline), allOff, builder);
    effectiveNaba(_naba('x'), allOn, builder);
    expect(built, 0);
  });

  test('a single disabled toggle swaps only that card', () {
    final fetched = _naba('naba-spice-next-ai-1');
    final out = effectiveNaba(
      fetched,
      allOn.copyWith(step3WhatsAppEnabled: false),
      () => local,
    );
    expect(out.whatsappSummary, 'w-rule-based-fallback');
    expect(out.counselling, ['c']);
  });

  test('guidelinePacks and provisional carry through a swap', () {
    final fetched = NabaResponse(
      requestId: 'v',
      modelVersion: 'x',
      generatedAt: 'n',
      rationale: const NabaRationale(
        guidelineIds: [],
        sourceObservations: [],
        modelVersion: 'x',
        confidence: 1,
        humanReviewRequired: false,
      ),
      visitSummary: const NabaVisitSummary(title: 't', summary: 's'),
      guidelinePacks: const [
        NabaGuidelinePackRef(programme: 'ANC', packVersion: '2026.2'),
      ],
      provisional: true,
    );
    final out = effectiveNaba(fetched, allOff, () => local);
    expect(out.guidelinePacks.single.packVersion, '2026.2');
    expect(out.provisional, isTrue);
  });
}
