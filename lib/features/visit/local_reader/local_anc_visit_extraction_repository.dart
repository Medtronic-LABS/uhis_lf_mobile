import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import '../anc/anc_visit_extraction_models.dart';
import '../anc/anc_visit_extraction_repository.dart';
import '../immunisation/card_scan_failure.dart';
import 'anc_reader.dart';
import 'card_pipeline.dart';
import 'card_pack.dart' show PackException;
import 'card_processor.dart' show NoCardFoundException;
import 'pack_store.dart';

/// Experiment: reads one ANC visit column on the phone with the Card Studio
/// reader (CRNN + CTC, `anc_v9.cardpack`) instead of calling the Gemini
/// extraction service. Same result type as [AncVisitExtractionRepository], so
/// the scan screen and form mapping do not change. Selected with
/// `--dart-define=LOCAL_CARD_READER=true`.
///
/// Mark cells read as `y` (tick), `x` (cross) or `-` (dash). The card's meaning
/// of `x` and `-` is not confirmed; both map to false ("absent"/"not done").
/// Fields the pack has no row for stay null.
class LocalAncVisitExtractionRepository implements AncVisitExtractionRepository {
  CardPipeline? _pipeline;
  int _revision = -1;

  /// Loaded again after a pack is imported, so the newest installed 'anc' pack is used without restarting the app.
  Future<CardPipeline> _load() async {
    if (_pipeline == null || _revision != PackStore.revision) {
      final rev = PackStore.revision;
      _pipeline = CardPipeline([await AncReader.load(id: 'anc')]);
      _revision = rev;
    }
    return _pipeline!;
  }

  /// Below this a read is flagged for the user to check against the card. Not calibrated: 0.4 flags about 1 in 5 cells on the
  /// 191 evaluation cards; the blind verification sheet is what will set it.
  static const lowConfidence = 0.4;

  /// Always checked by a person, whatever the confidence: blood pressure and the visit date read worst (no verified score yet), and
  /// a plausible-looking misread (204/60) is the costly kind. Drop a field from here once it has a verified accuracy.
  static const alwaysCheck = {'bp', 'visit_date'};

  /// The card field keys as the form calls them, for the "check against the card" message.
  static const fieldLabels = {
    'visit_date': 'visit date',
    'weight_kg': 'weight',
    'bp': 'blood pressure',
    'fundal_height_cm': 'fundal height',
    'hemoglobin': 'haemoglobin',
    'glucose': 'glucose',
    'pulse': 'pulse',
    'temp_f': 'temperature',
    'urine_albumin': 'urinary albumin',
    'urine_bilirubin': 'urinary bilirubin',
    'edema': 'oedema',
    'tt_vaccine': 'TT/Td',
    'usg': 'ultrasound',
    'fetal_movement': 'fetal movement',
  };

  @override
  Future<AncVisitExtractionResult> extractAncVisit(File cardImage, int visitNumber, {String? visitUuid}) async {
    // [visitUuid] joins an online scan to telemetry; nothing leaves the phone here, so it is not used.
    final CardResult card;
    try {
      card = await (await _load()).process(await cardImage.readAsBytes(), onlyVisit: visitNumber - 1);
    } on NoCardFoundException catch (e) {
      debugPrint('LOCALREAD no card: ${e.message}'); // why the match failed: features, good matches, inliers against the pack's floor
      throw const AncVisitExtractionException(
        'Local reader found no card in frame',
        failure: CardScanFailure.cardNotIdentified,
      );
    } on PackException catch (e) {
      debugPrint('LOCALREAD pack not usable: ${e.message}');
      throw const AncVisitExtractionException(
        'Local reader has no usable card pack',
        failure: CardScanFailure.readerNotReady,
      );
    } on Object catch (e) {
      debugPrint('LOCALREAD failed: $e');
      throw AncVisitExtractionException(
        'Local reader failed: $e',
        failure: CardScanFailure.unreadable,
      );
    }

    final visit = visitNumber - 1;
    final read = <String, CellResult>{
      for (final c in card.cells)
        if (c.visit == visit && !c.blank) card.fields[c.field]: c,
    };
    if (read.isEmpty) return const AncVisitExtractionResult();

    String? text(String f) => read[f]?.text;
    double? num_(String f) => double.tryParse(text(f) ?? '');
    bool? mark(String f) {
      final t = text(f);
      if (t == null) return null;
      return t == 'y' ? true : (t == 'x' || t == '-' ? false : null);
    }

    final bp = RegExp(r'^(\d{2,3})/(\d{2,3})$').firstMatch(text('bp') ?? '');
    final date = RegExp(r'^(\d{1,2})[./](\d{1,2})[./](\d{2})$').firstMatch(text('visit_date') ?? '');
    final extraction = AncVisitExtraction(
      visitDate: date == null ? null : DateTime(2000 + int.parse(date[3]!), int.parse(date[2]!), int.parse(date[1]!)),
      weightKg: num_('weight_kg'),
      bpSystolic: bp == null ? null : int.parse(bp[1]!),
      bpDiastolic: bp == null ? null : int.parse(bp[2]!),
      fundalHeightCm: num_('fundal_height_cm'),
      hemoglobinGmDl: num_('hemoglobin'),
      glucoseMmolL: num_('glucose'),
      pulseBpm: num_('pulse')?.round(),
      temperatureF: num_('temp_f'),
      urinaryAlbuminPresent: mark('urine_albumin'),
      urinaryBilirubinPresent: mark('urine_bilirubin'),
      edemaPresent: mark('edema'),
      ttTdCompleted: mark('tt_vaccine'),
      usgDone: mark('usg'),
      confidence: read.values.map((c) => c.confidence).reduce((a, b) => a < b ? a : b),
      rawText: read.entries.map((e) => '${e.key}=${e.value.text}').join(' | '),
    );
    // doubtful = a value outside the field's plausible range, or one the reader was unsure of
    final doubtful = read.entries.where((e) => alwaysCheck.contains(e.key) || !e.value.plausible || e.value.confidence < lowConfidence).map((e) => e.key).toList();
    return AncVisitExtractionResult(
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
