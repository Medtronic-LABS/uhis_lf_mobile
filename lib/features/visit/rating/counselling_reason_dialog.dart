import 'package:flutter/material.dart';

import '../../../core/constants/app_strings.dart';
import '../../../core/telemetry/visit_content_entry.dart';

/// Asks why a counselling message got a thumbs-down. Returns the
/// `VisitContentHelpfulnessReason` submitted, or null when the dialog is closed.
Future<String?> showCounsellingReasonDialog(BuildContext context) =>
    showDialog<String>(
      context: context,
      builder: (_) => const CounsellingReasonDialog(),
    );

class CounsellingReasonDialog extends StatefulWidget {
  const CounsellingReasonDialog({super.key});

  @override
  State<CounsellingReasonDialog> createState() =>
      _CounsellingReasonDialogState();
}

class _CounsellingReasonDialogState extends State<CounsellingReasonDialog> {
  String? _reason;

  /// A second tap during the closing animation must not pop the screen too.
  void _submit() {
    if (ModalRoute.of(context)?.isCurrent ?? false) {
      Navigator.of(context).pop(_reason);
    }
  }

  static String _label(String reason) => switch (reason) {
    VisitContentHelpfulnessReason.notRelevant => NabaStrings.reasonNotRelevant,
    VisitContentHelpfulnessReason.incorrect => NabaStrings.reasonIncorrect,
    VisitContentHelpfulnessReason.hardToUnderstand =>
      NabaStrings.reasonHardToUnderstand,
    VisitContentHelpfulnessReason.tooLong => NabaStrings.reasonTooLong,
    _ => NabaStrings.reasonOther,
  };

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(NabaStrings.reasonDialogTitle),
      content: SingleChildScrollView(
        child: RadioGroup<String>(
          groupValue: _reason,
          onChanged: (reason) => setState(() => _reason = reason),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final reason in VisitContentHelpfulnessReason.all)
                RadioListTile<String>(
                  value: reason,
                  title: Text(_label(reason)),
                  contentPadding: EdgeInsets.zero,
                ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: _reason == null ? null : _submit,
          child: Text(EnrollmentStrings.submit),
        ),
      ],
    );
  }
}
