import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import '../anc/anc_visit_extraction_models.dart' show DebugCell;
import '../immunisation/card_scan_failure.dart';
import '../ncd/ncd_visit_extraction_models.dart';
import '../ncd/ncd_visit_extraction_repository.dart';
import 'anc_reader.dart';
import 'card_pipeline.dart';
import 'card_pack.dart' show PackException;
import 'card_processor.dart' show NoCardFoundException;
import 'pack_store.dart';

/// Reads one NCD follow-up row on the phone with an installed card pack instead of calling the Gemini extraction service. Same result
/// type as [NcdVisitExtractionRepository], so the scan screen does not change. Selected with `--dart-define=LOCAL_CARD_READER=true`.
///
/// The NCD card has one row per visit, so the pack's grid is `ruled-rows-v1`. Only a pack with id `ncd_brac` or `ncd` is used: an ANC
/// pack never reads an NCD card. With no such pack installed the scan fails as "card not identified" and the person types the values.
class LocalNcdVisitExtractionRepository implements NcdVisitExtractionRepository {
  CardPipeline? _pipeline;
  int _revision = -1;

  static const packIds = ['ncd_brac', 'ncd'];

  /// Below this a read is flagged for the person to check against the card.
  static const lowConfidence = 0.4;

  /// Always checked by a person: a plausible-looking misread of blood pressure or the date is the costly kind.
  static const alwaysCheck = {'bp', 'visit_date'};

  static const fieldLabels = {
    'visit_date': 'visit date',
    'bp': 'blood pressure',
    'glucose_fasting': 'fasting glucose',
    'glucose_random': 'random glucose',
    'weight_kg': 'weight',
    'height_cm': 'height',
  };

  /// Loaded again after a pack is imported, so the newest installed NCD pack is used without restarting the app.
  Future<CardPipeline> _load() async {
    if (_pipeline == null || _revision != PackStore.revision) {
      final rev = PackStore.revision;
      final all = await AncReader.loadAll();
      final ncd = all.where((r) => packIds.contains(r.pack.id)).toList();
      if (ncd.isEmpty) throw NoCardFoundException('no NCD card pack installed');
      _pipeline = CardPipeline(ncd);
      _revision = rev;
    }
    return _pipeline!;
  }

  @override
  Future<NcdVisitExtractionResult> extractNcdVisit(File cardImage, int visitNumber, {String? visitUuid}) async {
    // [visitUuid] joins an online scan to telemetry; nothing leaves the phone here, so it is not used.
    final CardResult card;
    try {
      card = await (await _load()).process(await cardImage.readAsBytes(), onlyVisit: visitNumber - 1);
    } on NoCardFoundException catch (e) {
      debugPrint('LOCALREAD ncd no card: ${e.message}');
      throw const NcdVisitExtractionException('Local reader found no NCD card', failure: CardScanFailure.cardNotIdentified);
    } on PackException catch (e) {
      debugPrint('LOCALREAD ncd pack not usable: ${e.message}');
      throw const NcdVisitExtractionException('Local reader has no usable NCD card pack', failure: CardScanFailure.readerNotReady);
    } on Object catch (e) {
      debugPrint('LOCALREAD ncd failed: $e');
      throw NcdVisitExtractionException('Local reader failed: $e', failure: CardScanFailure.unreadable);
    }

    final visit = visitNumber - 1;
    final read = <String, CellResult>{
      for (final c in card.cells)
        if (c.visit == visit && !c.blank) card.fields[c.field]: c,
    };
    if (read.isEmpty) return const NcdVisitExtractionResult();

    String? text(String f) => read[f]?.text;
    double? num_(String f) => double.tryParse(text(f) ?? '');

    final bp = RegExp(r'^(\d{2,3})/(\d{2,3})$').firstMatch(text('bp') ?? '');
    final date = RegExp(r'^(\d{1,2})[./](\d{1,2})[./](\d{2})$').firstMatch(text('visit_date') ?? '');
    final fasting = num_('glucose_fasting'), random = num_('glucose_random');
    final extraction = NcdVisitExtraction(
      visitDate: date == null ? null : DateTime(2000 + int.parse(date[3]!), int.parse(date[2]!), int.parse(date[1]!)),
      bpSystolic: bp == null ? null : int.parse(bp[1]!),
      bpDiastolic: bp == null ? null : int.parse(bp[2]!),
      glucoseMmolL: fasting ?? random,
      glucoseType: fasting != null ? 'fasting' : (random != null ? 'random' : null),
      weightKg: num_('weight_kg'),
      heightCm: num_('height_cm'),
      confidence: read.values.map((c) => c.confidence).reduce((a, b) => a < b ? a : b),
      rawText: read.entries.map((e) => '${e.key}=${e.value.text}').join(' | '),
    );
    final doubtful = read.entries.where((e) => alwaysCheck.contains(e.key) || !e.value.plausible || e.value.confidence < lowConfidence).map((e) => e.key).toList();
    return NcdVisitExtractionResult(
      visit: extraction,
      debugCells: [
        for (final e in read.entries)
          DebugCell(
            field: e.key,
            text: e.value.text,
            confidence: e.value.confidence,
            plausible: e.value.plausible,
            flagged: doubtful.contains(e.key),
            crop: e.value.cropPng,
          ),
      ],
      flagged: doubtful.isNotEmpty,
      flagReason: doubtful.isEmpty ? null : 'Check against the card: ${doubtful.map((k) => fieldLabels[k] ?? k).join(", ")}',
    );
  }
}
