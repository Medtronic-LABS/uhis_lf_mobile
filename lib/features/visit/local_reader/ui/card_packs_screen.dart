import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../core/constants/app_strings.dart';
import '../card_pack.dart';
import '../pack_store.dart';
import 'card_pack_details_screen.dart';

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
      _say(CardPackStrings.notCardPackFile(f.name));
      return;
    }
    try {
      final r = await PackStore.importBytes(f.bytes, into: widget.dir);
      if (!mounted) return;
      _say(r.untested ? CardPackStrings.addedUntested(r.pack.name, r.pack.version) : CardPackStrings.added(r.pack.name, r.pack.version));
      setState(() {
        _scan = _load();
      });
    } on PackTooWeakException catch (e) {
      if (mounted) _say(CardPackStrings.tooWeak(e.packName, e.version, (e.heldOut * 100).round()));
    } on PackException catch (e) {
      if (mounted) _say(e.message);
    }
  }

  /// Opens a pack's details. When it was deleted there, reloads the list and says which version (if any) is used now.
  Future<void> _open(CardPack p) async {
    final deleted = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => CardPackDetailsScreen(pack: p, dir: widget.dir)),
    );
    if (deleted != true || !mounted) return;
    final next = _load();
    setState(() {
      _scan = next;
    });
    final now = (await next).packs[p.id];
    if (!mounted) return;
    _say(now == null ? CardPackStrings.deleted(p.name, p.version) : CardPackStrings.deletedNowUsing(p.name, p.version, now.version));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(SettingsStrings.cardPacks)),
        floatingActionButton: FloatingActionButton.extended(
          key: const ValueKey('add-card-pack'),
          onPressed: _add,
          icon: const Icon(Icons.add),
          label: Text(CardPackStrings.addPack),
        ),
        body: FutureBuilder<PackScan>(
          future: _scan,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
            if (snap.hasError) {
              debugPrint('Card packs: could not read the packs folder: ${snap.error}');
              return Center(child: Text(CardPackStrings.readFailed));
            }
            final scan = snap.data!;
            if (scan.packs.isEmpty && scan.rejected.isEmpty) {
              return Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(CardPackStrings.noPack)));
            }
            return ListView(children: [
              for (final p in scan.packs.values)
                ListTile(
                  key: ValueKey('card-pack-${p.id}-${p.version}'),
                  leading: const Icon(Icons.credit_card),
                  title: Text(p.name),
                  subtitle: Text(CardPackStrings.packSubtitle(p.id, p.version, p.fieldKeys.length)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _open(p),
                ),
              for (final e in scan.rejected.entries)
                ListTile(
                  leading: const Icon(Icons.error_outline, color: Colors.red),
                  title: Text(e.key),
                  subtitle: Text(CardPackStrings.notUsed(e.value)),
                ),
            ]);
          },
        ),
      );
}
