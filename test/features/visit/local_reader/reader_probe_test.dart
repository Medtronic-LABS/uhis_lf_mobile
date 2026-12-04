import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/local_reader/reader_probe.dart';

/// [steps] time steps over [classes] classes; every step puts [peak] of the probability on class 0 and shares the rest evenly.
List<double> _scores(int steps, int classes, double peak) {
  final rest = (1 - peak) / (classes - 1);
  return [
    for (var t = 0; t < steps; t++)
      for (var k = 0; k < classes; k++) math.log(k == 0 ? peak : rest),
  ];
}

void main() {
  group('meanPeakProbability', () {
    test('a decisive reader scores near 1', () {
      expect(meanPeakProbability(_scores(48, 129, 0.99), 129), closeTo(0.99, 1e-6));
    });

    test('a reader with no preference scores about 1 / classes', () {
      expect(meanPeakProbability(List.filled(48 * 129, 0.0), 129), closeTo(1 / 129, 1e-9));
    });

    test('too few scores or no classes count as zero', () {
      expect(meanPeakProbability(const [], 129), 0);
      expect(meanPeakProbability(const [1.0, 2.0], 129), 0);
      expect(meanPeakProbability(const [1.0, 2.0], 0), 0);
    });
  });

  group('looksUntrained', () {
    test('the near-flat output measured on the untrained anc_brac packs is untrained', () {
      expect(looksUntrained(_scores(48, 129, 0.026), 129), isTrue);
    });

    test('the decisive output of a trained pack is not', () {
      expect(looksUntrained(_scores(48, 129, 0.95), 129), isFalse);
    });
  });
}
