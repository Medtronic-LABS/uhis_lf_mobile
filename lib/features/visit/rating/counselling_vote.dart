import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/analytics/analytics_events.dart';
import '../../../core/analytics/visit_analytics.dart';
import '../../../core/constants/app_strings.dart';
import '../../../core/telemetry/visit_content_entry.dart';
import '../../../core/telemetry/visit_content_service.dart';
import '../../../core/telemetry/visit_content_uploader.dart';
import 'counselling_rating_block.dart';

/// Records one vote on [target], from the inline thumbs or the rating dialog.
///
/// [block] is updated before this returns, so the caller need not wait. The
/// vote is still stored and uploaded when the screen is left meanwhile.
Future<void> submitCounsellingVote(
  BuildContext context, {
  required CounsellingRatingBlock block,
  required CounsellingRatingTarget target,
  required String vote,
}) async {
  if (block.savingVote) return;
  Analytics.event(AnalyticsEvent.helpfulVote, {
    AnalyticsParam.visitId: GaVisit.currentId,
    AnalyticsParam.vote: vote,
    // Read before the vote releases the block: only that vote was forced.
    AnalyticsParam.ratingRequired: block.blocked,
  });
  block.startVote(vote);
  // Both outlive this screen; read before the first await.
  final messenger = ScaffoldMessenger.of(context);
  VisitContentUploader? uploader;
  try {
    uploader = context.read<VisitContentUploader>();
  } on ProviderNotFoundException {
    /* uploader optional in tests */
  }
  var saved = false;
  try {
    await context.read<VisitContentService>().recordHelpfulnessVote(
      visitUuid: target.visitUuid,
      patientId: target.patientId,
      vote: vote,
    );
    saved = true;
    // ignore: unawaited_futures
    uploader?.uploadPending();
  } on Object catch (e) {
    debugPrint('[VisitContent] vote not recorded: ${e.runtimeType}');
  }
  block.endVote(saved: saved);
  if (!messenger.mounted) return;
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        !saved
            ? NabaStrings.feedbackSaveFailed
            : vote == VisitContentHelpfulnessVote.up
            ? NabaStrings.feedbackThanks
            : NabaStrings.feedbackAcknowledged,
      ),
    ),
  );
}
