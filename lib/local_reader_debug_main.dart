// Debug entry for the local-reader experiment: runs the on-device reader on the photos in the app's external files
// folder (adb push them there), no sign-in or backend needed. Prints one `LOCALREAD` line per card, then per cell.
//   flutter run -t lib/local_reader_debug_main.dart --flavor prod
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'features/visit/local_reader/anc_reader.dart';
import 'features/visit/local_reader/card_pipeline.dart';
import 'features/visit/local_reader/local_anc_visit_extraction_repository.dart';

void main() {
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('local reader debug: see logcat, tag LOCALREAD')))));
  _run();
}

Future<void> _run() async {
  void log(String s) => debugPrint('LOCALREAD $s');
  try {
    final dir = (await getExternalStorageDirectory())!;
    final photos = dir.listSync().whereType<File>().where((f) => RegExp(r'\.(jpe?g|png)$', caseSensitive: false).hasMatch(f.path)).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    log('folder=${dir.path} photos=${photos.length}');
    final dump = Directory('${dir.path}/dump')..createSync();
    CardPipeline.debugDumpDir = dump.path;
    final pipeline = CardPipeline([await AncReader.load(id: 'anc')]);
    final repo = LocalAncVisitExtractionRepository();
    for (final p in photos) {
      final name = p.path.split('/').last;
      final t = Stopwatch()..start();
      try {
        final r = await pipeline.process(await p.readAsBytes());
        final read = r.cells.where((c) => !c.blank).length;
        log('$name card=${r.pack.id} v${r.pack.version} inliers=${r.inliers} findMs=${r.findCard.inMilliseconds} readMs=${r.readCells.inMilliseconds} cells=${r.cells.length} withText=$read');
        for (final c in r.cells.where((c) => !c.blank)) {
          log('$name v${c.visit + 1} ${r.fields[c.field]}="${c.text}" conf=${c.confidence.toStringAsFixed(2)} ok=${c.plausible}');
        }
        for (var v = 1; v <= 3; v++) {
          final x = (await repo.extractAncVisit(p, v)).visit;
          log('$name repo visit$v date=${x?.visitDate} wt=${x?.weightKg} bp=${x?.bpSystolic}/${x?.bpDiastolic} hb=${x?.hemoglobinGmDl} conf=${x?.confidence.toStringAsFixed(2)}');
        }
      } on Object catch (e) {
        log('$name FAILED after ${t.elapsedMilliseconds}ms: $e');
      }
    }
    log('DONE');
  } on Object catch (e, st) {
    log('FATAL $e\n$st');
  }
}
