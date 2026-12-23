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

    test('daily cap says 2 visits are already recorded', () {
      final msg = ncdServiceGapMessage(gap(device: [
        DateTime(2026, 12, 22, 8, 0),
        DateTime(2026, 12, 22, 10, 30),
      ]));
      expect(msg, '2 NCD visits already recorded today');
    });
  });
}
