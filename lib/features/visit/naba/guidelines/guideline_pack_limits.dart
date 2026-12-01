/// Every bound on guideline pack download, validation and sync in one place.
abstract final class GuidelinePackLimits {
  // Accepted shape of a downloaded pack.
  static final RegExp programmePattern = RegExp(r'^[A-Z][A-Z_]{0,31}$');
  static final RegExp hashPattern = RegExp(r'^[0-9a-f]{64}$');
  static const int maxPointers = 500;
  static const int maxTextLength = 4000;
  static const int maxPackBytes = 256 * 1024;

  /// Largest response accepted from `get_guideline_packs`.
  static const int maxResponseBytes = 2 * 1024 * 1024;

  /// Most programmes stored on the device.
  static const int maxProgrammes = 10;

  /// Most hashes sent in `knownHashes` (the server's own cap).
  static const int maxKnownHashes = 20;

  /// Longest server-supplied string written to a log or a result.
  static const int maxLogLength = 32;

  // Refresh cadence.
  /// Refresh interval used when the server has not supplied one.
  static const Duration throttle = Duration(hours: 6);

  /// Bounds applied to the server-supplied refresh interval.
  static const Duration minRefresh = Duration(hours: 1);
  static const Duration maxRefresh = Duration(hours: 24);
  static const Duration backoffBase = Duration(minutes: 5);
  static const Duration backoffMax = Duration(hours: 6);

  /// Longest server `Retry-After` honoured.
  static const Duration retryAfterMax = Duration(hours: 6);
  static const Duration loginRetryDelay = Duration(seconds: 15);

  /// The server's refresh interval [seconds] kept within
  /// [minRefresh]..[maxRefresh]. Clamps the integer before building the
  /// [Duration], which would overflow for huge values.
  static Duration clampRefresh(int seconds) {
    if (seconds < minRefresh.inSeconds) return minRefresh;
    if (seconds > maxRefresh.inSeconds) return maxRefresh;
    return Duration(seconds: seconds);
  }

  /// A server-supplied name cut to [maxLogLength], safe to log or return.
  static String logName(String name) =>
      name.length <= maxLogLength ? name : name.substring(0, maxLogLength);
}
