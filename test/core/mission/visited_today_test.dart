import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/mission/visited_today.dart';
import 'package:uhis_next/core/models/mission_queue_item.dart';

MissionQueueItem _item(String? patientId, DateTime? lastVisitAt) =>
    MissionQueueItem(
      id: patientId ?? 'x',
      type: MissionItemType.patientVisit,
      priority: MissionPriority.medium,
      priorityScore: 0,
      patientId: patientId,
      patientName: 'Test',
      reason: '',
      aiInsight: '',
      programmes: const {},
      lastVisitAt: lastVisitAt,
    );

// LEAP-298: a visit saved on the phone marks the Home card done at once.
void main() {
  final now = DateTime(2026, 12, 31, 15);

  test('a visit today, at any time of day, counts', () {
    expect(
      visitedTodayPatientIds([
        _item('morning', DateTime(2026, 12, 31, 0, 0)),
        _item('afternoon', DateTime(2026, 12, 31, 14, 59)),
        _item('evening', DateTime(2026, 12, 31, 23, 59)),
      ], now),
      {'morning', 'afternoon', 'evening'},
    );
  });

  test('yesterday, tomorrow, no visit or no patient do not count', () {
    expect(
      visitedTodayPatientIds([
        _item('yesterday', DateTime(2026, 12, 30, 23, 59)),
        _item('tomorrow', DateTime(2027, 1, 1)),
        _item('never', null),
        _item(null, DateTime(2026, 12, 31, 10)),
      ], now),
      isEmpty,
    );
  });
}
