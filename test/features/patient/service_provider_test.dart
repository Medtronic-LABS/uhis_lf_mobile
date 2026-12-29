import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/patient/service_provider.dart';

/// LEAP-329: who performed a visit, as Spice
/// AssessmentUtil.formatServiceProviderDisplay.
void main() {
  group('serviceProviderLabel', () {
    test('name and role → "Name (role)"', () {
      expect(
        serviceProviderLabel({
          'serviceProvidedByName': 'Rahima Akter',
          'serviceProvidedByRole': 'Shastiya Kormi',
        }),
        'Rahima Akter (SK)',
      );
    });

    test('only one of them → that one; neither → null', () {
      expect(serviceProviderLabel({'serviceProvidedByName': 'Rahima'}),
          'Rahima');
      expect(
        serviceProviderLabel({'serviceProvidedByRole': 'Field Organizer'}),
        'FO',
      );
      expect(serviceProviderLabel({'serviceProvidedByName': ' '}), isNull);
    });

    test('reads a stored server payload under raw', () {
      final payload = {
        'serviceProvidedByName': 'Karim',
        'serviceProvidedByRole': 'Program Organizer',
      };
      expect(serviceProviderLabel({'raw': jsonEncode(payload)}),
          'Karim (PO)');
      expect(serviceProviderLabel({'raw': payload}), 'Karim (PO)');
      expect(serviceProviderLabel({'raw': 'not json'}), isNull);
    });
  });

  test('SK, PO and FO are shortened; other roles stay as sent', () {
    expect(serviceProviderRoleLabel('SHASTIYA_KORMI'), 'SK');
    expect(serviceProviderRoleLabel('PO'), 'PO');
    expect(serviceProviderRoleLabel('FIELD_ORGANIZER'), 'FO');
    expect(serviceProviderRoleLabel('Nurse'), 'Nurse');
    expect(serviceProviderRoleLabel(''), isNull);
  });
}
