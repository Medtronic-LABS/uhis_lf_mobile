import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../card_pack.dart';
import '../pack_store.dart';

typedef PickedPack = ({String name, Uint8List bytes});
typedef PackPicker = Future<PickedPack?> Function();

/// Lets the user choose a `.cardpack` file from the phone.
Future<PickedPack?> pickPackFile() async {
  final r = await FilePicker.platform.pickFiles(type: FileType.any, withData: true);
  final f = r?.files.single;
  if (f == null || f.bytes == null) return null;
  return (name: f.name, bytes: f.bytes!);
}

/// The card packs on this phone, and a way to add one. A pack is verified before it is installed; one that fails, or an id and version
/// already installed, is refused with the reason.
class CardPacksScreen extends StatefulWidget {
  final PackPicker pick;
  final Directory? dir; // tests: a folder to use instead of the app's packs folder
  const CardPacksScreen({super.key, this.pick = pickPackFile, this.dir});

  @override
  State<CardPacksScreen> createState() => _CardPacksScreenState();
}

class _CardPacksScreenState extends State<CardPacksScreen> {
  late Future<PackScan> _scan = _load();

  Future<PackScan> _load() => widget.dir == null ? PackStore.scan() : scanPackDir(widget.dir!);

  void _say(String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m)));

  Future<void> _add() async {
    final f = await widget.pick();
    if (f == null || !mounted) return;
    if (!f.name.toLowerCase().endsWith('.cardpack')) {
      _say('${f.name} is not a .cardpack file');
      return;
    }
    try {
      final r = await PackStore.importBytes(f.bytes, into: widget.dir);
      if (!mounted) return;
      _say('Added ${r.pack.name} v${r.pack.version}');
      setState(() {
        _scan = _load();
      });
    } on PackException catch (e) {
      if (mounted) _say(e.message);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Card packs')),
        floatingActionButton: FloatingActionButton.extended(
          key: const ValueKey('add-card-pack'),
          onPressed: _add,
          icon: const Icon(Icons.add),
          label: const Text('Add card pack'),
        ),
        body: FutureBuilder<PackScan>(
          future: _scan,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
            if (snap.hasError) return Center(child: Text('Could not read the packs folder: ${snap.error}'));
            final scan = snap.data!;
            if (scan.packs.isEmpty && scan.rejected.isEmpty) {
              return const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('No card pack installed. Add a .cardpack file.')));
            }
            return ListView(children: [
              for (final p in scan.packs.values)
                ListTile(
                  leading: const Icon(Icons.credit_card),
                  title: Text(p.name),
                  subtitle: Text('${p.id} · v${p.version} · ${p.fieldKeys.length} fields'),
                ),
              for (final e in scan.rejected.entries)
                ListTile(
                  leading: const Icon(Icons.error_outline, color: Colors.red),
                  title: Text(e.key),
                  subtitle: Text('Not used: ${e.value}'),
                ),
            ]);
          },
        ),
      );
}
