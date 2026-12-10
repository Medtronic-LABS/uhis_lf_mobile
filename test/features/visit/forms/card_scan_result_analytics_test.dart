import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/analytics/analytics.dart';
import 'package:uhis_next/core/analytics/analytics_events.dart';
import 'package:uhis_next/features/visit/forms/unified_form_screen.dart';
import 'package:uhis_next/features/visit/immunisation/card_scan_failure.dart';

class _Sink implements AnalyticsSink {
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

/// GA `card_scan_result` for the ANC/NCD scan buttons (LEAP-107).
void main() {
  late _Sink sink;

  setUp(() {
    sink = _Sink();
    Analytics.sink = sink;
  });

  tearDown(() => Analytics.sink = null);

  test('scan never opened: failure_reason sent, scan_ms left out', () {
    trackCardScanResult(
      'anc',
      'enc-1',
      null,
      AnalyticsValue.failed,
      failure: CardScanFailure.visitNotResolved,
    );

    final (name, params) = sink.events.single;
    expect(name, AnalyticsEvent.cardScanResult);
    expect(params[AnalyticsParam.card], 'anc');
    expect(params[AnalyticsParam.result], AnalyticsValue.failed);
    expect(params[AnalyticsParam.failureReason], 'visit_not_resolved');
    expect(params.containsKey(AnalyticsParam.scanMs), isFalse);
  });

  test('failed scan: failure_reason and scan_ms both sent', () {
    final openedAt = DateTime.now().millisecondsSinceEpoch - 2000;
    trackCardScanResult(
      'ncd',
      'enc-1',
      openedAt,
      AnalyticsValue.failed,
      failure: CardScanFailure.wrongCard,
    );

    final params = sink.events.single.$2;
    expect(params[AnalyticsParam.failureReason], 'wrong_card');
    expect(params[AnalyticsParam.scanMs], greaterThanOrEqualTo(2000));
  });

  test('cancelled scan: no failure_reason', () {
    trackCardScanResult(
      'ncd',
      'enc-1',
      DateTime.now().millisecondsSinceEpoch,
      AnalyticsValue.cancelled,
    );

    final params = sink.events.single.$2;
    expect(params[AnalyticsParam.result], AnalyticsValue.cancelled);
    expect(params.containsKey(AnalyticsParam.failureReason), isFalse);
    expect(params.containsKey(AnalyticsParam.scanMs), isTrue);
  });
  group('trackCardScanClosed (screen closed with no result)', () {
    test('a reported failure is sent as failed with its reason', () {
      trackCardScanClosed(
        'anc',
        'enc-1',
        DateTime.now().millisecondsSinceEpoch,
        CardScanFailure.blurry,
      );

      final params = sink.events.single.$2;
      expect(params[AnalyticsParam.result], AnalyticsValue.failed);
      expect(params[AnalyticsParam.failureReason], 'blurry');
    });

    test('no reported failure is sent as cancelled', () {
      trackCardScanClosed(
        'ncd',
        'enc-1',
        DateTime.now().millisecondsSinceEpoch,
        null,
      );

      final params = sink.events.single.$2;
      expect(params[AnalyticsParam.result], AnalyticsValue.cancelled);
      expect(params.containsKey(AnalyticsParam.failureReason), isFalse);
    });
  });
}
