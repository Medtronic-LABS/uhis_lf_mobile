import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:onnxruntime/onnxruntime.dart';
import 'package:opencv_dart/opencv_dart.dart' as cv;
import 'package:tflite_flutter/tflite_flutter.dart' as tfl;

import 'card_pack.dart';
import 'cell_box.dart';
import 'grammar_decode.dart' as grammar;
import 'two_line.dart';
import 'card_processor.dart' show NoCardFoundException;
import 'homography_sanity.dart';
import 'normalization.dart';
import 'pack_store.dart';
import 'plausibility.dart';
import 'reader_probe.dart';

/// ANC card: align the photo to the blank template by SIFT feature matching (port of anc_pipeline.py's align
/// stage), cut every field x visit-column cell with grid.json, and read each cell with the ANC CRNN (crnn.onnx)
/// using that field's allowed-class mask (port of train_crnn.ipynb / main.dart).

/// Row / column line positions on the blank template (the pack's grid.json), in template pixels.
class AncGrid {
  final int imageW, imageH;
  final List<String> rows;
  final double yRefTop, yRefBot;
  final List<double> colLinesTop, colLinesBot;
  final List<List<double>> rowLinesByCol; // [col][row 0..rows.length]

  /// `rows` (each grid row is a field, each column a visit) or `columns` (each grid column is a field named in [cols], each row a visit).
  final String axis;
  final List<String> cols;

  AncGrid._(this.imageW, this.imageH, this.rows, this.yRefTop, this.yRefBot, this.colLinesTop, this.colLinesBot,
      this.rowLinesByCol, this.axis, this.cols);

  bool get fieldsAreColumns => axis == 'columns';

  /// The field a cell belongs to, and which visit it is (0-based), from its position in the grid.
  String fieldAt(int row, int col) => fieldsAreColumns ? cols[col] : rows[row];
  int visitAt(int row, int col) => fieldsAreColumns ? row : col;
  int fieldIndexAt(int row, int col) => fieldsAreColumns ? col : row;

  /// Field keys in display order, and how many visits the card has.
  List<String> get fieldKeys => fieldsAreColumns ? cols : rows;
  int get nVisits => fieldsAreColumns ? rows.length : nCols;

  factory AncGrid.fromJson(Map<String, dynamic> j) {
    List<double> d(dynamic l) => (l as List).map((e) => (e as num).toDouble()).toList();
    final size = (j['image_size'] as List).map((e) => (e as num).toInt()).toList();
    return AncGrid._(
      size[0],
      size[1],
      (j['rows'] as List).cast<String>(),
      (j['y_ref_top'] as num).toDouble(),
      (j['y_ref_bot'] as num).toDouble(),
      d(j['col_lines_top']),
      d(j['col_lines_bot']),
      (j['row_lines_by_col'] as List).map(d).toList(),
      (j['axis'] as String?) ?? 'rows',
      ((j['cols'] as List?) ?? const []).cast<String>(),
    );
  }

  int get nCols => colLinesTop.length - 1;
  double xAt(double top, double bot, double y) => top + (bot - top) * (y - yRefTop) / (yRefBot - yRefTop);
}

/// One cell ready for the model: 48x192 gray (ink dark on white, left-aligned) or null when blank.
class AncCellInput {
  final int row, col;
  final Uint8List? pixels;

  /// For a cell written on two lines (two_line.dart): the second piece; [pixels] is then the first.
  final Uint8List? pixels2;
  final Uint8List cropPng;

  /// Where the cell sits on the straightened card (for drawing it back onto the card).
  final CellBox? box;
  const AncCellInput(this.row, this.col, this.pixels, this.cropPng, {this.pixels2, this.box});
}

class AncAligner {
  static const int modelH = 48, modelW = 192;

  /// All matching / preprocessing numbers come from the pack (manifest.json), not from constants here.
  final CardPack pack;
  AncAligner(this.pack) {
    if (pack.inputH != modelH || pack.inputW != modelW) {
      throw PackException('${pack.id}: reader input ${pack.inputH}x${pack.inputW} is not supported (app feeds ${modelH}x$modelW)');
    }
  }

  /// RANSAC inliers of the last successful [align] (how well the photo matched this pack's template).
  int lastInliers = 0;

  /// Photo -> upright template-sized gray card. Throws [NoCardFoundException] when the card is not recognised.
  cv.Mat align(cv.Mat photoBgr, cv.Mat templateHalfGray, AncGrid grid, {NormalizeMethod method = NormalizeMethod.flatten}) {
    final detectLong = pack.match.detectLongSide.toDouble();
    final p = math.min(1.0, detectLong / math.max(photoBgr.cols, photoBgr.rows));
    final gray = cv.cvtColor(photoBgr, cv.COLOR_BGR2GRAY);
    final small = p < 1.0 ? cv.resize(gray, ((gray.cols * p).round(), (gray.rows * p).round())) : gray;

    // SIFT.create() maps to a native symbol this opencv_dart build lacks; the default constructor works.
    final sift = cv.SIFT.empty();
    final (tk, td) = sift.detectAndCompute(templateHalfGray, cv.Mat.empty());
    final (pk, pd) = sift.detectAndCompute(small, cv.Mat.empty());
    if (pk.length < 10 || tk.length < 10) throw NoCardFoundException('unknown card type for ${pack.id} (too few features: photo ${pk.length}, template ${tk.length}, needs 10 of each)');

    final knn = cv.BFMatcher.create().knnMatch(pd, td, 2);
    final src = <cv.Point2f>[], dst = <cv.Point2f>[];
    for (var i = 0; i < knn.length; i++) {
      final m = knn[i];
      if (m.length == 2 && m[0].distance < pack.match.ratio * m[1].distance) {
        final a = pk[m[0].queryIdx], b = tk[m[0].trainIdx];
        src.add(cv.Point2f(a.x, a.y));
        dst.add(cv.Point2f(b.x, b.y));
      }
    }
    if (src.length < pack.match.minMatches) throw NoCardFoundException('unknown card type for ${pack.id} (${src.length} good matches, needs ${pack.match.minMatches}; photo ${pk.length} features, template ${tk.length})');

    final mask = cv.Mat.empty();
    final h = cv.findHomography(cv.Mat.fromVec(cv.VecPoint2f.fromList(src)), cv.Mat.fromVec(cv.VecPoint2f.fromList(dst)),
        method: cv.RANSAC, ransacReprojThreshold: pack.match.ransacPx, mask: mask);
    if (h.isEmpty) throw NoCardFoundException('ANC card not recognised (no homography)');
    var inliers = 0;
    for (final b in mask.data) {
      if (b != 0) inliers++;
    }
    if (inliers < pack.match.minInliers) throw NoCardFoundException('unknown card type for ${pack.id} ($inliers inliers, needs ${pack.match.minInliers})');

    // photo full-res -> photo small (p) -> template image (H) -> grid image (x pack.gridScale: 2 for ANC, whose template is half the grid's size; 1 for cards whose template is the grid's size)
    double hv(int r, int c) => h.at<double>(r, c);
    final hh = [
      [hv(0, 0), hv(0, 1), hv(0, 2)],
      [hv(1, 0), hv(1, 1), hv(1, 2)],
      [hv(2, 0), hv(2, 1), hv(2, 2)],
    ];
    final bad = homographyProblem(hh, small.cols.toDouble(), small.rows.toDouble(), templateHalfGray.cols.toDouble(), templateHalfGray.rows.toDouble());
    if (bad != null) throw NoCardFoundException('unknown card type for ${pack.id} ($inliers inliers but implausible outline: $bad)');
    lastInliers = inliers;
    final scaleP = [[p, 0.0, 0.0], [0.0, p, 0.0], [0.0, 0.0, 1.0]];
    final g = pack.gridScale;
    final scale2 = [[g, 0.0, 0.0], [0.0, g, 0.0], [0.0, 0.0, 1.0]];
    final m = _mul(scale2, _mul(hh, scaleP));
    final mm = cv.Mat.fromList(3, 3, cv.MatType.CV_64FC1, [for (final r in m) ...r]);
    final warped = cv.warpPerspective(gray, mm, (grid.imageW, grid.imageH), borderValue: cv.Scalar(255, 255, 255, 0));
    return _normalizePage(warped, gray, mm, grid, method);
  }

  List<List<double>> _mul(List<List<double>> a, List<List<double>> b) => [
        for (var i = 0; i < 3; i++)
          [for (var j = 0; j < 3; j++) a[i][0] * b[0][j] + a[i][1] * b[1][j] + a[i][2] * b[2][j]],
      ];

  /// Page-level clean-up for [method] (see normalization.dart). Cell-level stretching happens later, in [cells].
  cv.Mat _normalizePage(cv.Mat warped, cv.Mat photoGray, cv.Mat toCard, AncGrid grid, NormalizeMethod method) {
    switch (method) {
      case NormalizeMethod.flatten:
      case NormalizeMethod.flattenCellStretch:
        return _flatten(warped);
      case NormalizeMethod.none:
      case NormalizeMethod.cellStretch:
        return warped;
      case NormalizeMethod.contrastMatch:
        final ref = pack.preprocess.normalizeReference;
        if (ref == null) return _flatten(warped); // cannot match without the pack's reference: today's behaviour
        // Only the part of the card the photo covered counts: the white fill outside it would skew the statistics.
        final covered = cv.warpPerspective(cv.Mat.ones(photoGray.rows, photoGray.cols, cv.MatType.CV_8UC1), toCard, (grid.imageW, grid.imageH),
            flags: cv.INTER_NEAREST, borderValue: cv.Scalar(0, 0, 0, 0));
        final hist = histogram256(warped.data, mask: covered.data);
        if (histogramTotal(hist) < 0.05 * grid.imageW * grid.imageH) return warped; // photo covers too little of the card to judge
        return cv.LUT(warped, cv.Mat.fromList(1, 256, cv.MatType.CV_8UC1, contrastMatchLut(hist, ref).toList()));
    }
  }

  /// Stretch one cell between its own 2nd and 98th percentile (blank cells are left alone).
  cv.Mat _stretchCell(cv.Mat crop) =>
      cv.LUT(crop, cv.Mat.fromList(1, 256, cv.MatType.CV_8UC1, percentileStretchLut(histogram256(crop.data)).toList()));

  /// Even out lighting / paper colour so a phone photo looks like the flat scans the reader was trained on.
  cv.Mat _flatten(cv.Mat gray) {
    final k = pack.preprocess.flattenKernel;
    final bg = cv.gaussianBlur(cv.dilate(gray, cv.getStructuringElement(cv.MORPH_RECT, (k, k))), (k, k), 0);
    return cv.divide(gray, bg, scale: 255 / 0.8);
  }

  /// Every field x visit cell of [card] (template-sized gray), as model inputs; [include] limits it to some cells.
  List<AncCellInput> cells(cv.Mat card, AncGrid grid, {NormalizeMethod method = NormalizeMethod.flatten, bool Function(int row, int col)? include}) {
    final margin = pack.preprocess.cellMargin.toDouble();
    final out = <AncCellInput>[];
    for (var c = 0; c < grid.nCols; c++) {
      final rl = grid.rowLinesByCol[c];
      for (var ri = 0; ri < grid.rows.length; ri++) {
        if (include != null && !include(ri, c)) continue; // only the cells asked for are cut
        final yMid = (rl[ri] + rl[ri + 1]) / 2.0;
        final xa = grid.xAt(grid.colLinesTop[c], grid.colLinesBot[c], yMid) - margin;
        final xb = grid.xAt(grid.colLinesTop[c + 1], grid.colLinesBot[c + 1], yMid) + margin;
        final rowH = rl[ri + 1] - rl[ri];
        final my = math.min(margin, math.max(2.0, rowH / 6));
        final x0 = xa.round().clamp(0, card.cols - 1);
        final x1 = xb.round().clamp(x0 + 1, card.cols);
        final y0 = (rl[ri] - my).round().clamp(0, card.rows - 1);
        final y1 = (rl[ri + 1] + my).round().clamp(y0 + 1, card.rows);
        final box = CellBox(x0, y0, x1 - x0, y1 - y0);
        final cut = cv.Mat.fromMat(card, copy: true, roi: cv.Rect(x0, y0, x1 - x0, y1 - y0));
        final crop = method.stretchesCells ? _stretchCell(cut) : cut;
        final spec = pack.fields[grid.fieldAt(ri, c)];
        if (spec != null && spec.isTwoLine) {
          // two lines: cut the cell into its pieces, clean and fit each as a whole cell is; both must hold writing or the cell reads as blank
          final w = crop.cols, h = crop.rows;
          final pcs = splitTwoLine(Uint8List.fromList(crop.data), w, h, spec.layout);
          Uint8List? fit(Uint8List b, int minDark) {
            final m = cv.Mat.fromList(h, w, cv.MatType.CV_8UC1, b);
            return _prepare(pack.preprocess.removeLines ? _removeLines(m) : m, minDark: minDark);
          }

          // The ink gate is judged on the whole cell, as Card Studio does when it decides which cells to label; each piece then only
          // needs a little ink of its own (its share of a thin pen stroke is far below the whole-cell minimum).
          final whole = _prepare(pack.preprocess.removeLines ? _removeLines(crop) : crop);
          final a = whole == null ? null : fit(pcs.first, minPieceDark), b = whole == null ? null : fit(pcs.second, minPieceDark);
          out.add(a == null || b == null ? AncCellInput(ri, c, null, _png(crop), box: box) : AncCellInput(ri, c, a, _png(crop), pixels2: b, box: box));
          continue;
        }
        final clean = pack.preprocess.removeLines ? _removeLines(crop) : crop;
        final pixels = _prepare(clean);
        out.add(AncCellInput(ri, c, pixels, _png(crop), box: box));
      }
    }
    return out;
  }

  /// Erase the printed ruled lines (cell borders, neighbouring rows' lines) from a cell crop. A blank cell is then
  /// really blank, and handwriting is not fused to the frame. Lines are long and thin, so a morphological opening
  /// with a long 1-pixel kernel keeps only them; pen strokes are shorter than 60% of the cell and survive.
  cv.Mat _removeLines(cv.Mat gray) {
    // Generous threshold on purpose: only long thin structures survive the opening below, so pale ruled lines
    // are caught without catching pen strokes.
    final (_, ink) = cv.threshold(gray, 200, 255, cv.THRESH_BINARY_INV);
    final kh = math.max(9, (gray.cols * 0.6).round());
    final kv = math.max(9, (gray.rows * 0.6).round());
    final hLines = cv.morphologyEx(ink, cv.MORPH_OPEN, cv.getStructuringElement(cv.MORPH_RECT, (kh, 1)));
    final vLines = cv.morphologyEx(ink, cv.MORPH_OPEN, cv.getStructuringElement(cv.MORPH_RECT, (1, kv)));
    final lines = cv.dilate(cv.bitwiseOR(hLines, vLines), cv.getStructuringElement(cv.MORPH_RECT, (7, 7)));
    return cv.bitwiseOR(gray, lines); // line pixels -> 255 (white)
  }

  Uint8List _png(cv.Mat gray) => cv.imencode('.png', gray).$2;

  /// Dark pixels a piece of a two-line cell needs of its own, once the whole cell has passed the ink gate.
  static const int minPieceDark = 3;

  /// Gate on real dark ink (blank cells never reach the model), then fit to 48 high keeping aspect, pad white.
  Uint8List? _prepare(cv.Mat gray, {int? minDark}) {
    // Count ink only in the cell interior: the crop's margin contains the printed cell borders and neighbouring
    // rows' lines, which are dark but are not handwriting (blank cells were read as 'y', '9', '-').
    final px = gray.data;
    final w = gray.cols, h = gray.rows;
    final ix0 = (w * 0.12).round(), ix1 = w - ix0, iy0 = (h * 0.2).round(), iy1 = h - iy0;
    var dark = 0;
    for (var y = iy0; y < iy1; y++) {
      for (var x = ix0; x < ix1; x++) {
        if (px[y * w + x] < pack.preprocess.darkBelow) dark++;
      }
    }
    final inner = math.max(1, (ix1 - ix0) * (iy1 - iy0));
    if (minDark != null) {
      if (dark < minDark) return null;
    } else if (dark < pack.preprocess.minDarkPixels || dark / inner < pack.preprocess.minDarkFraction) {
      return null;
    }
    final scale = modelH / gray.rows;
    final nw = math.min(modelW, math.max(1, (gray.cols * scale).round()));
    final r = cv.resize(gray, (nw, modelH), interpolation: cv.INTER_AREA).data;
    final canvas = Uint8List(modelH * modelW)..fillRange(0, modelH * modelW, 255);
    for (var y = 0; y < modelH; y++) {
      canvas.setRange(y * modelW, y * modelW + nw, r, y * nw);
    }
    return canvas;
  }
}

class AncRead {
  final String text;
  final double confidence; // greedy: lowest per-character probability; grammar: min(1, exp(margin)), or the posterior when the field says grammar_confidence: posterior (CARDPACK.md)

  /// How sure the read is on a scale that does not saturate at 1 (confidence does): the grammar margin, or log(confidence) for a greedy read.
  /// Higher is surer. Used to rank cells against each other.
  final double margin;
  final bool byGrammar;
  AncRead(this.text, this.confidence, {double? margin, this.byGrammar = false}) : margin = margin ?? (confidence > 0 ? math.log(confidence) : -99);
}

/// Which runtime runs the reader. TFLite needs a pack that carries `reader.tflite`; without one the ONNX reader is used.
enum ReaderEngine { onnx, tflite }

/// Reads the pack's reader: ONNX Runtime (every pack has it) or TensorFlow Lite (packs from Card Studio 2026-11 on), the same weights.
/// Everything about the card (template, grid, fields, reader) comes from one verified [CardPack].
class AncReader {
  /// Which engine [loadAll] / [load] use when a pack offers both. Set from the settings screen before loading readers.
  static ReaderEngine preferred = ReaderEngine.onnx;

  /// Read every ranged one-line number field against the values it can hold, whatever the pack says. Measured on the ANC card's held-out cells
  /// (studio/numfix.py): numbers 66% -> 74% exact. A pack that sets `decode: grammar` on a field is unaffected by this switch.
  static bool numberGrammar = true;

  static bool _isRangedNumber(FieldSpec s) => s.kind == 'number' && s.range != null && !s.isTwoLine;

  final OrtSession? _session;
  final tfl.Interpreter? _tflite;
  final CardPack pack;
  final List<String> classes;
  final int blankIdx;
  final Map<String, Set<int>> allowed;
  final AncGrid grid;
  final Uint8List templateHalfPng;

  AncReader._(this._session, this._tflite, this.pack, this.classes, this.blankIdx, this.allowed, this.grid, this.templateHalfPng);

  /// The engine actually in use (a pack without `reader.tflite` is always ONNX).
  ReaderEngine get engine => _tflite != null ? ReaderEngine.tflite : ReaderEngine.onnx;

  factory AncReader.fromPack(CardPack pack, {ReaderEngine? engine}) {
    final want = engine ?? preferred;
    final useTflite = want == ReaderEngine.tflite && pack.readerTflite != null;
    return AncReader._(
      useTflite ? null : OrtSession.fromBuffer(pack.readerOnnx, OrtSessionOptions()),
      useTflite ? tfl.Interpreter.fromBuffer(pack.readerTflite!) : null,
      pack,
      pack.classes,
      pack.blankIdx,
      {for (final e in pack.fields.entries) e.key: e.value.allowedIdx},
      AncGrid.fromJson(pack.grid),
      pack.templatePng,
    );
  }

  /// Loads the newest installed pack (or the newest version of [id]). Throws [PackException] when none is usable.
  static Future<AncReader> load({String? id}) async {
    final all = await loadAll();
    final picks = id == null ? all : all.where((r) => r.pack.id == id).toList();
    if (picks.isEmpty) throw PackException(id == null ? 'no card pack installed' : 'card pack "$id" is not installed');
    picks.sort((a, b) => b.pack.version.compareTo(a.pack.version));
    return picks.first;
  }

  /// One reader per installed pack id (newest version of each). A reader that fails [isUntrained] is dropped, so it can never return blank
  /// answers for every cell; when that leaves nothing to read with, [PackUntrainedException] says why.
  static Future<List<AncReader>> loadAll() async {
    final scan = await PackStore.scan();
    final readers = <AncReader>[];
    PackUntrainedException? untrained;
    for (final p in scan.packs.values) {
      final r = AncReader.fromPack(p);
      if (r.isUntrained) {
        untrained ??= PackUntrainedException(p.name, p.version);
        debugPrint('LOCALREAD ${untrained.message}');
        r.close();
      } else {
        readers.add(r);
      }
    }
    if (readers.isEmpty && untrained != null) throw untrained;
    return readers;
  }

  /// Does this reader give a real answer? A blank white cell is run through it: a trained reader is sure it is blank, an untrained one is not sure of anything.
  bool get isUntrained => looksUntrained(_scores(Uint8List(AncAligner.modelH * AncAligner.modelW)..fillRange(0, AncAligner.modelH * AncAligner.modelW, 255)), classes.length);

  /// Review flag for a read, from this pack's field rules.
  CellCheck check(String field, String text, double confidence) => pack.check(field, text, confidence);

  /// Rules-only plausibility (no confidence): is this a value the field can hold?
  bool plausible(String field, String text) => text.isNotEmpty && !pack.check(field, text, 1.0).needsReview;

  /// The reader's raw scores for one 48x192 gray cell: [steps * classes] numbers, step-major. Public so the two engines can be compared on a device.
  List<double> scores(Uint8List gray) => _scores(gray);

  List<double> _scores(Uint8List gray) {
    final input = Float32List(AncAligner.modelH * AncAligner.modelW);
    for (var i = 0; i < input.length; i++) {
      input[i] = (gray[i] / 255.0 - 0.5) / 0.5;
    }
    final flat = <double>[];
    final tf = _tflite;
    if (tf != null) {
      // input [1, H, W, 1], output [T, 1, classes] (CARDPACK.md, "TensorFlow Lite reader")
      final x = [for (var y = 0; y < AncAligner.modelH; y++) [for (var xx = 0; xx < AncAligner.modelW; xx++) [input[y * AncAligner.modelW + xx]]]];
      final steps = tf.getOutputTensor(0).shape[0];
      final out = [for (var t = 0; t < steps; t++) [List<double>.filled(classes.length, 0.0)]];
      tf.run([x], out); // run() takes the one input and wraps it: [x] is the [1, H, W, 1] batch
      for (final step in out) {
        flat.addAll(step[0]);
      }
      return flat;
    }
    final tensor = OrtValueTensor.createTensorWithDataList(input, [1, 1, AncAligner.modelH, AncAligner.modelW]);
    final opts = OrtRunOptions();
    final outs = _session!.run(opts, {'image': tensor});
    tensor.release();
    opts.release();
    void walk(dynamic x) {
      if (x is List) {
        x.forEach(walk);
      } else if (x is num) {
        flat.add(x.toDouble());
      }
    }

    walk(outs[0]?.value);
    for (final o in outs) {
      o?.release();
    }
    return flat;
  }

  /// Best class at every step among [ok] (null: any), repeats merged, blanks dropped; confidence is the lowest character probability.
  AncRead _greedy(List<double> flat, Set<int>? ok) {
    final v = classes.length, steps = flat.length ~/ v;
    final buf = StringBuffer();
    final confs = <double>[];
    var prev = -1;
    for (var t = 0; t < steps; t++) {
      var best = -1;
      var mx = -double.infinity;
      for (var k = 0; k < v; k++) {
        if (ok != null && !ok.contains(k)) continue;
        if (flat[t * v + k] > mx) {
          mx = flat[t * v + k];
          best = k;
        }
      }
      if (best != blankIdx && best != prev && best >= 0) {
        var sum = 0.0;
        for (var k = 0; k < v; k++) {
          if (ok != null && !ok.contains(k)) continue;
          sum += math.exp(flat[t * v + k] - mx);
        }
        buf.write(classes[best]);
        confs.add(1 / sum);
      }
      prev = best;
    }
    return AncRead(buf.toString(), confs.isEmpty ? 0.0 : confs.reduce(math.min));
  }

  /// The field's grammar (grammar_decode.dart) over the classes the field may emit; text is empty when no value fits.
  AncRead _grammar(List<double> flat, FieldSpec spec) {
    final v = classes.length, steps = flat.length ~/ v;
    final idx = spec.allowedIdx.toList()..sort();
    final logits = [for (var t = 0; t < steps; t++) [for (final k in idx) flat[t * v + k]]];
    final r = grammar.decode(logits, [for (final k in idx) classes[k]], idx.indexOf(blankIdx), spec.kind,
        range: spec.range == null ? null : [spec.range!.$1.round(), spec.range!.$2.round()],
        years: spec.dateYears == null ? null : [spec.dateYears!.$1, spec.dateYears!.$2]);
    return AncRead(r.text, r.confidenceFor(spec.decode == 'grammar' ? spec.grammarConfidence : null), margin: r.margin.isFinite ? r.margin : -99, byGrammar: true);
  }

  /// Classes a piece of a two-line cell may be: digits (and, for the top of a stacked date, the day-month separator).
  Set<int> _pieceMask(FieldSpec spec, int piece) {
    final ids = {blankIdx};
    for (final ch in [...'0123456789'.split(''), if (spec.layout == 'stacked' && piece == 0) ...['.', '/', '-']]) {
      final k = classes.indexOf(ch);
      if (k >= 0) ids.add(k);
    }
    return ids;
  }

  /// One whole cell (one line), read with [field]'s mask, or its grammar when the pack says so.
  AncRead read(Uint8List gray, String field) {
    final flat = _scores(gray);
    final spec = pack.fields[field];
    if (spec != null && (spec.decode == 'grammar' || (numberGrammar && _isRangedNumber(spec)))) {
      final r = _grammar(flat, spec);
      if (r.text.isNotEmpty) return r;
    }
    return _greedy(flat, allowed[field]);
  }

  /// A cell cut by [AncAligner.cells]: one line, or two pieces read separately and joined (blank unless both pieces read something).
  AncRead readCell(AncCellInput cell, String field) {
    final spec = pack.fields[field];
    final p2 = cell.pixels2;
    if (spec == null || !spec.isTwoLine || p2 == null) return read(cell.pixels!, field);
    final a = _greedy(_scores(cell.pixels!), _pieceMask(spec, 0)), b = _greedy(_scores(p2), _pieceMask(spec, 1));
    return AncRead(joinPieces(spec.layout, a.text, b.text), math.min(a.confidence, b.confidence));
  }

  void close() {
    _session?.release();
    _tflite?.close();
  }
}
