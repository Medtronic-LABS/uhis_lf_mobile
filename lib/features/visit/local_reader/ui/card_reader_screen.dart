import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../anc_reader.dart';
import '../card_pipeline.dart';
import '../card_processor.dart' show NoCardFoundException;
import 'card_overlay.dart';
import 'card_packs_screen.dart';

/// Experiment app screen: take or choose a photo of a card, the app names the card (it matches the photo against every installed pack's
/// template) and then reads its cells, drawing every cell with a border and the text read on it.
class CardReaderScreen extends StatefulWidget {
  const CardReaderScreen({super.key});

  @override
  State<CardReaderScreen> createState() => _CardReaderScreenState();
}

class _CardReaderScreenState extends State<CardReaderScreen> {
  final _picker = ImagePicker();
  List<AncReader>? _readers;
  CardResult? _result;
  String? _error;
  bool _busy = false;

  Future<void> _scan(ImageSource source) async {
    final shot = await _picker.pickImage(source: source);
    if (shot == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final readers = _readers ??= await AncReader.loadAll();
      if (readers.isEmpty) throw StateError('No card pack installed. Add one under Card packs.');
      final r = await CardPipeline(readers).process(await shot.readAsBytes());
      if (mounted) setState(() => _result = r);
    } on NoCardFoundException catch (e) {
      if (mounted) setState(() => _error = 'No installed card matches this photo. ${e.message}');
    } on Object catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _packs() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const CardPacksScreen()));
    _readers = null; // a pack may have been added: load the readers again on the next scan
  }

  void _detail(CardResult r, CellResult c) {
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(r.fields[c.field], style: Theme.of(context).textTheme.titleMedium),
          Text('Visit ${c.visit + 1}'),
          const SizedBox(height: 8),
          Image.memory(c.cropPng, height: 64, fit: BoxFit.contain, alignment: Alignment.centerLeft),
          const SizedBox(height: 8),
          Text(c.blank ? 'Blank cell' : 'Read: "${c.text}"  ·  confidence ${(c.confidence * 100).round()}%'),
          if (!c.blank && !c.plausible) const Text('Check this one against the card: the value is unusual for the field.'),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('Card reader'), actions: [
        IconButton(key: const ValueKey('open-card-packs'), tooltip: 'Card packs', icon: const Icon(Icons.inventory_2_outlined), onPressed: _packs),
      ]),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Expanded(child: FilledButton.icon(onPressed: _busy ? null : () => _scan(ImageSource.camera), icon: const Icon(Icons.photo_camera), label: const Text('Take photo'))),
            const SizedBox(width: 8),
            Expanded(child: OutlinedButton.icon(onPressed: _busy ? null : () => _scan(ImageSource.gallery), icon: const Icon(Icons.photo_library_outlined), label: const Text('Choose photo'))),
          ]),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) Padding(padding: const EdgeInsets.all(12), child: Text(_error!, style: const TextStyle(color: Colors.red))),
        if (r != null) ...[
          ListTile(
            dense: true,
            title: Text('${r.pack.name} (v${r.pack.version})'),
            subtitle: Text('${r.inliers} template features matched · ${r.cells.where((c) => !c.blank).length} of ${r.cells.length} cells read · '
                '${(r.findCard + r.readCells).inMilliseconds} ms'),
          ),
          const Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: Align(alignment: Alignment.centerLeft, child: CellLegend())),
          Expanded(child: CardOverlay(r, onCellTap: (c) => _detail(r, c))),
        ] else if (!_busy && _error == null)
          const Expanded(child: Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Take or choose a photo of a card. The app finds which card it is, then reads it.')))),
      ]),
    );
  }
}
