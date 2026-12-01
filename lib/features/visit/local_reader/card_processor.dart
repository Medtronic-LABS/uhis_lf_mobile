import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:opencv_dart/opencv_dart.dart' as cv;

/// One handwriting cell of the card's ruled table.
class GridCell {
  final int row; // 0-based among data rows (header row excluded)
  final int col; // 0-based among the data columns
  final cv.Rect box;
  const GridCell(this.row, this.col, this.box);
}

class NoCardFoundException implements Exception {
  final String message;
  NoCardFoundException([this.message = 'No card found in the image']);
  @override
  String toString() => message;
}

/// OpenCV helpers: find the card quadrilateral, flatten it with a perspective transform.
/// All methods are synchronous and CPU-bound -- call them from a background isolate.
class CardProcessor {
  /// ISO/IEC 7810 ID-1 card ratio. Health cards are often different (booklet pages etc).
  // TODO: configure for your card.
  final double targetAspect;

  /// Accepted relative deviation from [targetAspect] (0.25 == +/-25%). Portrait cards are accepted too.
  final double aspectTolerance;

  /// Quads smaller than this fraction of the frame are ignored.
  final double minAreaFraction;

  /// Detection runs on a downscaled copy for speed.
  final int detectMaxSide;

  const CardProcessor({
    this.targetAspect = 1.586,
    this.aspectTolerance = 0.25,
    this.minAreaFraction = 0.10,
    this.detectMaxSide = 800,
  });

  /// Detects the card in [src] (BGR) and returns the flattened card, or throws [NoCardFoundException].
  cv.Mat detectAndCorrect(cv.Mat src) {
    final corners = detectCorners(src);
    if (corners == null) throw NoCardFoundException();
    return warp(src, corners);
  }

  /// Returns the 4 corners (TL, TR, BR, BL) in [src] pixel coordinates, or null if no card-like quad is found.
  List<cv.Point2f>? detectCorners(cv.Mat src) {
    final scale = math.min(1.0, detectMaxSide / math.max(src.cols, src.rows));
    final small = scale < 1.0 ? cv.resize(src, ((src.cols * scale).round(), (src.rows * scale).round())) : src;

    final gray = cv.cvtColor(small, cv.COLOR_BGR2GRAY);
    final blur = cv.gaussianBlur(gray, (5, 5), 0);
    final edges = cv.canny(blur, 50, 150);
    final kernel = cv.getStructuringElement(cv.MORPH_RECT, (5, 5));
    final closed = cv.dilate(edges, kernel);

    final (contours, _) = cv.findContours(closed, cv.RETR_LIST, cv.CHAIN_APPROX_SIMPLE);
    final frameArea = small.cols * small.rows.toDouble();

    // Largest first.
    final candidates = <(double, cv.VecPoint)>[
      for (var i = 0; i < contours.length; i++) (cv.contourArea(contours[i]), contours[i]),
    ]..sort((a, b) => b.$1.compareTo(a.$1));

    List<cv.Point2f>? best;
    for (final (area, contour) in candidates) {
      if (area < frameArea * minAreaFraction) break; // sorted: the rest are smaller
      final approx = cv.approxPolyDP(contour, 0.02 * cv.arcLength(contour, true), true);
      if (approx.length != 4) continue;
      final ordered = _orderCorners([for (var i = 0; i < 4; i++) (approx[i].x.toDouble(), approx[i].y.toDouble())]);
      if (!_aspectOk(ordered)) continue;
      best = [for (final p in ordered) cv.Point2f(p.$1 / scale, p.$2 / scale)];
      break; // largest valid quad wins
    }
    return best;
  }

  /// Perspective-transforms [corners] (TL, TR, BR, BL) of [src] into an upright rectangle.
  cv.Mat warp(cv.Mat src, List<cv.Point2f> corners) {
    final (tl, tr, br, bl) = (corners[0], corners[1], corners[2], corners[3]);
    final w = math.max(_dist(tl, tr), _dist(bl, br)).round();
    final h = math.max(_dist(tl, bl), _dist(tr, br)).round();
    final srcPts = cv.VecPoint2f.fromList(corners);
    final dstPts = cv.VecPoint2f.fromList([
      cv.Point2f(0, 0),
      cv.Point2f(w - 1.0, 0),
      cv.Point2f(w - 1.0, h - 1.0),
      cv.Point2f(0, h - 1.0),
    ]);
    final m = cv.getPerspectiveTransform2f(srcPts, dstPts);
    return cv.warpPerspective(src, m, (w, h), borderValue: cv.Scalar(255, 255, 255, 0));
  }

  /// Finds the cells of the ruled table on a flattened [card] by detecting the long horizontal and
  /// vertical lines. Returns a complete rows x [dataCols] grid of cells (header row and label column excluded).
  // TODO: configure for your card (dataCols).
  List<GridCell> findGridCells(cv.Mat card, {int dataCols = 5}) {
    final w = card.cols, h = card.rows;
    final gray = cv.cvtColor(card, cv.COLOR_BGR2GRAY);
    final bw = cv.adaptiveThreshold(
        cv.gaussianBlur(gray, (3, 3), 0), 255, cv.ADAPTIVE_THRESH_MEAN_C, cv.THRESH_BINARY_INV, 31, 15);
    final hLines = cv.morphologyEx(bw, cv.MORPH_OPEN, cv.getStructuringElement(cv.MORPH_RECT, (w ~/ 12, 1)));
    final vLines = cv.morphologyEx(bw, cv.MORPH_OPEN, cv.getStructuringElement(cv.MORPH_RECT, (1, h ~/ 14)));
    final thick = math.max(3, w ~/ 280);
    final lines = cv.dilate(
        cv.bitwiseOR(hLines, vLines), cv.getStructuringElement(cv.MORPH_RECT, (thick, thick)));
    final (contours, _) = cv.findContours(cv.bitwiseNOT(lines), cv.RETR_LIST, cv.CHAIN_APPROX_SIMPLE);

    final area = w * h.toDouble();
    final boxes = <cv.Rect>[];
    for (var i = 0; i < contours.length; i++) {
      final r = cv.boundingRect(contours[i]);
      final a = r.width * r.height / area;
      final ratio = r.width / r.height;
      if (a > 0.004 && a < 0.12 && ratio > 0.4 && ratio < 2.5) boxes.add(r);
    }
    if (boxes.isEmpty) return [];

    // A ruling line broken by handwriting yields half-cells and cells merged across rows. Real cells all
    // share one size, so keep only boxes within 35% of the median width and height.
    final ws = boxes.map((b) => b.width).toList()..sort();
    final hs = boxes.map((b) => b.height).toList()..sort();
    final mw = ws[ws.length ~/ 2], mhgt = hs[hs.length ~/ 2];
    boxes.removeWhere((b) => (b.width - mw).abs() > 0.35 * mw || (b.height - mhgt).abs() > 0.35 * mhgt);
    if (boxes.isEmpty) return [];

    // Detected boxes only tell us WHERE the rows and columns are. A broken ruling line (handwriting crossing it)
    // can lose individual cells, even a whole row, so rebuild a complete regular grid from the row / column
    // positions instead of trusting each detected box.
    final colPos = _fillAxis(_cluster([for (final b in boxes) b.x + b.width / 2], mw * 0.5), dataCols: dataCols);
    final rowPos = _fillAxis(_cluster([for (final b in boxes) b.y + b.height / 2], mhgt * 0.5), prependWhileRoom: true);

    final cells = <GridCell>[];
    for (var r = 0; r < rowPos.length; r++) {
      for (var c = 0; c < colPos.length; c++) {
        final x0 = (colPos[c] - mw / 2).round().clamp(0, w - 1);
        final y0 = (rowPos[r] - mhgt / 2).round().clamp(0, h - 1);
        final x1 = (colPos[c] + mw / 2).round().clamp(x0 + 1, w);
        final y1 = (rowPos[r] + mhgt / 2).round().clamp(y0 + 1, h);
        cells.add(GridCell(r, c, cv.Rect(x0, y0, x1 - x0, y1 - y0)));
      }
    }
    return cells;
  }

  /// Groups sorted 1-D positions that lie within [gap] of their neighbour; returns each group's mean.
  List<double> _cluster(List<double> values, double gap) {
    final v = [...values]..sort();
    final groups = <List<double>>[];
    for (final x in v) {
      if (groups.isEmpty || x - groups.last.last > gap) {
        groups.add([x]);
      } else {
        groups.last.add(x);
      }
    }
    return [for (final g in groups) g.reduce((a, b) => a + b) / g.length];
  }

  /// Completes a row / column position list: inserts positions where a gap is a whole number of pitches,
  /// then either keeps the last [dataCols] (columns: the left ones are the label column) and extends right
  /// if short, or (rows) prepends one row at a time while a full pitch of card remains above the first row.
  List<double> _fillAxis(List<double> pos, {int? dataCols, bool prependWhileRoom = false}) {
    if (pos.length < 2) return pos;
    final diffs = [for (var i = 1; i < pos.length; i++) pos[i] - pos[i - 1]]..sort();
    final pitch = diffs[diffs.length ~/ 2];
    final out = <double>[pos.first];
    for (var i = 1; i < pos.length; i++) {
      final k = ((pos[i] - pos[i - 1]) / pitch).round();
      for (var j = 1; j < k; j++) {
        out.add(pos[i - 1] + (pos[i] - pos[i - 1]) * j / k);
      }
      out.add(pos[i]);
    }
    if (dataCols != null) {
      var cols = out.length > dataCols ? out.sublist(out.length - dataCols) : out;
      while (cols.length < dataCols) {
        cols = [...cols, cols.last + pitch];
      }
      return cols;
    }
    if (prependWhileRoom) {
      // The header row is shorter than a body row, so its centre sits above 0.8 pitch; a real missing row does not.
      for (var i = 0; i < 2 && out.first - pitch >= 0.8 * pitch; i++) {
        out.insert(0, out.first - pitch);
      }
    }
    return out;
  }

  bool _aspectOk(List<(double, double)> q) {
    final w = (_d(q[0], q[1]) + _d(q[3], q[2])) / 2;
    final h = (_d(q[0], q[3]) + _d(q[1], q[2])) / 2;
    if (w == 0 || h == 0) return false;
    final ratio = math.max(w, h) / math.min(w, h); // orientation-agnostic
    return (ratio - targetAspect).abs() / targetAspect <= aspectTolerance;
  }

  /// Orders 4 points as TL, TR, BR, BL (sum/diff trick).
  List<(double, double)> _orderCorners(List<(double, double)> p) {
    final bySum = [...p]..sort((a, b) => (a.$1 + a.$2).compareTo(b.$1 + b.$2));
    final byDiff = [...p]..sort((a, b) => (a.$2 - a.$1).compareTo(b.$2 - b.$1));
    return [bySum.first, byDiff.first, bySum.last, byDiff.last];
  }

  double _d((double, double) a, (double, double) b) => math.sqrt(math.pow(a.$1 - b.$1, 2) + math.pow(a.$2 - b.$2, 2));
  double _dist(cv.Point2f a, cv.Point2f b) => _d((a.x, a.y), (b.x, b.y));
}

// ---- img.Image <-> cv.Mat ---------------------------------------------------------------

/// Flutter `image` package -> BGR Mat.
cv.Mat imageToBgrMat(img.Image image) {
  final rgba = image.convert(numChannels: 4, format: img.Format.uint8);
  final bytes = rgba.getBytes(order: img.ChannelOrder.rgba);
  final m = cv.Mat.fromList(rgba.height, rgba.width, cv.MatType.CV_8UC4, bytes);
  return cv.cvtColor(m, cv.COLOR_RGBA2BGR);
}

/// BGR Mat -> `image` package Image (RGB).
img.Image bgrMatToImage(cv.Mat bgr) {
  final rgb = cv.cvtColor(bgr, cv.COLOR_BGR2RGB);
  return img.Image.fromBytes(
    width: rgb.cols,
    height: rgb.rows,
    bytes: Uint8List.fromList(rgb.data).buffer,
    numChannels: 3,
  );
}

/// Single-channel Mat -> `image` package grayscale Image.
img.Image grayMatToImage(cv.Mat gray) => img.Image.fromBytes(
      width: gray.cols,
      height: gray.rows,
      bytes: Uint8List.fromList(gray.data).buffer,
      numChannels: 1,
    );
