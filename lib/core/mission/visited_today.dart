import '../models/mission_queue_item.dart';
import '../time/calendar_day.dart';

/// Patients on [queue] whose latest visit was today, by the phone's date.
///
/// Home's "Done" state also comes from encounters, but a visit saved by the
/// visit flow only becomes an encounter once sync brings it back. The
/// patient's last visit is stamped as soon as the visit is saved, so this
/// marks the card done straight away, online or offline (LEAP-298).
Set<String> visitedTodayPatientIds(
  Iterable<MissionQueueItem> queue, [
  DateTime? now,
]) {
  final today = CalendarDay.todayStart(now);
  final tomorrow = CalendarDay.tomorrowStart(today);
  return {
    for (final item in queue)
      if (item.patientId != null &&
          item.lastVisitAt != null &&
          !item.lastVisitAt!.isBefore(today) &&
          item.lastVisitAt!.isBefore(tomorrow))
        item.patientId!,
  };
}
