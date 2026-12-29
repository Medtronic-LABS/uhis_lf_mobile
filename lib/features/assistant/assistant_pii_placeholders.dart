/// Keeps the patient's phone number and NID away from the assistant's LLM.
///
/// The app sends [phoneToken] and [nidToken] in `patientContext` in place of
/// the real values; the backend (spice_next_ai `assistant.py`
/// `PII_PLACEHOLDERS`) keeps those keys only when they hold exactly the token,
/// and its prompt tells the model to copy the token into the answer. [reveal]
/// swaps the real values back in, on this device, only for display. The chat
/// text the sheet stores, the history sent back with the next question, the
/// payload logs and the gated content stream all keep the tokens.
library;

import '../../core/constants/app_strings.dart';

class AssistantPiiPlaceholders {
  AssistantPiiPlaceholders({String? phone, String? nationalId})
      : _phone = _nonEmpty(phone),
        _nationalId = _nonEmpty(nationalId);

  /// Must match the backend's `PII_PLACEHOLDERS`.
  static const String phoneToken = '{{PATIENT_PHONE}}';
  static const String nidToken = '{{PATIENT_NID}}';

  /// Also catches the token with spaces inside the braces.
  static final RegExp _phonePattern = RegExp(r'\{\{\s*PATIENT_PHONE\s*\}\}');
  static final RegExp _nidPattern = RegExp(r'\{\{\s*PATIENT_NID\s*\}\}');

  final String? _phone;
  final String? _nationalId;

  /// The `patientContext` entries to send: a token only for a value the
  /// patient has, so a missing one reads to the model as "not recorded".
  Map<String, String> get contextFields => {
        if (_phone != null) 'phone': phoneToken,
        if (_nationalId != null) 'nationalId': nidToken,
      };

  /// [text] with each token replaced by the real value, for display only.
  /// A token for a value the patient doesn't have reads as "not recorded".
  String reveal(String text) => text
      .replaceAll(_phonePattern, _phone ?? PatientAiStrings.notRecorded)
      .replaceAll(_nidPattern, _nationalId ?? PatientAiStrings.notRecorded);

  static String? _nonEmpty(String? s) {
    final trimmed = s?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}
