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
import 'counselling_rating_sheet.dart';

/// Casts one rating of [target], from the inline thumbs ([vote]) or from a way
/// out that was held (no [vote]). The one path for both.
///
/// A thumbs-up is recorded at once. A thumbs-down opens the rating sheet: when
/// the rating is [required] it counts only once submitted; otherwise it is
/// recorded first and closing the sheet keeps it. No sheet opens when content
/// capture is off, as its reasons would be discarded. Returns false when
/// nothing was recorded. Storing is never awaited: it still finishes when the
/// screen is left meanwhile.
Future<bool> castCounsellingVote(
  BuildContext context, {
  required CounsellingRatingBlock block,
  required CounsellingRatingTarget target,
  required bool required,
  String? vote,
  bool? captureEnabled,
}) async {
  if (block.savingVote || block.asking) return false;
  final recorder = _VoteRecorder.of(context, block: block, target: target);
  void logVote(String cast) => Analytics.event(AnalyticsEvent.helpfulVote, {
    AnalyticsParam.visitId: GaVisit.currentId,
    AnalyticsParam.vote: cast,
    AnalyticsParam.ratingRequired: required,
  });
  // Empty for a helpful rating. No visit id: it is the server's visitUuid, so
  // it would tie each reason to patient records.
  void logReasons(CounsellingRating rating) {
    for (final reason in rating.reasons ?? const <String>[]) {
      Analytics.event(AnalyticsEvent.helpfulnessReason, {
        AnalyticsParam.helpfulnessReason: reason,
        AnalyticsParam.ratingRequired: required,
      });
    }
  }

  Future<CounsellingRating?> askRating() => block.ask(
    () => showCounsellingRatingSheet(
      context,
      required: required,
      initialVote: vote,
      initialReasons: block.reasons,
      onBackToMessage: block.showMessage,
    ),
  );

  final opensSheet =
      vote != VisitContentHelpfulnessVote.up &&
      (captureEnabled ?? AppConfig.visitContentTelemetryEnabled);
  if (vote != null && !opensSheet) {
    logVote(vote);
    unawaited(recorder.record(vote));
    return true;
  }
  if (required) {
    final rating = await askRating();
    if (rating == null) return false;
    logVote(rating.vote);
    logReasons(rating);
    unawaited(recorder.record(rating.vote, reasons: rating.reasons));
    return true;
  }
  const down = VisitContentHelpfulnessVote.down;
  logVote(down);
  final stored = recorder.store(down);
  final rating = await askRating();
  if (rating == null) {
    unawaited(stored.then((saved) => recorder.tell(down, saved: saved)));
    return true;
  }
  if (rating.vote != down) logVote(rating.vote);
  logReasons(rating);
  unawaited(recorder.record(rating.vote, reasons: rating.reasons));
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

  Future<void> record(String vote, {List<String>? reasons}) async =>
      tell(vote, saved: await store(vote, reasons: reasons));

  /// Releases the block before the first await. Returns whether it was saved.
  Future<bool> store(String vote, {List<String>? reasons}) async {
    final save = block.startVote(vote, reasons: reasons);
    var saved = false;
    try {
      saved =
          await _service?.recordHelpfulnessVote(
            visitUuid: target.visitUuid,
            patientId: target.patientId,
            vote: vote,
            reasons: reasons,
          ) ??
          false;
    } on Object catch (e) {
      debugPrint('[VisitContent] vote not recorded: ${e.runtimeType}');
    }
    if (saved) unawaited(_uploader?.uploadPending());
    block.endVote(save, saved: saved);
    return saved;
  }

  void tell(String vote, {required bool saved}) {
    if (!_messenger.mounted) return;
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
