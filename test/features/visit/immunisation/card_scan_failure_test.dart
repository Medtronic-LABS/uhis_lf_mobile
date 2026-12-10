import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/api/frappe_client.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/bn_numerals.dart';
import 'package:uhis_next/features/visit/immunisation/card_extraction_transport.dart';
import 'package:uhis_next/features/visit/immunisation/card_scan_failure.dart';
import 'package:uhis_next/features/visit/immunisation/epi_card_scanner.dart';

void main() {
  epiScanResultTests();

  group('CardScanFailure.analyticsValue', () {
    test('every cause has a distinct snake_case GA code', () {
      final codes = CardScanFailure.values
          .map((f) => f.analyticsValue)
          .toList();
      expect(codes.toSet().length, CardScanFailure.values.length);
      for (final c in codes) {
        expect(c, matches(RegExp(r'^[a-z]+(_[a-z]+)*$')));
        expect(c.length, lessThanOrEqualTo(100));
      }
    });

    test('wrong card and not identified stay apart', () {
      expect(CardScanFailure.wrongCard.analyticsValue, 'wrong_card');
      expect(
        CardScanFailure.cardNotIdentified.analyticsValue,
        'card_not_identified',
      );
    });
  });

  group('epiScanFailureReason', () {
    test('a successful read has no reason', () {
      expect(
        epiScanFailureReason(success: true, failure: CardScanFailure.blurry),
        isNull,
      );
    });

    test('a failed read reports its cause', () {
      expect(
        epiScanFailureReason(success: false, failure: CardScanFailure.blurry),
        'blurry',
      );
      expect(
        epiScanFailureReason(
          success: false,
          failure: CardScanFailure.wrongCard,
        ),
        'wrong_card',
      );
    });

    test('a failed read with no cause is unreadable', () {
      expect(epiScanFailureReason(success: false), 'unreadable');
    });
  });

  group('CardScanFailureStrings.forFailure', () {
    test('every failure has a distinct, non-empty message', () {
      final messages = {
        for (final f in CardScanFailure.values)
          f: CardScanFailureStrings.forFailure(f, visitNumber: 3),
      };
      expect(messages.values.every((m) => m.isNotEmpty), isTrue);
      expect(messages.values.toSet().length, CardScanFailure.values.length);
    });

    test('visit-data-missing names the visit', () {
      expect(
        CardScanFailureStrings.forFailure(
          CardScanFailure.visitDataMissing,
          visitNumber: 3,
        ),
        contains(BnNumerals.localize('3')),
      );
    });
  });

  group('CardExtractionTransport failure mapping', () {
    CardScanFailure map(FrappeErrorKind kind, {int? status}) =>
        CardExtractionTransport.failureFor(
          FrappeException(kind, 'x', statusCode: status),
        );

    test('417 (photo cannot be read) is unreadable', () {
      expect(
        map(FrappeErrorKind.unavailable, status: 417),
        CardScanFailure.unreadable,
      );
    });

    test('no response (offline, DNS, timeout) is offline', () {
      expect(map(FrappeErrorKind.network), CardScanFailure.offline);
    });

    test('other server errors are serviceUnavailable', () {
      expect(
        map(FrappeErrorKind.unavailable, status: 500),
        CardScanFailure.serviceUnavailable,
      );
      expect(
        map(FrappeErrorKind.badResponse),
        CardScanFailure.serviceUnavailable,
      );
    });
  });
}

void epiScanResultTests() {
  group('EpiScanResult.withFailure', () {
    test('keeps the read data and attaches the cause', () {
      const base = EpiScanResult(matchedCodes: [], rawText: 'x');
      final r = base.withFailure(CardScanFailure.offline);
      expect(r.failure, CardScanFailure.offline);
      expect(r.rawText, 'x');
      expect(r.anyMatched, isFalse);
    });
  });

  group('CardScanFailureStrings without a visit number', () {
    test('visitDataMissing degrades to the unreadable message', () {
      expect(
        CardScanFailureStrings.forFailure(CardScanFailure.visitDataMissing),
        CardScanFailureStrings.forFailure(CardScanFailure.unreadable),
      );
    });
  });
}
