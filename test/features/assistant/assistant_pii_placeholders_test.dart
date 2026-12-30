import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/assistant/assistant_pii_placeholders.dart';

/// The patient's name, village, date of birth, phone number and NID must never
/// reach the assistant's LLM: only the tokens go out, and the real values come
/// back only on screen. Fake data.
void main() {
  const name = 'Testa Fakename';
  const village = 'Fakegram';
  const phone = '00000-000000';
  const nid = 'FAKE-NID-0';

  AssistantPiiPlaceholders all() => AssistantPiiPlaceholders(
    name: name,
    village: village,
    dateOfBirth: '1975-01-25T00:00:00+00:00',
    phone: phone,
    nationalId: nid,
  );

  group('contextFields', () {
    test('sends a token for every detail, never the real value', () {
      final fields = all().contextFields;
      expect(fields, {
        'patientName': '{{PATIENT_NAME}}',
        'villageName': '{{PATIENT_VILLAGE}}',
        'dateOfBirth': '{{PATIENT_DOB}}',
        'phone': '{{PATIENT_PHONE}}',
        'nationalId': '{{PATIENT_NID}}',
      });
      for (final real in [name, village, '1975-01-25', phone, nid]) {
        expect(fields.values.join(), isNot(contains(real)));
      }
    });

    test('leaves out a value the patient does not have', () {
      expect(
        AssistantPiiPlaceholders(phone: '  ', nationalId: null).contextFields,
        isEmpty,
      );
      expect(AssistantPiiPlaceholders(phone: phone).contextFields.keys, [
        'phone',
      ]);
    });
  });

  group('mask', () {
    test('swaps the details the SK typed for their tokens', () {
      expect(
        all().mask('Is testa fakename from Fakegram? Her phone is $phone.'),
        'Is {{PATIENT_NAME}} from {{PATIENT_VILLAGE}}? '
        'Her phone is {{PATIENT_PHONE}}.',
      );
    });

    test('masks a single part of the name, but not inside another word', () {
      expect(
        all().mask('Has Testa got diabetes?'),
        'Has {{PATIENT_NAME}} got diabetes?',
      );
      expect(all().mask('Testament'), 'Testament');
    });

    test('works on Bangla text', () {
      final pii = AssistantPiiPlaceholders(name: 'রহিমা বেগম');
      expect(pii.mask('রহিমা বেগম কেমন আছেন?'), '{{PATIENT_NAME}} কেমন আছেন?');
      expect(pii.mask('রহিমার রক্তচাপ কত?'), '{{PATIENT_NAME}}র রক্তচাপ কত?');
      expect(pii.mask('রহিমা বেগমের ফোন'), '{{PATIENT_NAME}}ের ফোন');
    });

    test('leaves text without the details unchanged', () {
      expect(all().mask('What was the last BP?'), 'What was the last BP?');
    });

    test(
      'masks a part of the name in English letters only when capitalised',
      () {
        final pii = AssistantPiiPlaceholders(name: 'Rose Fakename');
        expect(pii.mask('Her BP rose to 160'), 'Her BP rose to 160');
        expect(pii.mask('Is Rose diabetic?'), 'Is {{PATIENT_NAME}} diabetic?');
        expect(pii.mask('is rose fakename ok?'), 'is {{PATIENT_NAME}} ok?');
      },
    );

    test('never masks inside a token already in the text', () {
      final pii = AssistantPiiPlaceholders(name: 'Patient Name');
      expect(pii.mask('Is Patient Name ok?'), 'Is {{PATIENT_NAME}} ok?');
      expect(pii.mask('{{PATIENT_NAME}}'), '{{PATIENT_NAME}}');
    });

    group('numbers in other spellings', () {
      final pii = AssistantPiiPlaceholders(
        phone: '01234567890',
        nationalId: '123456789012',
        dateOfBirth: '1975-01-25',
      );

      for (final typed in [
        '01234567890',
        '01234-567890',
        '01234 567 890',
        '+8801234567890',
        '+880 1234 567890',
        '8801234567890',
        '০১২৩৪৫৬৭৮৯০',
      ]) {
        test('phone typed as "$typed"', () {
          expect(pii.mask('Call $typed now'), 'Call {{PATIENT_PHONE}} now');
        });
      }

      test('a phone stored with the country code matches the local form', () {
        final withCode = AssistantPiiPlaceholders(phone: '+8801234567890');
        expect(withCode.mask('Call 01234567890'), 'Call {{PATIENT_PHONE}}');
      });

      for (final typed in ['123456789012', '1234 5678 9012', '১২৩৪৫৬৭৮৯০১২']) {
        test('NID typed as "$typed"', () {
          expect(pii.mask('NID $typed?'), 'NID {{PATIENT_NID}}?');
        });
      }

      for (final typed in [
        '1975-01-25',
        '25/01/1975',
        '25-1-1975',
        '25.01.1975',
        '25 01 1975',
        '01/25/1975',
        '1975/01/25',
        '২৫/০১/১৯৭৫',
      ]) {
        test('date of birth typed as "$typed"', () {
          expect(pii.mask('Born $typed.'), 'Born {{PATIENT_DOB}}.');
        });
      }

      test('leaves other numbers alone', () {
        for (final other in [
          '01234567891',
          '123456789013',
          '26/01/1975',
          '1975-01-2',
          'BP 125/80',
        ]) {
          expect(pii.mask('See $other'), 'See $other');
        }
      });
    });
  });

  group('reveal', () {
    test('puts the real values back into the answer', () {
      expect(
        all().reveal(
          '{{PATIENT_NAME}} of {{PATIENT_VILLAGE}}, born '
          '{{PATIENT_DOB}}. Call {{PATIENT_PHONE}}. NID: {{PATIENT_NID}}.',
        ),
        '$name of $village, born 1975-01-25. Call $phone. NID: $nid.',
      );
    });

    test('also replaces a token written with spaces inside the braces', () {
      expect(all().reveal('ফোন: {{ PATIENT_PHONE }}'), 'ফোন: $phone');
    });

    test('a token for a missing value reads as not recorded', () {
      expect(
        AssistantPiiPlaceholders().reveal('NID: {{PATIENT_NID}}'),
        'NID: ${PatientAiStrings.notRecorded}',
      );
    });

    test('leaves text without tokens unchanged', () {
      expect(all().reveal('BP 131/90'), 'BP 131/90');
    });
  });
}
