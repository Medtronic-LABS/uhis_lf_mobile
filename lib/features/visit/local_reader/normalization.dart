/// Photo normalization for the ANC reader: which options exist, and the pixel statistics behind them.
///
/// The reader takes raw gray levels, so a washed-out, shadowed or colour-cast phone photo can throw it off. On held-out scan
/// pages with simulated bad photos (banglahandwriting/work_phaseA/preproc_test.py), matching the page's gray mean/std to the scans
/// the reader was trained on lifted the worst case from 21% to 59% exact match at no cost on clean scans; CLAHE and
/// min-channel were worse than doing nothing, so they are not offered.
///
/// Pure Dart (no OpenCV types): the lookup tables are built here and applied with `cv.LUT` by the caller, which keeps the numbers
/// testable outside the Flutter native-asset build (see banglahandwriting/cardpack/dart_check).
library;

import 'dart:math' as math;
import 'dart:typed_data';

enum NormalizeMethod {
  /// Divide by the blurred page background (what the app did before this option existed). Evens out shadows, not contrast.
  flatten('flatten', 'Even out shadows',
      'The original clean-up. Fixes shadows well; does not fix washed-out contrast.'),

  /// Match the page's mean and spread of gray to the scans the reader was trained on (needs the pack's reference).
  contrastMatch('contrast_match', 'Match contrast to training scans',
      'Best on held-out tests: shadows and washed-out photos recovered, nothing lost on clean scans.'),

  /// Stretch each cell between its own 2nd and 98th percentile.
  cellStretch('cell_stretch', 'Stretch each cell',
      'Good on shadows and low contrast; slightly worse than matching on clean or colour-cast photos.'),

  /// Even out shadows, then stretch each cell.
  flattenCellStretch('flatten_cell_stretch', 'Even out shadows, then stretch each cell',
      'Steady across conditions but a little below the other two on clean scans.'),

  /// Raw gray, exactly as the reader was trained.
  none('none', 'No clean-up',
      'Best on clean scans, but collapses on shadows and washed-out photos.');

  final String id;
  final String label;
  final String help;
  const NormalizeMethod(this.id, this.label, this.help);

  bool get needsReference => this == contrastMatch;
  bool get flattensPage => this == flatten || this == flattenCellStretch;
  bool get stretchesCells => this == cellStretch || this == flattenCellStretch;

  static NormalizeMethod? fromId(String? id) {
    for (final m in values) {
      if (m.id == id) return m;
    }
    return null;
  }
}

/// Gray-level mean and standard deviation of the scans a reader was trained on.
class NormalizeReference {
  final double mean, std;
  const NormalizeReference(this.mean, this.std);
}

/// The method to use: the person's choice if the pack can honour it, else the pack's default, else flatten (today's behaviour).
NormalizeMethod resolveNormalize(NormalizeMethod packDefault, NormalizeMethod? choice, NormalizeReference? reference) {
  bool ok(NormalizeMethod m) => !m.needsReference || reference != null;
  if (choice != null && ok(choice)) return choice;
  return ok(packDefault) ? packDefault : NormalizeMethod.flatten;
}

/// Counts of each gray level 0..255. [mask], when given, restricts the count to pixels where mask != 0 (the part of the page
/// the photo really covered, so white fill outside the photo does not skew the statistics).
List<int> histogram256(Uint8List pixels, {Uint8List? mask}) {
  final h = List<int>.filled(256, 0);
  if (mask == null) {
    for (var i = 0; i < pixels.length; i++) {
      h[pixels[i]]++;
    }
  } else {
    for (var i = 0; i < pixels.length; i++) {
      if (mask[i] != 0) h[pixels[i]]++;
    }
  }
  return h;
}

int histogramTotal(List<int> hist) => hist.fold(0, (a, b) => a + b);

/// Mean and population standard deviation (numpy's `std`) of the pixels behind [hist].
({double mean, double std}) histogramStats(List<int> hist) {
  final n = histogramTotal(hist);
  if (n == 0) return (mean: 0, std: 0);
  var s = 0.0;
  for (var v = 0; v < 256; v++) {
    s += v * hist[v];
  }
  final mean = s / n;
  var q = 0.0;
  for (var v = 0; v < 256; v++) {
    final d = v - mean;
    q += d * d * hist[v];
  }
  return (mean: mean, std: math.sqrt(q / n));
}

int _clamp255(double v) => v < 0 ? 0 : (v > 255 ? 255 : (v + 0.5).floor());

/// Lookup table that moves a page with histogram [hist] to the reference mean and std: out = (v - mean) / std * refStd + refMean.
/// Falls back to the identity when the page is flat (std ~ 0), so a blank photo is not blown up.
Uint8List contrastMatchLut(List<int> hist, NormalizeReference ref) {
  final s = histogramStats(hist);
  final lut = Uint8List(256);
  if (s.std < 1.0) {
    for (var v = 0; v < 256; v++) {
      lut[v] = v;
    }
    return lut;
  }
  for (var v = 0; v < 256; v++) {
    lut[v] = _clamp255((v - s.mean) / (s.std + 1e-6) * ref.std + ref.mean);
  }
  return lut;
}

/// The value at position q/100 * (n - 1) of the sorted pixels, interpolating linearly (numpy's default percentile).
double histogramPercentile(List<int> hist, double q) {
  final n = histogramTotal(hist);
  if (n == 0) return 0;
  final pos = q / 100.0 * (n - 1);
  final k = pos.floor();
  final frac = pos - k;
  int orderStat(int idx) {
    var seen = 0;
    for (var v = 0; v < 256; v++) {
      seen += hist[v];
      if (seen > idx) return v;
    }
    return 255;
  }

  final a = orderStat(k);
  final b = k + 1 < n ? orderStat(k + 1) : a;
  return a + (b - a) * frac;
}

/// Lookup table that stretches [lo]th..[hi]th percentile to 0..255. Identity when the cell has almost no range (blank cell):
/// stretching that would only magnify paper texture.
Uint8List percentileStretchLut(List<int> hist, {double lo = 2, double hi = 98, double minRange = 20}) {
  final a = histogramPercentile(hist, lo), b = histogramPercentile(hist, hi);
  final lut = Uint8List(256);
  if (b - a < minRange) {
    for (var v = 0; v < 256; v++) {
      lut[v] = v;
    }
    return lut;
  }
  for (var v = 0; v < 256; v++) {
    lut[v] = _clamp255((v - a) * 255.0 / (b - a));
  }
  return lut;
}
