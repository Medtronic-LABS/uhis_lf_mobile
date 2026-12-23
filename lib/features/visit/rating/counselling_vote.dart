import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/analytics/analytics_events.dart';
import '../../../core/analytics/visit_analytics.dart';
import '../../../core/config/app_config.dart';
import '../../../core/constants/app_strings.dart';
import '../../../core/telemetry/visit_content_entry.dart';
import '../../../core/telemetry/visit_content_service.dart';
import '../../../core/telemetry/visit_content_uploader.dart';
import 'counselling_rating_block.dart';
import 'counselling_reason_dialog.dart';

/// Casts one vote on [target], from the inline thumbs or the rating dialog, and
/// asks why on a thumbs-down.
///
/// No reason is asked when content capture is off, as it would be discarded.
/// When the rating is [required], a down vote counts only once a reason is
/// submitted; otherwise it is recorded first and the reason is optional.
/// Returns false when nothing was recorded. Storing is never awaited: it still
/// finishes when the screen is left meanwhile.
Future<bool> castCounsellingVote(
  BuildContext context, {
  required CounsellingRatingBlock block,
  required CounsellingRatingTarget target,
  required String vote,
  required bool required,
  bool? captureEnabled,
}) async {
  if (block.savingVote || block.asking) return false;
  final recorder = _VoteRecorder.of(context, block: block, target: target);
  void logVote() => Analytics.event(AnalyticsEvent.helpfulVote, {
    AnalyticsParam.visitId: GaVisit.currentId,
    AnalyticsParam.vote: vote,
    AnalyticsParam.ratingRequired: required,
  });
  Future<String?> askReason() =>
      block.ask(() => showCounsellingReasonDialog(context));

  if (vote != VisitContentHelpfulnessVote.down ||
      !(captureEnabled ?? AppConfig.visitContentTelemetryEnabled)) {
    logVote();
    unawaited(recorder.record(vote));
    return true;
  }
  if (required) {
    final reason = await askReason();
    if (reason == null) return false;
    logVote();
    unawaited(recorder.record(vote, reason: reason));
    return true;
  }
  logVote();
  unawaited(recorder.record(vote));
  final reason = await askReason();
  if (reason != null) {
    unawaited(recorder.record(vote, reason: reason, thank: false));
  }
  return true;
}

/// Stores a vote and tells the SK. Everything it needs is read up front, so it
/// works after the screen is gone.
class _VoteRecorder {
  _VoteRecorder.of(
    BuildContext context, {
    required this.block,
    required this.target,
  }) : _messenger = ScaffoldMessenger.of(context),
       _service = _maybeRead<VisitContentService>(context),
       _uploader = _maybeRead<VisitContentUploader>(context);

  final CounsellingRatingBlock block;
  final CounsellingRatingTarget target;
  final ScaffoldMessengerState _messenger;
  final VisitContentService? _service;
  final VisitContentUploader? _uploader;

  /// Null in tests that provide none.
  static T? _maybeRead<T>(BuildContext context) {
    try {
      return context.read<T>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  /// Releases the block before the first await. A failure is always shown; a
  /// success only when [thank] is set.
  Future<void> record(String vote, {String? reason, bool thank = true}) async {
    block.startVote(vote);
    var saved = false;
    try {
      saved =
          await _service?.recordHelpfulnessVote(
            visitUuid: target.visitUuid,
            patientId: target.patientId,
            vote: vote,
            reason: reason,
          ) ??
          false;
    } on Object catch (e) {
      debugPrint('[VisitContent] vote not recorded: ${e.runtimeType}');
    }
    if (saved) unawaited(_uploader?.uploadPending());
    block.endVote(saved: saved);
    if (!_messenger.mounted || (saved && !thank)) return;
    _messenger.showSnackBar(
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
}
