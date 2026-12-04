import 'dart:convert';
import 'dart:io' show Directory, File, ZLibCodec;
import 'dart:typed_data';

import 'plausibility.dart';
import 'normalization.dart';

/// Card packs (see banglahandwriting/cardpack/CARDPACK.md): one file per card type holding the template, grid, field
/// rules and reader. Pure Dart (no Flutter, OpenCV or ONNX imports) so it can be tested outside the app.

class PackException implements Exception {
  final String message;
  const PackException(this.message);
  @override
  String toString() => 'PackException: $message';
}

/// A pack whose own recorded test results show it cannot read: refused at import and never loaded. [heldOut] is the share of its held-out cells
/// it read exactly right.
class PackTooWeakException extends PackException {
  final String packName;
  final int version;
  final double heldOut;
  PackTooWeakException(this.packName, this.version, this.heldOut)
      : super('$packName v$version read only ${(heldOut * 100).toStringAsFixed(1)}% of its held-out cells (needs at least ${(CardPack.minUsableExact * 100).round()}%)');
}

/// A pack whose reader gives no real answer on a probe cell: its weights were never trained. Raised when a reader is built from it.
class PackUntrainedException extends PackException {
  final String packName;
  final int version;
  PackUntrainedException(this.packName, this.version) : super('$packName v$version has an untrained reader (it answers every cell with near-equal scores)');
}

// ---- SHA-256 (pure Dart; verifies the pack's file hashes) ----------------------------------------------------------
const List<int> _k = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01,
  0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
  0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
  0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08,
  0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

String sha256Hex(Uint8List data) {
  final h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
  final bitLen = data.length * 8;
  final padLen = ((data.length + 9 + 63) ~/ 64) * 64;
  final msg = Uint8List(padLen)..setRange(0, data.length, data);
  msg[data.length] = 0x80;
  final bd = ByteData.view(msg.buffer);
  bd.setUint32(padLen - 8, bitLen ~/ 0x100000000);
  bd.setUint32(padLen - 4, bitLen & 0xffffffff);
  int rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;
  final w = List<int>.filled(64, 0);
  for (var off = 0; off < padLen; off += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] = bd.getUint32(off + i * 4);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var i = 0; i < 64; i++) {
      final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final t1 = (hh + s1 + ch + _k[i] + w[i]) & 0xffffffff;
      final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (s0 + maj) & 0xffffffff;
      hh = g; g = f; f = e; e = (d + t1) & 0xffffffff; d = c; c = b; b = a; a = (t1 + t2) & 0xffffffff;
    }
    h[0] = (h[0] + a) & 0xffffffff; h[1] = (h[1] + b) & 0xffffffff; h[2] = (h[2] + c) & 0xffffffff; h[3] = (h[3] + d) & 0xffffffff;
    h[4] = (h[4] + e) & 0xffffffff; h[5] = (h[5] + f) & 0xffffffff; h[6] = (h[6] + g) & 0xffffffff; h[7] = (h[7] + hh) & 0xffffffff;
  }
  return h.map((x) => x.toRadixString(16).padLeft(8, '0')).join();
}

// ---- zip reading (stored + deflate; no dependency) -----------------------------------------------------------------
const List<String> kPackMembers = ['manifest.json', 'template.png', 'grid.json', 'fields.json', 'reader.onnx', 'fallback.json'];
/// Members a pack may also carry: the same reader for TensorFlow Lite (CARDPACK.md, "TensorFlow Lite reader").
const List<String> kOptionalMembers = ['reader.tflite'];
const int kMaxMemberBytes = 200 * 1024 * 1024;

Map<String, Uint8List> readPackZip(Uint8List z) {
  final bd = ByteData.view(z.buffer, z.offsetInBytes, z.length);
  var eocd = -1;
  for (var i = z.length - 22; i >= 0 && i >= z.length - 22 - 65535; i--) {
    if (bd.getUint32(i, Endian.little) == 0x06054b50) { eocd = i; break; }
  }
  if (eocd < 0) throw const PackException('not a zip archive');
  final count = bd.getUint16(eocd + 10, Endian.little);
  var p = bd.getUint32(eocd + 16, Endian.little);
  final out = <String, Uint8List>{};
  for (var n = 0; n < count; n++) {
    if (p + 46 > z.length || bd.getUint32(p, Endian.little) != 0x02014b50) throw const PackException('corrupt zip directory');
    final method = bd.getUint16(p + 10, Endian.little);
    final csize = bd.getUint32(p + 20, Endian.little), usize = bd.getUint32(p + 24, Endian.little);
    final nameLen = bd.getUint16(p + 28, Endian.little), extraLen = bd.getUint16(p + 30, Endian.little), cmtLen = bd.getUint16(p + 32, Endian.little);
    final local = bd.getUint32(p + 42, Endian.little);
    final name = utf8.decode(z.sublist(p + 46, p + 46 + nameLen));
    p += 46 + nameLen + extraLen + cmtLen;
    if (!kPackMembers.contains(name) && !kOptionalMembers.contains(name)) throw PackException('unexpected member "$name"');
    if (out.containsKey(name)) throw PackException('duplicate member "$name"');
    if (usize > kMaxMemberBytes) throw PackException('member "$name" too large');
    if (local + 30 > z.length || bd.getUint32(local, Endian.little) != 0x04034b50) throw PackException('corrupt local header for "$name"');
    final start = local + 30 + bd.getUint16(local + 26, Endian.little) + bd.getUint16(local + 28, Endian.little);
    if (start + csize > z.length) throw PackException('member "$name" runs past end of file');
    final raw = Uint8List.sublistView(z, start, start + csize);
    final Uint8List data;
    if (method == 0) {
      data = Uint8List.fromList(raw);
    } else if (method == 8) {
      data = Uint8List.fromList(ZLibCodec(raw: true).decode(raw));
    } else {
      throw PackException('member "$name" uses unsupported compression $method');
    }
    if (data.length != usize) throw PackException('member "$name" has the wrong size');
    out[name] = data;
  }
  return out;
}

// ---- the pack ------------------------------------------------------------------------------------------------------
class MatchSpec {
  final int detectLongSide, minMatches, minInliers;
  final double ratio, ransacPx;
  const MatchSpec(this.detectLongSide, this.ratio, this.ransacPx, this.minMatches, this.minInliers);
}

class PreprocessSpec {
  final int flattenKernel, cellMargin, darkBelow, minDarkPixels;
  final bool removeLines;
  final double minDarkFraction;

  /// How a photo is cleaned up before reading (`preprocess.normalize` in the manifest). A pack without the block behaves as before: flatten.
  final NormalizeMethod normalizeDefault;
  final NormalizeReference? normalizeReference;
  const PreprocessSpec(this.flattenKernel, this.cellMargin, this.removeLines, this.darkBelow, this.minDarkPixels, this.minDarkFraction,
      {this.normalizeDefault = NormalizeMethod.flatten, this.normalizeReference});
}

class FieldSpec {
  final String key, kind, status;
  final Set<int> allowedIdx;
  final (double, double)? range;
  final ({int sysLo, int sysHi, int diaLo, int diaHi, bool order})? bp;
  final Set<String> validValues;
  final double? minConfidence;

  /// How the cell is written: `single` (one line), `stacked` (a date as day.month over a bar over the year) or `diagonal`
  /// (a blood pressure either side of a printed diagonal). The two-line layouts are read as two pieces (two_line.dart).
  final String layout;

  /// `greedy` (best class at every step) or `grammar` (the likeliest value the field can hold: grammar_decode.dart).
  final String decode;

  /// First and last two-digit year a date may carry under `decode: grammar` (null: the grammar's default).
  final (int, int)? dateYears;

  /// `margin` or `posterior` (null when the pack does not say: margin): which confidence a `decode: grammar` read reports (CARDPACK.md).
  final String? grammarConfidence;
  const FieldSpec(this.key, this.kind, this.allowedIdx, this.range, this.bp, this.validValues, this.minConfidence, this.status,
      {this.layout = 'single', this.decode = 'greedy', this.dateYears, this.grammarConfidence});
  bool get isMark => kind == 'mark';
  bool get isTwoLine => layout != 'single';
}

final RegExp _cleanNumber = RegExp(r'^\d+(\.\d+)?$');
final RegExp _bp = RegExp(r'^(\d{2,3})/(\d{2,3})$');
String _pct(double c) => '${(c * 100).round()}%';
String _fmt(double v) => v == v.roundToDouble() ? v.round().toString() : v.toString();

class CardPack {
  final Map<String, dynamic> manifest, grid;
  final List<String> classes;
  final int blankIdx;
  final Map<String, FieldSpec> fields;
  final MatchSpec match;
  final PreprocessSpec preprocess;
  final int inputH, inputW;
  final String inputName, outputName;
  final Map<String, dynamic> fallback;
  final Uint8List templatePng, readerOnnx;
  final double gridScale;

  /// The same reader as [readerOnnx] for TensorFlow Lite (input `[1, H, W, 1]`, output `[T, 1, classes]`), when the pack carries one.
  final Uint8List? readerTflite;

  CardPack._(this.manifest, this.grid, this.classes, this.blankIdx, this.fields, this.match, this.preprocess, this.inputH, this.inputW,
      this.inputName, this.outputName, this.fallback, this.templatePng, this.readerOnnx, this.gridScale, this.readerTflite);

  /// Share of the pack's held-out cells it read exactly right (all fields pooled), or null when the pack records no held-out numbers.
  /// A pack that reads next to nothing (a trial pack trained on a handful of labels) is not worth preferring over one that does.
  double? get heldOutExact => heldOutExactOf(manifest);

  static double? heldOutExactOf(Map<String, dynamic> manifest) {
    final pf = ((manifest['metrics'] as Map?)?['heldout'] as Map?)?['per_field'] as Map?;
    if (pf == null || pf.isEmpty) return null;
    var n = 0, k = 0;
    for (final v in pf.values) {
      n += (v as Map)['n'] as int;
      k += v['correct'] as int;
    }
    return n == 0 ? null : k / n;
  }

  /// True when the pack records no held-out numbers at all, so nothing says how well it reads (a trial pack).
  bool get untested => heldOutExact == null;

  /// Below this pooled held-out exact match a pack is treated as unable to read.
  static const minUsableExact = 0.05;

  bool get canRead => (heldOutExact ?? 1.0) >= minUsableExact;

  String get id => manifest['id'] as String;
  int get version => manifest['version'] as int;
  String get name => manifest['name'] as String;
  List<String> get rows => (grid['rows'] as List).cast<String>();

  /// Which way the fields run: `rows` (each grid row is a field, each column a visit) or `columns` (each grid column is a field, each row a visit).
  String get gridAxis => (grid['axis'] as String?) ?? 'rows';
  bool get fieldsAreColumns => gridAxis == 'columns';

  /// Field keys in grid order: the row names, or the column names when the fields run down the columns.
  List<String> get fieldKeys => fieldsAreColumns ? (grid['cols'] as List).cast<String>() : rows;

  /// Parses and verifies a pack. Throws [PackException] for anything wrong: bad zip, missing / extra member, hash mismatch,
  /// wrong format, inconsistent grid / fields. A pack that fails is never used.
  factory CardPack.fromBytes(Uint8List bytes) {
    final m = readPackZip(bytes);
    for (final n in kPackMembers) {
      if (!m.containsKey(n)) throw PackException('missing member $n');
    }
    final hasTflite = m.containsKey('reader.tflite');
    Map<String, dynamic> j(String n) {
      try {
        return jsonDecode(utf8.decode(m[n]!)) as Map<String, dynamic>;
      } catch (e) {
        throw PackException('$n is not valid JSON');
      }
    }

    final man = j('manifest.json'), fld = j('fields.json'), grid = j('grid.json'), fb = j('fallback.json');
    try {
      if (man['format'] != 'cardpack/1') throw PackException('unsupported format ${man['format']}');
      final files = (man['files'] as Map).cast<String, String>();
      for (final n in [...kPackMembers.where((n) => n != 'manifest.json'), if (hasTflite) 'reader.tflite']) {
        if (files[n] == null) throw PackException('manifest has no hash for $n');
        if (sha256Hex(m[n]!) != files[n]) throw PackException('$n does not match its hash (pack is damaged or altered)');
      }
      if (hasTflite != ((man['reader'] as Map).containsKey('tflite'))) throw const PackException('reader.tflite and manifest.reader.tflite go together');
      final classes = (fld['classes'] as List).cast<String>();
      final blank = fld['blank_idx'] as int;
      final specs = <String, FieldSpec>{};
      for (final f in (fld['fields'] as List).cast<Map<String, dynamic>>()) {
        final key = f['key'] as String;
        if (specs.containsKey(key)) throw PackException('duplicate field $key');
        final allowed = (f['allowed_idx'] as List).cast<int>().toSet();
        if (!allowed.contains(blank) || allowed.any((i) => i < 0 || i >= classes.length)) throw PackException('$key: bad allowed classes');
        final r = f['range'] as List?;
        final b = f['bp'] as Map<String, dynamic>?;
        final layout = (f['layout'] as String?) ?? 'single', decode = (f['decode'] as String?) ?? 'greedy';
        final kind = f['kind'] as String;
        if (!const ['single', 'stacked', 'diagonal'].contains(layout)) throw PackException('$key: unknown layout $layout');
        if ((layout == 'stacked' && kind != 'date') || (layout == 'diagonal' && kind != 'bp')) throw PackException('$key: layout $layout does not fit kind $kind');
        if (!const ['greedy', 'grammar'].contains(decode)) throw PackException('$key: unknown decode $decode');
        if (decode == 'grammar' && (layout != 'single' || !(kind == 'date' || kind == 'bp' || (kind == 'number' && r != null)))) {
          throw PackException('$key: decode grammar needs a one-line date, bp, or number with a range');
        }
        final gc = f['grammar_confidence'] as String?;
        if (gc != null && !const ['margin', 'posterior'].contains(gc)) throw PackException('$key: unknown grammar_confidence $gc');
        final dy = (f['date'] as Map<String, dynamic>?)?['years'] as List?;
        if (dy != null && (kind != 'date' || (dy[0] as int) > (dy[1] as int))) throw PackException('$key: bad date.years');
        specs[key] = FieldSpec(
          key, f['kind'] as String, allowed,
          r == null ? null : ((r[0] as num).toDouble(), (r[1] as num).toDouble()),
          b == null ? null : (sysLo: (b['sys'] as List)[0] as int, sysHi: (b['sys'] as List)[1] as int, diaLo: (b['dia'] as List)[0] as int, diaHi: (b['dia'] as List)[1] as int, order: b['sys_above_dia'] as bool),
          ((f['valid_values'] as List?) ?? const []).cast<String>().toSet(),
          (f['min_confidence'] as num?)?.toDouble(), f['status'] as String,
          layout: layout, decode: decode, dateYears: dy == null ? null : (dy[0] as int, dy[1] as int), grammarConfidence: gc,
        );
      }
      final rows = (grid['rows'] as List).cast<String>();
      final axis = (grid['axis'] as String?) ?? 'rows';
      if (axis != 'rows' && axis != 'columns') throw PackException('unknown grid axis $axis');
      final gridType = (man['grid'] as Map)['type'];
      if ((gridType == 'ruled-rows-v1') != (axis == 'columns') || (gridType != 'ruled-rows-v1' && gridType != 'ruled-columns-v1')) {
        throw PackException('grid type $gridType does not agree with grid axis $axis');
      }
      final keys = axis == 'columns' ? ((grid['cols'] as List?) ?? const []).cast<String>() : rows;
      if (axis == 'columns' && (keys.length != (grid['col_lines_top'] as List).length - 1 || keys.toSet().length != keys.length)) {
        throw const PackException('grid cols must name each column once');
      }
      if (keys.length != specs.length || keys.any((r) => !specs.containsKey(r))) throw PackException('fields and grid ${axis == 'columns' ? 'columns' : 'rows'} differ');
      final nCols = (grid['col_lines_top'] as List).length - 1;
      final rl = grid['row_lines_by_col'] as List;
      if (rl.length != nCols || rl.any((c) => (c as List).length != rows.length + 1)) throw const PackException('grid row lines do not match rows / columns');
      final mt = man['match'] as Map<String, dynamic>, pp = man['preprocess'] as Map<String, dynamic>, ig = pp['ink_gate'] as Map<String, dynamic>;
      final rd = man['reader'] as Map<String, dynamic>, inp = rd['input'] as Map<String, dynamic>;
      final nz = pp['normalize'] as Map<String, dynamic>?;
      final nzDefault = nz == null ? NormalizeMethod.flatten : NormalizeMethod.fromId(nz['default'] as String?);
      if (nzDefault == null) throw PackException('unknown preprocess.normalize default: ${nz!['default']}');
      final nzr = nz?['reference'] as Map<String, dynamic>?;
      final nzRef = nzr == null ? null : NormalizeReference((nzr['mean'] as num).toDouble(), (nzr['std'] as num).toDouble());
      if (nzDefault.needsReference && nzRef == null) throw PackException('preprocess.normalize ${nzDefault.id} needs a reference');
      return CardPack._(
        man, grid, classes, blank, specs,
        MatchSpec(mt['detect_long_side'] as int, (mt['ratio'] as num).toDouble(), (mt['ransac_px'] as num).toDouble(), mt['min_matches'] as int, mt['min_inliers'] as int),
        PreprocessSpec(pp['flatten_kernel'] as int, (man['grid'] as Map)['cell_margin'] as int, pp['remove_lines'] as bool, ig['dark_below'] as int, ig['min_dark_pixels'] as int, (ig['min_dark_fraction'] as num).toDouble(),
            normalizeDefault: nzDefault, normalizeReference: nzRef),
        inp['height'] as int, inp['width'] as int, inp['name'] as String, (rd['output'] as Map)['name'] as String,
        fb, m['template.png']!, m['reader.onnx']!, ((man['template'] as Map)['grid_scale'] as num).toDouble(), hasTflite ? m['reader.tflite'] : null,
      );
    } on PackException {
      rethrow;
    } catch (e) {
      throw PackException('malformed pack: $e');
    }
  }

  /// Is this field a tick/cross/dash field? (replaces the old hardcoded kMarkFields)
  bool isMark(String field) => fields[field]?.isMark ?? false;

  /// Review flag for a read of [field]: low confidence, or a value the field cannot hold. Blank text is never flagged.
  /// Same rules and messages as the old hardcoded checkAncCell, now driven by this pack's fields.json.
  CellCheck check(String field, String text, double confidence, {double? minConfidence}) {
    final t = text.replaceAll(' ', '');
    if (t.isEmpty) return const CellCheck.ok();
    final spec = fields[field];
    if (spec == null) return const CellCheck.ok();
    final cutoff = minConfidence ?? spec.minConfidence;
    if (cutoff != null && confidence < cutoff) return CellCheck.review('low confidence (${_pct(confidence)})');
    switch (spec.kind) {
      case 'mark':
        return spec.validValues.contains(t) ? const CellCheck.ok() : CellCheck.review('unexpected mark "$t"');
      case 'number':
        final range = spec.range;
        if (range == null) return const CellCheck.ok();
        if (!_cleanNumber.hasMatch(t)) return CellCheck.review('"$t" is not a clean number');
        final v = double.parse(t);
        if (v < range.$1 || v > range.$2) {
          return CellCheck.review('$t is outside the usual ${_fmt(range.$1)}-${_fmt(range.$2)} for ${field.replaceAll('_', ' ')}');
        }
        return const CellCheck.ok();
      case 'bp':
        final m = _bp.firstMatch(t);
        if (m == null) return CellCheck.review('BP should look like 120/80, got "$t"');
        final sys = int.parse(m.group(1)!), dia = int.parse(m.group(2)!);
        final b = spec.bp;
        if (b == null) return const CellCheck.ok();
        if (sys < b.sysLo || sys > b.sysHi) return CellCheck.review('systolic $sys is outside ${b.sysLo}-${b.sysHi}');
        if (dia < b.diaLo || dia > b.diaHi) return CellCheck.review('diastolic $dia is outside ${b.diaLo}-${b.diaHi}');
        if (b.order && sys <= dia) return CellCheck.review('systolic $sys is not above diastolic $dia');
        return const CellCheck.ok();
      case 'date':
        return checkDate(t);
      default:
        return const CellCheck.ok();
    }
  }
}

// ---- a folder of packs ---------------------------------------------------------------------------------------------
class PackScan {
  /// Newest version of each pack id.
  final Map<String, CardPack> packs;
  /// File name -> why it was not loaded.
  final Map<String, String> rejected;
  const PackScan(this.packs, this.rejected);
}

PackScan scanPacks(Iterable<(String, Uint8List)> files) {
  final best = <String, CardPack>{};
  final rejected = <String, String>{};
  for (final (name, bytes) in files) {
    try {
      final p = CardPack.fromBytes(bytes);
      if (!p.canRead) throw PackTooWeakException(p.name, p.version, p.heldOutExact!); // never shadows a pack that can read
      final cur = best[p.id];
      if (cur == null || p.version > cur.version) best[p.id] = p;
    } on PackException catch (e) {
      rejected[name] = e.message;
    }
  }
  return PackScan(best, rejected);
}

Future<PackScan> scanPackDir(Directory dir) async {
  final files = <(String, Uint8List)>[];
  if (await dir.exists()) {
    await for (final e in dir.list()) {
      if (e is File && e.path.endsWith('.cardpack')) files.add((e.uri.pathSegments.last, await e.readAsBytes()));
    }
  }
  return scanPacks(files);
}
