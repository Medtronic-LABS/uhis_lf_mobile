import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../../core/telemetry/visit_content_entry.dart';
import '../../../core/theme/app_theme.dart';

/// The counselling message on screen, with what a vote on it is stored under.
typedef CounsellingRatingTarget = ({
  String message,
  String visitUuid,
  String patientId,
});

/// The rating of this visit's counselling message: whether a way out must ask
/// for it, and the vote the thumbs show. Everything starts empty, so nothing
/// is asked until all is known.
class CounsellingRatingBlock extends ChangeNotifier {
  bool _due = false;
  CounsellingRatingTarget? _target;
  bool _rated = false;
  String? _vote;
  List<String>? _reasons;
  bool _savingVote = false;
  bool _asking = false;
  bool _disposed = false;

  /// Whether this visit requires a rating.
  bool get due => _due;

  /// The message whose thumbs can be tapped, or null when there is none.
  CounsellingRatingTarget? get target => _target;

  /// Due, the thumbs can be tapped, and neither has been yet.
  bool get blocked => _due && _target != null && !_rated;

  /// The `VisitContentHelpfulnessVote` to show as selected.
  String? get vote => _vote;

  /// The `VisitContentHelpfulnessReason` codes of a down vote.
  List<String>? get reasons => _reasons;

  bool get savingVote => _savingVote;

  /// Whether the rating sheet is open.
  bool get asking => _asking;

  /// Set on the card showing the message, so it can be scrolled back to.
  final GlobalKey messageKey = GlobalKey();

  void showMessage() {
    final card = messageKey.currentContext;
    if (card == null) return;
    unawaited(Scrollable.ensureVisible(card, duration: AppAnimations.sheet));
  }

  /// Runs one rating sheet at a time: null when one is already open.
  Future<T?> ask<T>(Future<T?> Function() sheet) async {
    if (_asking) return null;
    _asking = true;
    try {
      return await sheet();
    } finally {
      _asking = false;
    }
  }

  void setDue(bool value) => _set(() => _due = value);

  /// The message whose thumbs are on screen, or null once they are gone.
  void setShown(CounsellingRatingTarget? target) =>
      _set(() => _target = target);

  /// A vote stored earlier; one tapped on this screen is newer and stays.
  void restoreVote(String vote, {List<String>? reasons}) => _set(() {
    if (_vote == null) {
      _vote = vote;
      _reasons = reasons;
    }
    _rated = true;
  });

  /// Releases the block at once: storing the vote must not trap the SK.
  /// A down vote without [reasons] keeps the earlier ones, as storage does.
  void startVote(String vote, {List<String>? reasons}) => _set(() {
    _vote = vote;
    _reasons = vote == VisitContentHelpfulnessVote.down
        ? reasons ?? _reasons
        : null;
    _savingVote = true;
    _rated = true;
  });

  void endVote({required bool saved}) => _set(() {
    _savingVote = false;
    if (!saved) {
      _vote = null;
      _reasons = null;
    }
  });

  /// The value changes at once. Listeners are told after the frame when it
  /// changes while the tree is being built or torn down (the thumbs leaving).
  void _set(VoidCallback change) {
    if (_disposed) return;
    change();
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      notifyListeners();
      return;
    }
    scheduler.addPostFrameCallback((_) {
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
