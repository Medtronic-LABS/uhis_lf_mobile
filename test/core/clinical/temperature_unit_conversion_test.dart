import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/clinical/anc_conditions.dart';
import 'package:uhis_next/core/clinical/assessment_thresholds.dart';
import 'package:uhis_next/core/clinical/referral_evaluator.dart';
import 'package:uhis_next/features/visit/models/anc_assessment.dart';

void main() {
  group('fahrenheitToCelsius', () {
    test('converts normal body temperature correctly', () {
      expect(fahrenheitToCelsius(98.6), closeTo(37.0, 0.05));
    });

    test('converts the high-fever reference point correctly', () {
      expect(fahrenheitToCelsius(102.0), closeTo(38.89, 0.01));
    });
  });

  group('AncReferralEvaluator temperature handling', () {
    test(
        'a normal 98.6°F reading, once converted, does NOT trigger a high-fever referral',
        () {
      final result = AncReferralEvaluator.evaluate(
        const AncAssessment(),
        temperatureCelsius: fahrenheitToCelsius(98.6),
      );

      expect(result.isEmergencyReferral, isFalse);
      expect(result.emergencyConditions, isNot(contains('High fever (≥102°F)')));
    });

    test(
        'passing the raw unconverted Fahrenheit value reproduces the bug '
        '(documents why the conversion is required)', () {
      final result = AncReferralEvaluator.evaluate(
        const AncAssessment(),
        temperatureCelsius: 98.6, // raw °F value, not converted — the bug
      );

      expect(result.emergencyConditions, contains('High fever (≥102°F)'));
    });

    test('a genuine high fever (103°F) still triggers emergency referral after conversion', () {
      final result = AncReferralEvaluator.evaluate(
        const AncAssessment(),
        temperatureCelsius: fahrenheitToCelsius(103.0),
      );

      expect(result.emergencyConditions, contains('High fever (≥102°F)'));
    });
  });

  // Spice compares in °F (TEMP_HIGH_FEVER 102.0, TEMP_FEVER_MIN 100.0). A
  // rounded °C cut-off (38.9 / 37.8) missed the exact boundary readings.
  group('fever boundaries match Spice exactly', () {
    String? ancFever(double f) {
      final r = AncReferralEvaluator.evaluate(
        const AncAssessment(),
        temperatureCelsius: fahrenheitToCelsius(f),
      );
      final all = [...r.emergencyConditions, ...r.nonEmergencyConditions];
      return all.where((c) => c.contains('fever')).firstOrNull;
    }

    String? pncFever(double f) {
      final r = PncReferralEvaluator.evaluate(
        temperatureCelsius: fahrenheitToCelsius(f),
      );
      final all = [...r.urgentConditions, ...r.nonUrgentConditions];
      return all.where((c) => c.contains('fever')).firstOrNull;
    }

    test('ANC', () {
      expect(ancFever(102.0), AncConditions.highFever);
      expect(ancFever(101.9), AncConditions.mildFever);
      expect(ancFever(100.0), AncConditions.mildFever);
      expect(ancFever(99.9), isNull);
    });

    test('PNC', () {
      expect(pncFever(102.0), contains('High fever'));
      expect(pncFever(100.0), contains('Mild fever'));
      expect(pncFever(99.9), isNull);
    });
  });
}
