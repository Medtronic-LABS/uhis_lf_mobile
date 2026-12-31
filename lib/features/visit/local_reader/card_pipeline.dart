import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:image/image.dart' as img;
import 'package:opencv_dart/opencv_dart.dart' as cv;

import 'anc_reader.dart';
import 'card_pack.dart';
import 'card_processor.dart';
import 'card_result.dart';
import 'normalization.dart';

export 'card_result.dart';

/// photo -> match against every installed pack's template -> straighten -> cut cells with that pack's grid -> read each cell.
/// Throws [NoCardFoundException] when no installed pack matches; nothing is read in that case.
class CardPipeline {
  final List<AncReader> readers;
  CardPipeline(this.readers);

  /// Debug only: a folder to write the straightened card into, to see what the reader was given.
  static String? debugDumpDir;

  Future<CardResult> process(Uint8List imageBytes, {NormalizeMethod? normalize, int? onlyVisit}) async {
    // onlyVisit (0-based): cut and read just that visit's column, not the whole card
    if (readers.isEmpty) throw StateError('no card pack installed');
    final packs = [for (final r in readers) r.pack];
    final clock = Stopwatch()..start();
    final dumpDir = debugDumpDir;
    final stage = await Isolate.run(() {
      final decoded = img.decodeImage(imageBytes);
      if (decoded == null) throw const FormatException('Could not decode image');
      final photo = imageToBgrMat(img.bakeOrientation(decoded));
      CardPack? best;
      AncAligner? bestAligner;
      cv.Mat? bestCard;
      var bestInliers = -1;
      var bestMethod = NormalizeMethod.flatten;
      final misses = <String>[];
      final tried = <String>[];
      for (final pk in packs) {
        final aligner = AncAligner(pk);
        try {
          final method = resolveNormalize(pk.preprocess.normalizeDefault, normalize, pk.preprocess.normalizeReference);
          final card = aligner.align(photo, cv.imdecode(pk.templatePng, cv.IMREAD_GRAYSCALE), AncGrid.fromJson(pk.grid), method: method);
          tried.add('${pk.id} v${pk.version}: ${aligner.lastInliers} inliers (needs ${pk.match.minInliers})');
          // a pack that can read beats one that cannot, whatever their inliers; between equals the stronger match wins
          final better = best == null || (pk.canRead && !best.canRead) || (pk.canRead == best.canRead && aligner.lastInliers > bestInliers);
          if (better) {
            best = pk;
            bestAligner = aligner;
            bestCard = card;
            bestInliers = aligner.lastInliers;
            bestMethod = method;
          }
        } on NoCardFoundException catch (e) {
          misses.add(e.message);
          tried.add('${pk.id} v${pk.version}: ${e.message}');
        }
      }
      if (best == null || bestAligner == null || bestCard == null) {
        throw NoCardFoundException('Unknown card: no installed pack matches this photo (${misses.join('; ')})');
      }
      final g = AncGrid.fromJson(best.grid);
      final cells = bestAligner.cells(bestCard, g, method: bestMethod,
          include: onlyVisit == null ? null : (r, c) => g.visitAt(r, c) == onlyVisit);
      final jpeg = cv.imencode('.jpg', bestCard, params: cv.VecI32.fromList([cv.IMWRITE_JPEG_QUALITY, 85])).$2;
      return (cells, best.id, bestMethod, bestInliers, dumpDir == null ? null : cv.imencode('.png', bestCard).$2, jpeg, bestCard.cols, bestCard.rows, tried);
    });

    for (final line in stage.$9) {
      debugPrint('LOCALREAD match $line');
    }
    if (dumpDir != null && stage.$5 != null) File('$dumpDir/card.png').writeAsBytesSync(stage.$5!);
    final findCard = clock.elapsed;
    debugPrint('LOCALREAD cut ${stage.$1.length} cells${onlyVisit == null ? ' (whole card)' : ' (visit ${onlyVisit + 1} only)'}');
    final reader = readers.firstWhere((r) => r.pack.id == stage.$2);
    final grid = reader.grid;
    final results = <CellResult>[];
    for (final c in stage.$1) {
      final field = grid.fieldAt(c.row, c.col);
      final fi = grid.fieldIndexAt(c.row, c.col), visit = grid.visitAt(c.row, c.col);
      // free-text fields (eye exam, referral...) have no reader: the cell is shown as it is, not read as digits
      if (c.pixels == null || reader.pack.fields[field]?.kind == 'text') {
        results.add(CellResult(fi, visit, '', 0, false, c.cropPng, box: c.box));
        continue;
      }
      final r = reader.readCell(c, field);
      results.add(CellResult(fi, visit, r.text, r.confidence, reader.plausible(field, r.text), c.cropPng, margin: r.margin, byGrammar: r.byGrammar, box: c.box));
    }
    return CardResult(reader.pack, grid.fieldKeys, results, stage.$3, stage.$4, findCard, clock.elapsed - findCard,
        cardImage: stage.$6, cardWidth: stage.$7, cardHeight: stage.$8);
  }
}
