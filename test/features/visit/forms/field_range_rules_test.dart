import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/forms/field_range_rules.dart';

void main() {
  group('FieldRangeRules gestationMonthAtAbortion (1–5)', () {
    const id = 'gestationMonthAtAbortion';

    test('0 and 6 are out of range', () {
      expect(FieldRangeRules.outOfRange(id, '0'), isTrue);
      expect(FieldRangeRules.outOfRange(id, 6), isTrue);
    });

    test('1 to 5 are accepted', () {
      for (final v in ['1', '3', 5]) {
        expect(FieldRangeRules.outOfRange(id, v), isFalse, reason: '$v');
      }
    });

    test('empty is left to the mandatory check', () {
      expect(FieldRangeRules.outOfRange(id, null), isFalse);
      expect(FieldRangeRules.outOfRange(id, '  '), isFalse);
    });

    test('a field with no range is never flagged', () {
      expect(FieldRangeRules.outOfRange('hemoglobin', '99'), isFalse);
    });
  });
}
