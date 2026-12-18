import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/household/enrollment/household_wire_builder.dart';

void main() {
  group('HouseholdWireBuilder.wireDateOfBirth', () {
    test('keeps ISO date with UTC midnight', () {
      expect(
        HouseholdWireBuilder.wireDateOfBirth('1990-05-15'),
        '1990-05-15T00:00:00+00:00',
      );
    });

    test('parses DD/MM/YYYY (UI hint format) so wire is never empty', () {
      expect(
        HouseholdWireBuilder.wireDateOfBirth('15/05/1990'),
        '1990-05-15T00:00:00+00:00',
      );
    });

    test('derives from age when DOB empty', () {
      final year = DateTime.now().toUtc().year - 40;
      expect(
        HouseholdWireBuilder.wireDateOfBirth('', age: 40),
        '${year.toString().padLeft(4, '0')}-01-01T00:00:00+00:00',
      );
    });

    test('never returns empty (Android non-null String contract)', () {
      final wired = HouseholdWireBuilder.wireDateOfBirth('');
      expect(wired, isNotEmpty);
      expect(wired, contains('T'));
    });
  });
}
