import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/assistant/assistant_pii_placeholders.dart';

/// The phone number and NID must never reach the assistant's LLM: only the
/// tokens go out, and the real values come back only on screen. Fake data.
void main() {
  const phone = '00000-000000';
  const nid = 'FAKE-NID-0';

  group('contextFields', () {
    test('sends tokens, never the real values', () {
      final fields =
          AssistantPiiPlaceholders(phone: phone, nationalId: nid).contextFields;
      expect(fields, {
        'phone': AssistantPiiPlaceholders.phoneToken,
        'nationalId': AssistantPiiPlaceholders.nidToken,
      });
      expect(fields.values, isNot(contains(phone)));
      expect(fields.values, isNot(contains(nid)));
    });

    test('leaves out a value the patient does not have', () {
      expect(
        AssistantPiiPlaceholders(phone: '  ', nationalId: null).contextFields,
        isEmpty,
      );
      expect(
        AssistantPiiPlaceholders(phone: phone).contextFields.keys,
        ['phone'],
      );
    });
  });

  group('reveal', () {
    final pii = AssistantPiiPlaceholders(phone: phone, nationalId: nid);

    test('puts the real values back into the answer', () {
      expect(
        pii.reveal('Call {{PATIENT_PHONE}}. NID: {{PATIENT_NID}}.'),
        'Call $phone. NID: $nid.',
      );
    });

    test('also replaces a token written with spaces inside the braces', () {
      expect(pii.reveal('ফোন: {{ PATIENT_PHONE }}'), 'ফোন: $phone');
    });

    test('a token for a missing value reads as not recorded', () {
      expect(
        AssistantPiiPlaceholders().reveal('NID: {{PATIENT_NID}}'),
        'NID: ${PatientAiStrings.notRecorded}',
      );
    });

    test('leaves text without tokens unchanged', () {
      expect(pii.reveal('BP 131/90'), 'BP 131/90');
    });
  });
}
