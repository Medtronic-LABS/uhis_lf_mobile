import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// One reason code and the label shown for it.
typedef CounsellingReason = ({String code, String label});

/// The reasons as two cards to a row. A label that would cover most of the row
/// takes it alone, and so does a card left without a partner.
class CounsellingReasonGrid extends StatelessWidget {
  const CounsellingReasonGrid({
    super.key,
    required this.reasons,
    required this.selected,
    required this.onChanged,
  });

  /// Share of the row a one-line label may cover before it gets its own row.
  static const double _ownRowShare = 0.8;

  final List<CounsellingReason> reasons;
  final Set<String> selected;
  final void Function(String code, bool chosen) onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final rows = _rows(context, constraints.maxWidth);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, row) in rows.indexed) ...[
            if (index > 0) const SizedBox(height: AppSpacing.md),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (column, reason) in row.indexed) ...[
                    if (column > 0) const SizedBox(width: AppSpacing.md),
                    Expanded(child: _option(reason)),
                  ],
                ],
              ),
            ),
          ],
        ],
      );
    },
  );

  Widget _option(CounsellingReason reason) => CounsellingReasonOption(
    label: reason.label,
    selected: selected.contains(reason.code),
    onSelected: (chosen) => onChanged(reason.code, chosen),
  );

  List<List<CounsellingReason>> _rows(BuildContext context, double width) {
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final style = DefaultTextStyle.of(
      context,
    ).style.merge(AppTextStyles.chip);

    bool needsOwnRow(CounsellingReason reason) {
      final painter = TextPainter(
        text: TextSpan(text: reason.label, style: style),
        textScaler: scaler,
        textDirection: direction,
        maxLines: 1,
      )..layout();
      final labelWidth = painter.width;
      painter.dispose();
      return labelWidth >= width * _ownRowShare;
    }

    final rows = <List<CounsellingReason>>[];
    var open = false;
    for (final reason in reasons) {
      final alone = needsOwnRow(reason);
      if (open && !alone) {
        rows.last.add(reason);
        open = false;
      } else {
        rows.add([reason]);
        open = !alone;
      }
    }
    return rows;
  }
}

/// One reason, as a card that can be picked with others.
class CounsellingReasonOption extends StatelessWidget {
  const CounsellingReasonOption({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppRadius.button);
    final color = selected ? AppColors.followUpIconFg : scheme.onSurface;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      child: Material(
        color: selected ? AppColors.followUpIconBg : scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected
                ? AppColors.followUpIconFg
                : scheme.outlineVariant,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          onTap: () => onSelected(!selected),
          borderRadius: radius,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kMinInteractiveDimension,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Not colour alone.
                  if (selected) ...[
                    Icon(Icons.check, size: 16, color: color),
                    const SizedBox(width: AppSpacing.xs),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: AppTextStyles.chip.copyWith(color: color),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
