import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/i18n/app_date_format.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/features/visit/triage/ncd_service_gap.dart';

/// LEAP-309 — Spice `isDailyServiceLimitReached` for NCD (UHIS-2184).
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await AppDateFormat.ensureInitialised();
  });

  setUp(() => AppLocale.current = AppLanguage.english);

  final now = DateTime(2026, 12, 22, 14, 0);

  NcdServiceGap gap({
    List<DateTime> device = const [],
    List<DateTime> synced = const [],
    DateTime? at,
  }) =>
      NcdServiceGap.evaluate(
        deviceVisits: device,
        syncedVisits: synced,
        now: at ?? now,
      );

  group('NcdServiceGap.evaluate', () {
    test('open when the member has no NCD visit', () {
      expect(gap().locked, isFalse);
    });

    test('locked within 2 hours of the last NCD visit', () {
      final last = DateTime(2026, 12, 22, 12, 30);
      final g = gap(device: [last]);
      expect(g.locked, isTrue);
      expect(g.dailyLimitReached, isFalse);
      expect(g.lastVisitAt, last);
      expect(g.availableAt, DateTime(2026, 12, 22, 14, 30));
      expect(g.unlocksAt, DateTime(2026, 12, 22, 14, 30));
    });

    test('open again once 2 hours have passed', () {
      expect(gap(device: [DateTime(2026, 12, 22, 12, 0)]).locked, isFalse);
    });

    test('a visit from yesterday never blocks today', () {
      final g = gap(
        device: [DateTime(2026, 12, 21, 23, 30)],
        at: DateTime(2026, 12, 22, 0, 30),
      );
      expect(g.locked, isFalse);
    });

    test('locked for the day after 2 NCD visits', () {
      final g = gap(device: [
        DateTime(2026, 12, 22, 8, 0),
        DateTime(2026, 12, 22, 10, 30),
      ]);
      expect(g.locked, isTrue);
      expect(g.dailyLimitReached, isTrue);
      expect(g.availableAt, isNull);
    });

    test('one visit on device and in history counts once', () {
      final visit = DateTime(2026, 12, 22, 9, 0);
      final g = gap(
        device: [visit],
        synced: [visit.add(const Duration(seconds: 3))],
      );
      expect(g.locked, isFalse);
    });

    test('synced visits from another device count', () {
      final g = gap(
        device: [DateTime(2026, 12, 22, 8, 0)],
        synced: [
          DateTime(2026, 12, 22, 8, 0),
          DateTime(2026, 12, 22, 10, 0),
        ],
      );
      expect(g.dailyLimitReached, isTrue);
    });

    test('a synced visit from another phone adds to an unsynced one here', () {
      // Review case: one NCD visit synced from another device, a different
      // one saved here and not yet uploaded. That is 2 today, not 1.
      final g = gap(
        device: [DateTime(2026, 12, 22, 11, 0)],
        synced: [DateTime(2026, 12, 22, 8, 0)],
      );
      expect(g.locked, isTrue);
      expect(g.dailyLimitReached, isTrue);
    });

    test('device and synced copies of the same 2 visits count 2', () {
      final a = DateTime(2026, 12, 22, 8, 0);
      final b = DateTime(2026, 12, 22, 10, 0);
      final g = gap(device: [a, b], synced: [b, a]);
      expect(g.dailyLimitReached, isTrue);
      expect(g.lastVisitAt, b);
    });

    test('a 1-visit day is not capped when both lists hold it', () {
      final visit = DateTime(2026, 12, 22, 9, 0, 0, 750);
      // Synced copy is the same second, without the milliseconds.
      final g = gap(device: [visit], synced: [DateTime(2026, 12, 22, 9, 0)]);
      expect(g.dailyLimitReached, isFalse);
    });

    test('a late visit unlocks at midnight, not 2 hours later', () {
      final g = gap(
        device: [DateTime(2026, 12, 22, 23, 0)],
        at: DateTime(2026, 12, 22, 23, 30),
      );
      expect(g.locked, isTrue);
      expect(g.availableAt, DateTime(2026, 12, 23));
      expect(g.unlocksAt, DateTime(2026, 12, 23));
    });

    test('the daily cap is re-checked at midnight', () {
      final g = gap(device: [
        DateTime(2026, 12, 22, 8, 0),
        DateTime(2026, 12, 22, 10, 30),
      ]);
      expect(g.unlocksAt, DateTime(2026, 12, 23));
    });

    test('open has nothing to re-check', () {
      expect(gap().unlocksAt, isNull);
      expect(gap(device: [DateTime(2026, 12, 22, 9, 0)]).unlocksAt, isNull);
    });

    test('the latest visit across both sources sets the gap', () {
      final g = gap(
        device: [DateTime(2026, 12, 22, 9, 0)],
        synced: [DateTime(2026, 12, 22, 13, 0)],
      );
      expect(g.locked, isTrue);
      expect(g.lastVisitAt, DateTime(2026, 12, 22, 13, 0));
    });
  });

  group('ncdServiceGapMessage', () {
    test('gap lock names the visit time and when NCD opens', () {
      final msg = ncdServiceGapMessage(
        gap(device: [DateTime(2026, 12, 22, 12, 30)]),
      );
      expect(msg, contains('12:30'));
      expect(msg, contains('2:30'));
    });

    test('a late visit names midnight as the time NCD opens', () {
      final msg = ncdServiceGapMessage(gap(
        device: [DateTime(2026, 12, 22, 23, 0)],
        at: DateTime(2026, 12, 22, 23, 30),
      ));
      expect(msg, contains('11:00'));
      expect(msg, contains('12:00'));
      expect(msg, isNot(contains('1:00 AM')));
    });

    test('daily cap says 2 visits are already recorded', () {
      final msg = ncdServiceGapMessage(gap(device: [
        DateTime(2026, 12, 22, 8, 0),
        DateTime(2026, 12, 22, 10, 30),
      ]));
      expect(msg, '2 NCD visits already recorded today');
    });
  });
}
