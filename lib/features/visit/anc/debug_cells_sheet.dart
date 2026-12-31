import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'anc_visit_extraction_models.dart';

/// The last ANC card scan's cells, kept so the debug sheet can be reopened from the form after the scan screen has closed. Debug builds only.
class LastScanDebug {
  const LastScanDebug(this.visitNumber, this.cells);
  final int visitNumber;
  final List<DebugCell> cells;

  static final ValueNotifier<LastScanDebug?> last = ValueNotifier(null);

  /// The same for the NCD card, kept apart so the ANC and NCD forms each reopen their own last scan.
  static final ValueNotifier<LastScanDebug?> lastNcd = ValueNotifier(null);
}

/// Every cell of a visit column as the local reader saw it: the crop, what it read, how sure, and whether it is flagged.
Future<void> showDebugCellsSheet(BuildContext context, int visitNumber, List<DebugCell> cells) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      builder: (ctx, scroll) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(children: [
              Expanded(
                child: Text('Debug: ${cells.length} cells read (visit $visitNumber)', style: Theme.of(ctx).textTheme.titleMedium),
              ),
              FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Continue')),
            ]),
          ),
          Expanded(
            child: ListView.separated(
              controller: scroll,
              itemCount: cells.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final c = cells[i];
                return ListTile(
                  leading: c.crop == null
                      ? const SizedBox(width: 120)
                      : Container(color: Colors.white, child: Image.memory(c.crop!, width: 120, fit: BoxFit.contain, gaplessPlayback: true)),
                  title: Text('${c.field}  =  ${c.text.isEmpty ? '(empty)' : c.text}'),
                  subtitle: Text('confidence ${(c.confidence * 100).round()}%${c.plausible ? '' : ' · outside the field rules'}'),
                  trailing: c.flagged ? const Icon(Icons.flag, color: Colors.orange) : null,
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
