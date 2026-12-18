import 'dart:io';

import 'package:flutter/material.dart';

import '../../../../core/constants/app_strings.dart';
import '../card_pack.dart';
import '../pack_store.dart';

/// One installed card pack: what it is, how well its own test cells read, its fields, and a way to delete it.
/// Pops `true` when the pack was deleted, so the list can reload.
class CardPackDetailsScreen extends StatefulWidget {
  final CardPack pack;
  final Directory? dir; // tests: the packs folder to delete from instead of the app's
  const CardPackDetailsScreen({super.key, required this.pack, this.dir});

  @override
  State<CardPackDetailsScreen> createState() => _CardPackDetailsScreenState();
}

class _CardPackDetailsScreenState extends State<CardPackDetailsScreen> {
  bool _deleting = false;

  CardPack get _p => widget.pack;

  Map<String, dynamic>? get _perField =>
      ((_p.manifest['metrics'] as Map?)?['heldout'] as Map?)?['per_field'] as Map<String, dynamic>?;

  String get _accuracy {
    final exact = _p.heldOutExact;
    if (exact == null) return CardPackStrings.detailUntested;
    final cells = (_perField ?? const {}).values.fold<int>(0, (n, v) => n + ((v as Map)['n'] as int));
    return CardPackStrings.detailAccuracyValue((exact * 100).round(), cells);
  }

  String get _readers {
    final mb = (_p.readerOnnx.length / (1024 * 1024)).toStringAsFixed(1);
    return 'ONNX ($mb MB)${_p.readerTflite != null ? ' · TFLite' : ''}';
  }

  String? get _note => ((_p.manifest['metrics'] as Map?)?['note'] as String?)?.trim();

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(CardPackStrings.deleteConfirmTitle(_p.name, _p.version)),
        content: Text(CardPackStrings.deleteConfirmBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(CardPackStrings.cancel)),
          FilledButton(
            key: const ValueKey('confirm-delete-card-pack'),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
            onPressed: () => Navigator.pop(c, true),
            child: Text(CardPackStrings.delete),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _deleting = true);
    try {
      await PackStore.delete(_p, from: widget.dir);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      debugPrint('Card packs: could not delete ${_p.id} v${_p.version}: $e');
      if (!mounted) return;
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(CardPackStrings.deleteFailed)));
    }
  }

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 140, child: Text(label, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.grey[700]))),
          Expanded(child: Text(value, style: Theme.of(context).textTheme.bodyMedium)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final perField = _perField ?? const <String, dynamic>{};
    return Scaffold(
      appBar: AppBar(title: Text(CardPackStrings.detailTitle)),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(_p.name, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        _row(CardPackStrings.detailId, _p.id),
        _row(CardPackStrings.detailVersion, 'v${_p.version}'),
        _row(CardPackStrings.detailCreated, '${_p.manifest['created'] ?? '-'}'),
        _row(CardPackStrings.detailAccuracy, _accuracy),
        _row(CardPackStrings.detailReaders, _readers),
        if (_note != null && _note!.isNotEmpty) _row(CardPackStrings.detailNote, _note!),
        const Divider(height: 32),
        Text(CardPackStrings.detailFields(_p.fieldKeys.length), style: Theme.of(context).textTheme.titleSmall),
        for (final key in _p.fieldKeys)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(key),
            subtitle: Text([
              _p.fields[key]?.kind ?? '?',
              if ((_p.fields[key]?.status ?? '').isNotEmpty) _p.fields[key]!.status,
            ].join(' · ')),
            trailing: perField[key] == null ? null : Text('${perField[key]['correct']}/${perField[key]['n']}'),
          ),
        const SizedBox(height: 24),
        FilledButton.icon(
          key: const ValueKey('delete-card-pack'),
          style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error, minimumSize: const Size.fromHeight(48)),
          onPressed: _deleting ? null : _delete,
          icon: _deleting
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.delete_outline),
          label: Text(CardPackStrings.deletePack),
        ),
      ]),
    );
  }
}
