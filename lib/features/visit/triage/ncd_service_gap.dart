import '../../../core/constants/app_strings.dart';
import '../../../core/i18n/app_date_format.dart';

/// Whether a new NCD visit may start for a member right now (LEAP-309).
///
/// Mirrors Spice `MetaRepository.isDailyServiceLimitReached` for the NCD menu
/// (UHIS-2184): the NCD tile is disabled once the member has [maxPerDay] NCD
/// visits today, or while the latest NCD visit today is less than [minGap]
/// old. Today is the local calendar day, so a visit late at night never
/// blocks one after midnight.
///
/// Blocking the second visit is what keeps the timeline to one NCD visit per
/// two-hour window: no duplicate is ever recorded, so none needs hiding.
class NcdServiceGap {
  const NcdServiceGap._({
    required this.locked,
    this.lastVisitAt,
    this.dailyLimitReached = false,
  });

  /// No NCD visit stands in the way.
  static const open = NcdServiceGap._(locked: false);

  /// Spice `MAX_SERVICES_PER_DAY`.
  static const maxPerDay = 2;

  /// Spice `NCD_SERVICE_GAP_HOURS`.
  static const minGap = Duration(hours: 2);

  /// True when the NCD card must stay locked.
  final bool locked;

  /// The latest NCD visit today, when there is one.
  final DateTime? lastVisitAt;

  /// True when the lock is the daily cap, not the two-hour gap.
  final bool dailyLimitReached;

  /// When the gap lock lifts; null when not gap-locked.
  DateTime? get availableAt => locked && !dailyLimitReached
      ? lastVisitAt?.add(minGap)
      : null;

  /// Evaluates the rule from the member's NCD visit times.
  ///
  /// [deviceVisits] are visits saved on this device; [syncedVisits] come
  /// from the server history. The same visit can sit in both lists, so the
  /// counts are compared, never added: each list on its own holds a visit
  /// once.
  factory NcdServiceGap.evaluate({
    required Iterable<DateTime> deviceVisits,
    required Iterable<DateTime> syncedVisits,
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now()).toLocal();
    bool isToday(DateTime d) {
      final l = d.toLocal();
      return l.year == at.year && l.month == at.month && l.day == at.day;
    }

    final device = deviceVisits.where(isToday).toList();
    final synced = syncedVisits.where(isToday).toList();
    final todayCount =
        device.length > synced.length ? device.length : synced.length;
    if (todayCount == 0) return open;

    final last = [...device, ...synced]
        .reduce((a, b) => a.isAfter(b) ? a : b)
        .toLocal();
    if (todayCount >= maxPerDay) {
      return NcdServiceGap._(
        locked: true,
        lastVisitAt: last,
        dailyLimitReached: true,
      );
    }
    return NcdServiceGap._(
      locked: at.difference(last) < minGap,
      lastVisitAt: last,
    );
  }
}

/// Snackbar copy for a locked NCD card.
String ncdServiceGapMessage(NcdServiceGap gap) {
  if (gap.dailyLimitReached) return TriageStrings.ncdDailyLimitMessage;
  final last = gap.lastVisitAt;
  final next = gap.availableAt;
  if (last == null || next == null) return TriageStrings.ncdDailyLimitMessage;
  return TriageStrings.ncdGapLockMessage(
    lastVisit: AppDateFormat.time(last),
    availableAt: AppDateFormat.time(next),
  );
}
