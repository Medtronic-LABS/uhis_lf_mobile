import 'package:flutter/material.dart';

import '../../../core/constants/app_strings.dart';
import '../../../core/theme/app_theme.dart';

/// Inline search field for the Mission Dashboard header.
///
/// Filters the dashboard's own loaded patient queue (by name, mobile, or NID)
/// without opening a full-screen overlay or navigating to the patient page.
/// Calls [onChanged] on every keystroke so the caller can apply the filter
/// synchronously from its cached queue.
class DashboardSearchField extends StatefulWidget {
  const DashboardSearchField({
    super.key,
    this.initialValue = '',
    required this.onChanged,
    required this.onScan,
    this.scanned = false,
  });

  /// Current value of the backing filter state (e.g. `DashboardFilterState`),
  /// so this field's displayed text stays in sync with it even when the value
  /// changes for a reason other than the user typing here — e.g. this widget
  /// remounting after a `context.go()` round trip that preserves the filter,
  /// or an external "Clear filters" action.
  final String initialValue;
  final ValueChanged<String> onChanged;

  /// The scan button: search by an NID or QR card (LEAP-300). Search only;
  /// Add Household stays on the home + button.
  final VoidCallback onScan;

  /// The text is a scanned NID or QR code, not typed.
  final bool scanned;

  @override
  State<DashboardSearchField> createState() => _DashboardSearchFieldState();
}

class _DashboardSearchFieldState extends State<DashboardSearchField> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void didUpdateWidget(covariant DashboardSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialValue != oldWidget.initialValue &&
        widget.initialValue != _ctrl.text) {
      _ctrl.value = TextEditingValue(
        text: widget.initialValue,
        selection: TextSelection.collapsed(offset: widget.initialValue.length),
      );
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 40,
      child: TextField(
        controller: _ctrl,
        onChanged: widget.onChanged,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
        decoration: InputDecoration(
          hintText: SearchStrings.barHint,
          hintStyle: const TextStyle(
            color: AppColors.textDisabled,
            fontSize: 14,
            fontWeight: FontWeight.w400,
          ),
          prefixIcon: Padding(
            padding: const EdgeInsets.only(left: 10, right: 4),
            child: widget.scanned
                ? const Icon(
                    Icons.qr_code_2_rounded,
                    key: Key('dashboardSearchScanned'),
                    color: AppColors.pink,
                    size: 16,
                  )
                : const Icon(
                    Icons.search_rounded,
                    color: AppColors.textDisabled,
                    size: 16,
                  ),
          ),
          prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          suffixIcon: ValueListenableBuilder<TextEditingValue>(
            valueListenable: _ctrl,
            builder: (context, value, child) {
              if (value.text.isEmpty) {
                return IconButton(
                  icon: const Icon(
                    Icons.qr_code_2_rounded,
                    color: AppColors.pink,
                    size: 20,
                  ),
                  tooltip: SearchStrings.scanNidTooltip,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  onPressed: widget.onScan,
                );
              }
              return IconButton(
                icon: const Icon(Icons.close_rounded, size: 16, color: AppColors.textDisabled),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                onPressed: () {
                  _ctrl.clear();
                  widget.onChanged('');
                },
              );
            },
          ),
          filled: true,
          fillColor: Colors.white,
          contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.button),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.button),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadius.button),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }
}
