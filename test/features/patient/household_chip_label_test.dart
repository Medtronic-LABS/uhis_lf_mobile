import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/patient/patient_context_screen.dart';

/// LEAP-311: the member profile's household chip.
void main() {
  test("with a head: \"{head}'s Family\"", () {
    expect(
      householdChipLabel(
        householdId: '12',
        headName: ' Rahim ',
        householdName: 'Rahim Household',
      ),
      PatientContextStrings.householdFamily('Rahim'),
    );
  });

  test("no head: the household's name, else HH {id}", () {
    expect(
      householdChipLabel(
        householdId: '12',
        headName: null,
        householdName: 'Rahim Household',
      ),
      'Rahim Household',
    );
    expect(
      householdChipLabel(householdId: '12', headName: '', householdName: ''),
      PatientContextStrings.householdFallback('12'),
    );
  });

  test('no household (an external member): no chip', () {
    expect(
      householdChipLabel(
        householdId: null,
        headName: 'Rahim',
        householdName: 'Rahim Household',
      ),
      isNull,
    );
    expect(
      householdChipLabel(householdId: ' ', headName: null, householdName: null),
      isNull,
    );
  });
}
