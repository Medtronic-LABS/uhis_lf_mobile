import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/analytics/analytics.dart';
import 'package:uhis_next/core/analytics/analytics_events.dart';
import 'package:uhis_next/core/db/member_assessment_history_dao.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_gate.dart';

class _FakeHistory extends Fake implements MemberAssessmentHistoryDao {
  int total = 5;
  bool saved = true;

  /// What the history answers now, after this visit saved its assessments.
  bool today = true;
  Object? countError;
  Object? todayError;
  int todayReads = 0;

  @override
  Future<int> countOwnVisits({required String practitionerId}) async {
    if (countError != null) throw countError!;
    return total;
  }

  @override
  Future<bool> hasOwnVisitToday({
    required String practitionerId,
    required String patientId,
  }) async {
    todayReads++;
    if (todayError != null) throw todayError!;
    return today;
  }

  @override
  Future<bool> isSavedOnDevice(String visitId) async => saved;
}

class _CapturingSink implements AnalyticsSink {
  final events = <(String, Map<String, Object>)>[];

  @override
  Future<void> logEvent(String name, Map<String, Object> params) async =>
      events.add((name, params));

  @override
  Future<void> logScreen(String screenName, String? screenClass) async {}

  @override
  Future<void> setUserId(String? id) async {}

  @override
  Future<void> setUserProperty(String name, String? value) async {}
}

void main() {
  late _FakeHistory history;
  late _CapturingSink sink;

  setUp(() {
    history = _FakeHistory();
    sink = _CapturingSink();
    Analytics.sink = sink;
  });

  tearDown(() => Analytics.sink = null);

  CounsellingRatingGate gate({
    String? skId = 'sk-1',
    int everyNth = 5,
    bool captureEnabled = true,
  }) => CounsellingRatingGate(
    history: history,
    userFhirId: () async => skId,
    everyNth: everyNth,
    captureEnabled: captureEnabled,
  );

  Map<String, Object> decision(String result, String reason) => {
    AnalyticsParam.result: result,
    AnalyticsParam.reason: reason,
  };

  void expectOneEvent(String result, String reason) {
    expect(sink.events, hasLength(1));
    expect(sink.events.single.$1, AnalyticsEvent.ratingGate);
    expect(sink.events.single.$2, decision(result, reason));
  }

  group('isDue', () {
    test('due on multiples of N', () async {
      for (final (total, due) in [
        (5, true),
        (10, true),
        (0, false),
        (4, false),
        (6, false),
      ]) {
        history.total = total;
        sink.events.clear();

        expect(
          await gate().isDue('v1', patientId: 'p1', hadVisitToday: false),
          due,
          reason: 'total $total',
        );
        expectOneEvent(due ? 'due' : 'not_due', due ? 'nth' : 'not_nth');
      }
    });

    final notDue =
        <
          String,
          ({
            String result,
            CounsellingRatingGate Function() build,
            bool? hadVisitToday,
            void Function() arrange,
          })
        >{
          'off': (
            result: 'not_due',
            build: () => gate(everyNth: 0),
            hadVisitToday: false,
            arrange: () {},
          ),
          'capture_disabled': (
            result: 'not_due',
            build: () => gate(captureEnabled: false),
            hadVisitToday: false,
            arrange: () {},
          ),
          'no_practitioner': (
            result: 'not_due',
            build: () => gate(skId: null),
            hadVisitToday: null,
            arrange: () {},
          ),
          'today_unknown': (
            result: 'failed',
            build: gate,
            hadVisitToday: null,
            arrange: () {},
          ),
          'nothing_saved': (
            result: 'not_due',
            build: gate,
            hadVisitToday: false,
            arrange: () => history.saved = false,
          ),
          'visited_today': (
            result: 'not_due',
            build: gate,
            hadVisitToday: true,
            arrange: () {},
          ),
          'no_counted_visit': (
            result: 'not_due',
            build: gate,
            hadVisitToday: false,
            arrange: () => history.today = false,
          ),
          'error': (
            result: 'failed',
            build: gate,
            hadVisitToday: false,
            arrange: () => history.countError = Exception('db'),
          ),
          'not_nth': (
            result: 'not_due',
            build: gate,
            hadVisitToday: false,
            arrange: () => history.total = 4,
          ),
        };

    for (final MapEntry(key: reason, value: c) in notDue.entries) {
      test('not due, with its reason: $reason', () async {
        c.arrange();

        expect(
          await c.build().isDue(
            'v1',
            patientId: 'p1',
            hadVisitToday: c.hadVisitToday,
          ),
          isFalse,
        );
        expectOneEvent(c.result, reason);
      });
    }

    test('a negative N turns the rule off', () async {
      expect(
        await gate(
          everyNth: -5,
        ).isDue('v1', patientId: 'p1', hadVisitToday: false),
        isFalse,
      );
      expectOneEvent('not_due', 'off');
    });

    test('a blank SK id is no SK id', () async {
      expect(
        await gate(
          skId: ' ',
        ).isDue('v1', patientId: 'p1', hadVisitToday: false),
        isFalse,
      );
      expectOneEvent('not_due', 'no_practitioner');
    });

    test('rows replaced by server rows before Step 3 stay due', () async {
      // The flow opened with no visit today; the server rows now read as one.
      history.today = true;

      expect(
        await gate().isDue('v1', patientId: 'p1', hadVisitToday: false),
        isTrue,
      );
    });

    for (final (read, arrange) in <(String, void Function(_FakeHistory))>[
      ('count', (h) => h.countError = StateError('closed')),
      ('visit today', (h) => h.todayError = StateError('closed')),
    ]) {
      test('an Error from the $read read fails open', () async {
        arrange(history);

        expect(
          await gate().isDue('v1', patientId: 'p1', hadVisitToday: false),
          isFalse,
        );
        expectOneEvent('failed', 'error');
      });
    }

    test('event carries no ids or totals', () async {
      await gate().isDue('v1', patientId: 'p1', hadVisitToday: false);

      expect(sink.events.single.$2.keys, {
        AnalyticsParam.result,
        AnalyticsParam.reason,
      });
    });
  });

  group('hadVisitToday', () {
    test('answers from history', () async {
      history.today = false;
      expect(await gate().hadVisitToday('p1'), isFalse);
      history.today = true;
      expect(await gate().hadVisitToday('p1'), isTrue);
    });

    for (final (name, everyNth, captureEnabled) in [
      ('N is zero', 0, true),
      ('N is negative', -5, true),
      ('capture is off', 5, false),
    ]) {
      test('reads nothing when $name', () async {
        var idReads = 0;
        final off = CounsellingRatingGate(
          history: history,
          userFhirId: () async {
            idReads++;
            return 'sk-1';
          },
          everyNth: everyNth,
          captureEnabled: captureEnabled,
        );

        expect(await off.hadVisitToday('p1'), isNull);
        expect(idReads, 0);
        expect(history.todayReads, 0);
      });
    }

    test('is unknown without an SK id', () async {
      expect(await gate(skId: null).hadVisitToday('p1'), isNull);
      expect(history.todayReads, 0);
    });

    test('is unknown when the read throws', () async {
      history.todayError = Exception('db');

      expect(await gate().hadVisitToday('p1'), isNull);
    });

    test('is unknown when the read raises an Error', () async {
      history.todayError = StateError('closed');

      expect(await gate().hadVisitToday('p1'), isNull);
    });
  });
}
