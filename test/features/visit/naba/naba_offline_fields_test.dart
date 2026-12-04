import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';

/// An online response body shaped like the server's (`GuidelinePackRef`,
/// `TrimesterChecklist` in spice_next_ai `naba/models.py`), fake content.
Map<String, dynamic> _body({
  Object? guidelinePacks,
  Object? trimesterChecklist,
  Object? provisional,
  String modelVersion = 'naba-spice-next-ai-1',
}) => {
  'requestId': 'visit-1',
  'modelVersion': modelVersion,
  'rationale': {'guidelineIds': <String>[]},
  'visit_summary': {'summary': 's'},
  'guidelinePacks': ?guidelinePacks,
  'trimesterChecklist': ?trimesterChecklist,
  'provisional': ?provisional,
};

void main() {
  group('NabaModelVersion', () {
    test('constants are the wire strings', () {
      expect(NabaModelVersion.ruleBasedFallback, 'rule-based-fallback');
      expect(NabaModelVersion.offlineGuideline, 'offline-guideline-v1');
    });
  });

  group('isOffline', () {
    for (final (version, expected) in [
      ('rule-based-fallback', true),
      ('offline-guideline-v1', true),
      ('naba-spice-next-ai-1', false),
      ('', false),
    ]) {
      test('"$version" -> $expected', () {
        final naba = NabaResponse.fromJson(_body(modelVersion: version));
        expect(naba.isOffline, expected);
      });
    }
  });

  group('online response without the new fields', () {
    test('defaults are empty / false', () {
      final naba = NabaResponse.fromJson(_body());

      expect(naba.guidelinePacks, isEmpty);
      expect(naba.trimesterChecklist, isNull);
      expect(naba.provisional, isFalse);
    });
  });

  group('online response with the new fields', () {
    test('guidelinePacks parse, packHash optional', () {
      final naba = NabaResponse.fromJson(
        _body(
          guidelinePacks: [
            {
              'programme': 'ANC',
              'packVersion': '2026.2',
              'pointerCount': 48,
              'fullPointerCount': 66,
              'packHash': 'f' * 64,
            },
            {'programme': 'NCD', 'packVersion': '2026.1'},
          ],
        ),
      );

      expect(naba.guidelinePacks, hasLength(2));
      final anc = naba.guidelinePacks.first;
      expect(anc.programme, 'ANC');
      expect(anc.packVersion, '2026.2');
      expect(anc.pointerCount, 48);
      expect(anc.fullPointerCount, 66);
      expect(anc.packHash, 'f' * 64);
      final ncd = naba.guidelinePacks.last;
      expect(ncd.packHash, isNull);
      expect(ncd.pointerCount, 0);
      expect(ncd.fullPointerCount, 0);
    });

    test('trimesterChecklist parses', () {
      final naba = NabaResponse.fromJson(
        _body(
          trimesterChecklist: {
            'gestationalWeeks': 20,
            'trimester': 2,
            'pointerIds': ['ANC-5.1', 'ANC-5.3'],
            'backfilledCounselling': ['ANC-5.3'],
            'backfilledWhatsapp': <String>[],
          },
        ),
      );

      final checklist = naba.trimesterChecklist!;
      expect(checklist.gestationalWeeks, 20);
      expect(checklist.trimester, 2);
      expect(checklist.pointerIds, ['ANC-5.1', 'ANC-5.3']);
      expect(checklist.backfilledCounselling, ['ANC-5.3']);
      expect(checklist.backfilledWhatsapp, isEmpty);
    });

    test('provisional parses', () {
      expect(NabaResponse.fromJson(_body(provisional: true)).provisional, true);
    });

    test('malformed values are dropped, never thrown', () {
      final naba = NabaResponse.fromJson(
        _body(
          guidelinePacks: [
            'x',
            {'programme': 3},
            {'programme': 'ANC'},
            {'programme': 'ANC', 'packVersion': 'v', 'pointerCount': 'many'},
          ],
          trimesterChecklist: 'nope',
          provisional: 'yes',
        ),
      );

      expect(naba.guidelinePacks, hasLength(1));
      expect(naba.guidelinePacks.single.pointerCount, 0);
      expect(naba.trimesterChecklist, isNull);
      expect(naba.provisional, isFalse);
    });

    test('a non-list guidelinePacks is ignored', () {
      expect(
        NabaResponse.fromJson(_body(guidelinePacks: 'x')).guidelinePacks,
        isEmpty,
      );
    });
  });
}
