/// Cells written on two lines, split into two pieces the reader can read as one line each (a port of studio/subcells.py).
///
///   stacked   a date written as day.month over a fraction bar over the year: the bar is the strongest straight, near-level
///             stroke across the middle of the cell; everything above it is the top piece, everything below the bottom piece,
///             and the bar itself is whited out. With no bar the cut is level through the middle.
///   diagonal  a blood pressure either side of a printed diagonal: the printed diagonal is whited out, then the cell is cut along the
///             line from its bottom-left to its top-right corner, each side keeping a margin so digits that cross the line stay whole.
///
/// Pure Dart on gray bytes (row-major, 255 = white, [w] x [h]); no OpenCV, so it is tested outside the app. The caller removes ruled
/// lines from each piece and fits it to the reader's input, exactly as for a whole cell.
library;

import 'dart:math' as math;
import 'dart:typed_data';

const double kSoft = 0.10; // how far across the diagonal each piece keeps pixels (fraction of the cell)
const int kDark = 150; // a pixel darker than this counts as stroke when looking for the bar and the printed diagonal
const double _barSlope = 0.55; // a fraction bar may rise or fall by this much of its length

class TwoLinePieces {
  final Uint8List first, second; // stacked: top, bottom; diagonal: above-left of the diagonal, below-right of it
  const TwoLinePieces(this.first, this.second);
}

typedef _Line = ({double y0, double slope, double cover});

/// The straight stroke (y = y0 + slope * x) that covers most of the cell's width, among [slopes] and the lines [accept]s; null when none
/// covers [minCover] of the width.
_Line? _bestLine(Uint8List g, int w, int h, Iterable<double> slopes, bool Function(double y0, double slope) accept, double minCover) {
  _Line? best;
  for (final s in slopes) {
    final end = s * (w - 1);
    for (var y0 = -h * 0.1 - math.max(0.0, end); y0 < h * 1.1 - math.min(0.0, end); y0 += 1.0) {
      if (!accept(y0, s)) continue;
      var hit = 0;
      for (var x = 0; x < w; x++) {
        final y = (y0 + s * x).round();
        var dark = false;
        for (var dy = -1; dy <= 1 && !dark; dy++) {
          final yy = y + dy;
          if (yy >= 0 && yy < h && g[yy * w + x] < kDark) dark = true;
        }
        if (dark) hit++;
      }
      final cover = hit / w;
      if (cover >= minCover && (best == null || cover > best.cover)) best = (y0: y0, slope: s, cover: cover);
    }
  }
  return best;
}

({double y0, double slope})? _findBar(Uint8List g, int w, int h) {
  final slopes = [for (var i = -11; i <= 11; i++) i * _barSlope / 11];
  final b = _bestLine(g, w, h, slopes, (y0, s) {
    final mid = y0 + s * (w - 1) / 2;
    return mid >= h * 0.3 && mid <= h * 0.7;
  }, 0.4);
  if (b == null) return null;
  // refine: the grid search only knows slopes in steps, so fit a straight line through the stroke pixels near it
  var n = 0;
  double sx = 0, sy = 0, sxx = 0, sxy = 0;
  for (var x = 0; x < w; x++) {
    final yc = b.y0 + b.slope * x;
    for (var y = (yc - 3).round(); y <= (yc + 3).round(); y++) {
      if (y >= 0 && y < h && g[y * w + x] < kDark) {
        n++;
        sx += x;
        sy += y;
        sxx += x * x.toDouble();
        sxy += x * y.toDouble();
      }
    }
  }
  final den = n * sxx - sx * sx;
  if (n < 10 || den.abs() < 1e-9) return (y0: b.y0, slope: b.slope);
  final slope = (n * sxy - sx * sy) / den;
  return (y0: (sy - slope * sx) / n, slope: slope);
}

/// Whites out the printed diagonal when one runs corner to corner (slope about -h/w); a cell without one is left as it is.
Uint8List _eraseDiagonal(Uint8List g, int w, int h) {
  final nominal = -h / w;
  final b = _bestLine(g, w, h, [for (var i = -4; i <= 4; i++) nominal * (1 + i * 0.08)], (y0, s) => true, 0.75);
  if (b == null) return g;
  final out = Uint8List.fromList(g);
  for (var x = 0; x < w; x++) {
    final y = (b.y0 + b.slope * x).round();
    for (var dy = -2; dy <= 2; dy++) {
      final yy = y + dy;
      if (yy >= 0 && yy < h) out[yy * w + x] = 255;
    }
  }
  return out;
}

TwoLinePieces splitTwoLine(Uint8List gray, int w, int h, String layout) {
  if (gray.length != w * h) throw ArgumentError('gray has ${gray.length} bytes, expected ${w * h}');
  if (math.min(w, h) < 8) throw ArgumentError('cell is too small to split');
  final a = Uint8List(w * h)..fillRange(0, w * h, 255), b = Uint8List(w * h)..fillRange(0, w * h, 255);
  if (layout == 'stacked') {
    final bar = _findBar(gray, w, h) ?? (y0: h / 2, slope: 0.0);
    final gap = math.max(3.0, h * 0.03); // half the bar's thickness plus a little: the bar itself is in neither piece
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final line = bar.y0 + bar.slope * x;
        if (y < line - gap) a[y * w + x] = gray[y * w + x];
        if (y > line + gap) b[y * w + x] = gray[y * w + x];
      }
    }
  } else if (layout == 'diagonal') {
    final g = _eraseDiagonal(gray, w, h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final s = x / w + y / h; // 1 on the diagonal, below 1 above-left of it, above 1 below-right of it
        if (s < 1 + kSoft) a[y * w + x] = g[y * w + x];
        if (s > 1 - kSoft) b[y * w + x] = g[y * w + x];
      }
    }
  } else {
    throw ArgumentError('$layout has no pieces');
  }
  return TwoLinePieces(a, b);
}

/// The whole-cell text from the two read pieces (studio/subcells.py `join`): empty unless both pieces read something.
String joinPieces(String layout, String a, String b) {
  if (a.isEmpty || b.isEmpty) return '';
  return layout == 'stacked' ? '${a.replaceAll('.', '/')}/$b' : '$a/$b';
}
