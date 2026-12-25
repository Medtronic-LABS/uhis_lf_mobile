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
    this.dayEnd,
  });

  /// No NCD visit stands in the way.
  static const open = NcdServiceGap._(locked: false);

  /// Spice `MAX_SERVICES_PER_DAY`.
  static const maxPerDay = 2;

  /// Spice `NCD_SERVICE_GAP_HOURS`.
  static const minGap = Duration(hours: 2);

  /// A device visit and a synced visit this close together are the same
  /// visit. The device sends the visit's `createdAt` (to the second) as
  /// `encounter.startTime`, and the server returns that as `visitDate`, so
  /// they normally match exactly; the margin only absorbs rounding. Two real
  /// NCD visits are never this close: the two-hour gap blocks the second.
  static const sameVisitWindow = Duration(minutes: 1);

  /// True when the NCD card must stay locked.
  final bool locked;

  /// The latest NCD visit today, when there is one.
  final DateTime? lastVisitAt;

  /// True when the lock is the daily cap, not the two-hour gap.
  final bool dailyLimitReached;

  /// Local midnight ending the day the rule was evaluated for; null when
  /// open. Only today's visits count, so every lock lifts by then.
  final DateTime? dayEnd;

  /// When the gap lock lifts: two hours after the last visit, or midnight
  /// if that comes first. Null when not gap-locked.
  DateTime? get availableAt {
    if (!locked || dailyLimitReached) return null;
    final afterGap = lastVisitAt?.add(minGap);
    final end = dayEnd;
    if (afterGap == null || end == null) return afterGap;
    return afterGap.isAfter(end) ? end : afterGap;
  }

  /// When the card should be checked again: [availableAt] for the gap, or
  /// midnight for the daily cap. Null when open.
  DateTime? get unlocksAt =>
      !locked ? null : (dailyLimitReached ? dayEnd : availableAt);

  /// Evaluates the rule from the member's NCD visit times.
  ///
  /// [deviceVisits] are visits saved on this device; [syncedVisits] come
  /// from the server history. The same visit can sit in both lists, so the
  /// day's count is the union: a synced visit within [sameVisitWindow] of a
  /// device visit is that visit, any other synced visit (e.g. recorded on
  /// another phone) adds to the count.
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
    final unmatched = [...device];
    var syncedOnly = 0;
    for (final s in synced) {
      final i = unmatched.indexWhere(
        (d) => d.difference(s).abs() <= sameVisitWindow,
      );
      if (i >= 0) {
        unmatched.removeAt(i);
      } else {
        syncedOnly++;
      }
    }
    final todayCount = device.length + syncedOnly;
    if (todayCount == 0) return open;
    final dayEnd = DateTime(at.year, at.month, at.day + 1);

    final last = [...device, ...synced]
        .reduce((a, b) => a.isAfter(b) ? a : b)
        .toLocal();
    if (todayCount >= maxPerDay) {
      return NcdServiceGap._(
        locked: true,
        lastVisitAt: last,
        dailyLimitReached: true,
        dayEnd: dayEnd,
      );
    }
    final locked = at.difference(last) < minGap;
    return NcdServiceGap._(
      locked: locked,
      lastVisitAt: last,
      dayEnd: locked ? dayEnd : null,
    );
  }
}

/// Snackbar copy for a locked NCD card.
String ncdServiceGapMessage(NcdServiceGap gap) {
  final daily = TriageStrings.ncdDailyLimitMessage(NcdServiceGap.maxPerDay);
  if (gap.dailyLimitReached) return daily;
  final last = gap.lastVisitAt;
  final next = gap.availableAt;
  if (last == null || next == null) return daily;
  return TriageStrings.ncdGapLockMessage(
    lastVisit: AppDateFormat.time(last),
    availableAt: AppDateFormat.time(next),
  );
}
