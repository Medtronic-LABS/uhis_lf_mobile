import 'dart:math' as math;

/// Mean over the time steps of the highest class probability, from raw scores laid out step-major ([steps * classes] numbers).
///
/// A trained reader is decisive on every step, even on an empty cell (it says "blank" with near certainty), so this is close to 1. A reader
/// whose weights were never trained spreads its probability over all classes (about 1 / classes), so this stays near zero. That difference
/// is what [looksUntrained] tests.
double meanPeakProbability(List<double> scores, int classes) {
  if (classes <= 0 || scores.length < classes) return 0;
  final steps = scores.length ~/ classes;
  var total = 0.0;
  for (var t = 0; t < steps; t++) {
    var mx = -double.infinity;
    for (var k = 0; k < classes; k++) {
      mx = math.max(mx, scores[t * classes + k]);
    }
    var sum = 0.0;
    for (var k = 0; k < classes; k++) {
      sum += math.exp(scores[t * classes + k] - mx);
    }
    total += 1 / sum; // softmax probability of the best class
  }
  return total / steps;
}

/// An untrained reader measured 0.026 on every cell; trained ones 0.95 and up. The cut-off sits well clear of both.
const double kMinProbePeak = 0.25;

/// True when the reader's output on a probe cell is too undecided for it to have been trained.
bool looksUntrained(List<double> scores, int classes) => meanPeakProbability(scores, classes) < kMinProbePeak;
