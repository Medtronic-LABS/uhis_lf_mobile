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

/// One save of a vote, handed back when it settles.
typedef CounsellingSave = ({int order, String vote, List<String>? reasons});

/// The rating of this visit's counselling message: whether a way out must ask
/// for it, and the vote the thumbs show. Everything starts empty, so nothing
/// is asked until all is known.
class CounsellingRatingBlock extends ChangeNotifier {
  bool _due = false;
  CounsellingRatingTarget? _target;
  bool _rated = false;
  String? _vote;
  List<String>? _reasons;
  int _saving = 0;
  int _latestSave = 0;
  bool _latestSettled = true;

  /// The newest save that succeeded, and what storage holds since.
  int _storedSave = 0;
  String? _storedVote;
  List<String>? _storedReasons;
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

  bool get savingVote => _saving > 0;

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
    if (_storedSave == 0) {
      _storedVote = vote;
      _storedReasons = reasons;
    }
    _rated = true;
  });

  /// Releases the block at once: storing the vote must not trap the SK.
  /// A down vote without [reasons] keeps the earlier ones, as storage does.
  CounsellingSave startVote(String vote, {List<String>? reasons}) {
    final save = (order: ++_latestSave, vote: vote, reasons: reasons);
    _set(() {
      _vote = vote;
      _reasons = _reasonsAfter(vote, reasons, _reasons);
      _saving++;
      _latestSettled = false;
      _rated = true;
    });
    return save;
  }

  /// Only the latest save decides what is shown. If it failed, that is the
  /// last vote that was stored.
  void endVote(CounsellingSave save, {required bool saved}) => _set(() {
    _saving--;
    if (saved && save.order > _storedSave) {
      _storedSave = save.order;
      _storedVote = save.vote;
      _storedReasons = _reasonsAfter(save.vote, save.reasons, _storedReasons);
    }
    if (save.order == _latestSave) _latestSettled = true;
    if (_latestSettled) {
      _vote = _storedVote;
      _reasons = _storedReasons;
    }
  });

  static List<String>? _reasonsAfter(
    String vote,
    List<String>? reasons,
    List<String>? earlier,
  ) => vote == VisitContentHelpfulnessVote.down ? reasons ?? earlier : null;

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
