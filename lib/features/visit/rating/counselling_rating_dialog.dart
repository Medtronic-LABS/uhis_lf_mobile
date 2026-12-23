import 'package:flutter/material.dart';

import '../../../core/constants/app_strings.dart';
import '../../../core/telemetry/visit_content_entry.dart';

/// Asks the SK to rate [message]. Returns the `VisitContentHelpfulnessVote`
/// tapped, or null when the dialog is closed without one.
Future<String?> showCounsellingRatingDialog(
  BuildContext context, {
  required String message,
}) => showDialog<String>(
  context: context,
  builder: (_) => CounsellingRatingDialog(message: message),
);

class CounsellingRatingDialog extends StatelessWidget {
  const CounsellingRatingDialog({super.key, required this.message});

  final String message;

  /// A second tap during the closing animation must not pop the screen too.
  void _close(BuildContext context, String vote) {
    if (ModalRoute.of(context)?.isCurrent ?? false) {
      Navigator.of(context).pop(vote);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(NabaStrings.ratingDialogTitle),
      content: SingleChildScrollView(child: Text(message)),
      actions: [
        OutlinedButton.icon(
          onPressed: () => _close(context, VisitContentHelpfulnessVote.down),
          icon: const Icon(Icons.thumb_down_alt_outlined),
          label: Text(NabaStrings.dislikeButton),
        ),
        OutlinedButton.icon(
          onPressed: () => _close(context, VisitContentHelpfulnessVote.up),
          icon: const Icon(Icons.thumb_up_alt_outlined),
          label: Text(NabaStrings.likeButton),
        ),
      ],
    );
  }
}
