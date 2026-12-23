import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Whether this visit's ways out are held until the SK rates the counselling
/// message. Everything starts false, so nothing is held until all is known.
class CounsellingRatingBlock extends ChangeNotifier {
  bool _due = false;
  bool _shown = false;
  bool _rated = false;
  bool _disposed = false;

  /// Whether this visit requires a rating.
  bool get due => _due;

  /// Due, the thumbs can be tapped, and neither has been yet.
  bool get blocked => _due && _shown && !_rated;

  void setDue(bool value) => _set(() => _due = value);

  /// Whether the thumbs are on screen and can be tapped.
  void setShown(bool value) => _set(() => _shown = value);

  void markRated() => _set(() => _rated = true);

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
