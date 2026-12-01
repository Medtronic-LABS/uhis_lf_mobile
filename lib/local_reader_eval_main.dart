// Evaluation entry for the on-device card reader: runs every photo in <app external files>/eval (any depth) through the same pipeline the app
// uses, one JSON line per card (`EVAL {...}`) and one per read cell (`EVALCELL {...}`), then `EVAL {"done":true}`. File names carry the folder
// they came from (anc_, epi_, ncd_) so a script can build an identification matrix from the log. No sign-in or backend needed.
// With a `sheet.txt` in the eval folder (one photo name per line) only those photos are run, and for each one the straightened card, every cell
// crop and a cells.json (read, confidence, box) are written to <app external files>/eval_out/<photo>/ for a verification sheet.
//   adb push <photos> /sdcard/Android/data/<package>/files/eval/ ; flutter run -t lib/local_reader_eval_main.dart --flavor prod
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'features/visit/local_reader/anc_reader.dart';
import 'features/visit/local_reader/card_pipeline.dart';
import 'features/visit/local_reader/card_processor.dart' show NoCardFoundException;

void main() {
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('local reader eval: see logcat, tag EVAL')))));
  _run();
}

Future<void> _run() async {
  void log(Map<String, Object?> m) => debugPrint('EVAL ${jsonEncode(m)}');
  try {
    final ext = (await getExternalStorageDirectory())!;
    final dir = Directory('${ext.path}/eval');
    final sheetFile = File('${dir.path}/sheet.txt');
    final sheet = sheetFile.existsSync() ? sheetFile.readAsLinesSync().map((l) => l.trim()).where((l) => l.isNotEmpty).toSet() : null;
    final out = Directory('${ext.path}/eval_out');
    var photos = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => RegExp(r'\.(jpe?g|png)$', caseSensitive: false).hasMatch(f.path))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    if (sheet != null) {
      photos = photos.where((f) => sheet.contains(f.path.split('/').last)).toList();
      if (out.existsSync()) out.deleteSync(recursive: true);
      out.createSync(recursive: true);
    }
    final readers = await AncReader.loadAll();
    log({'start': photos.length, 'packs': [for (final r in readers) '${r.pack.id} v${r.pack.version}'], 'engine': readers.isEmpty ? null : readers.first.engine.name});
    final pipeline = CardPipeline(readers);
    for (final p in photos) {
      final name = p.path.split('/').last;
      final t = Stopwatch()..start();
      try {
        final r = await pipeline.process(await p.readAsBytes());
        final read = r.cells.where((c) => !c.blank).toList();
        log({
          'file': name, 'ok': true, 'pack': r.pack.id, 'version': r.pack.version, 'inliers': r.inliers,
          'findMs': r.findCard.inMilliseconds, 'readMs': r.readCells.inMilliseconds, 'totalMs': t.elapsedMilliseconds,
          'cells': r.cells.length, 'read': read.length, 'plausible': read.where((c) => c.plausible).length,
        });
        if (sheet != null) _export(r, name, out);
        for (final c in read) {
          debugPrint('EVALCELL ${jsonEncode({'file': name, 'field': r.fields[c.field], 'visit': c.visit, 'text': c.text, 'conf': c.confidence, 'ok': c.plausible, 'margin': c.margin})}');
        }
      } on NoCardFoundException catch (e) {
        log({'file': name, 'ok': false, 'reason': e.message, 'totalMs': t.elapsedMilliseconds});
      } on Object catch (e) {
        log({'file': name, 'ok': false, 'error': '$e', 'totalMs': t.elapsedMilliseconds});
      }
    }
    log({'done': true});
  } on Object catch (e, st) {
    debugPrint('EVAL {"fatal":${jsonEncode('$e')}}\n$st');
  }
}

/// The straightened card, every cell crop (blank ones too, so a missed entry can be seen) and what the reader said about each cell.
void _export(CardResult r, String name, Directory out) {
  final d = Directory('${out.path}/${name.replaceAll(RegExp(r'\.[^.]+$'), '')}')..createSync(recursive: true);
  if (r.cardImage != null) File('${d.path}/card.jpg').writeAsBytesSync(r.cardImage!);
  for (final c in r.cells) {
    File('${d.path}/${r.fields[c.field]}__v${c.visit + 1}.png').writeAsBytesSync(c.cropPng);
  }
  File('${d.path}/cells.json').writeAsStringSync(jsonEncode({
    'file': name, 'pack': '${r.pack.id} v${r.pack.version}', 'inliers': r.inliers, 'cardWidth': r.cardWidth, 'cardHeight': r.cardHeight, 'fields': r.fields,
    'cells': [
      for (final c in r.cells)
        {'field': r.fields[c.field], 'visit': c.visit + 1, 'text': c.text, 'conf': c.confidence, 'plausible': c.plausible, 'box': c.box == null ? null : [c.box!.x, c.box!.y, c.box!.w, c.box!.h]},
    ],
  }));
}
