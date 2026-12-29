/// Keeps the patient's personal details away from the assistant's LLM.
///
/// The app sends a fixed token per [PiiField] in `patientContext` in place of
/// the real value; the backend (spice_next_ai `assistant.py`
/// `PII_PLACEHOLDERS`) keeps those keys only when they hold exactly the token,
/// and its prompt tells the model to copy the token into the answer. [mask]
/// turns any of the real values the SK types back into tokens before a
/// question or the chat history goes out. [reveal] swaps the real values back
/// in, on this device, only for display. The chat text the sheet stores, the
/// payload logs and the gated content stream keep the tokens.
library;

import '../../core/constants/app_strings.dart';

/// A personal detail that reaches the model only as a token. The tokens must
/// match the backend's `PII_PLACEHOLDERS`.
enum PiiField {
  name('patientName', 'PATIENT_NAME'),
  village('villageName', 'PATIENT_VILLAGE'),
  dateOfBirth('dateOfBirth', 'PATIENT_DOB'),
  phone('phone', 'PATIENT_PHONE'),
  nationalId('nationalId', 'PATIENT_NID');

  const PiiField(this.contextKey, this._id);

  /// The `patientContext` key the token is sent under.
  final String contextKey;
  final String _id;

  String get token => '{{$_id}}';

  /// Also catches the token with spaces inside the braces.
  RegExp get _pattern => RegExp(r'\{\{\s*' + _id + r'\s*\}\}');
}

class AssistantPiiPlaceholders {
  AssistantPiiPlaceholders({
    String? name,
    String? village,
    String? dateOfBirth,
    String? phone,
    String? nationalId,
  }) : _values = {
          for (final (field, value) in [
            (PiiField.name, name),
            (PiiField.village, village),
            (PiiField.dateOfBirth, _dateOnly(dateOfBirth)),
            (PiiField.phone, phone),
            (PiiField.nationalId, nationalId),
          ])
            field: ?_nonEmpty(value),
        };

  /// Name parts shorter than this (initials, "Md") are not masked on their own.
  static const int _minNamePartLength = 3;

  final Map<PiiField, String> _values;

  /// The `patientContext` entries to send: a token only for a value the
  /// patient has, so a missing one reads to the model as "not recorded".
  Map<String, String> get contextFields => {
        for (final field in _values.keys) field.contextKey: field.token,
      };

  /// [text] with every real value it contains replaced by its token, for a
  /// question or history turn on its way to the model. Case is ignored, and
  /// each part of the name is masked too, so "Is Rahima diabetic?" goes out
  /// with the token. Longer values go first, so the full name wins over a part.
  String mask(String text) {
    final swaps = <(String, String)>[
      for (final MapEntry(key: field, value: value) in _values.entries) ...[
        (value, field.token),
        if (field == PiiField.name)
          for (final part in value.split(RegExp(r'\s+')))
            if (part.length >= _minNamePartLength) (part, field.token),
      ],
    ]..sort((a, b) => b.$1.length.compareTo(a.$1.length));
    var out = text;
    for (final (value, token) in swaps) {
      out = out.replaceAll(_wholeWord(value), token);
    }
    return out;
  }

  /// [text] with each token replaced by the real value, for display only.
  /// A token for a value the patient doesn't have reads as "not recorded".
  String reveal(String text) {
    var out = text;
    for (final field in PiiField.values) {
      out = out.replaceAll(
        field._pattern,
        _values[field] ?? PatientAiStrings.notRecorded,
      );
    }
    return out;
  }

  /// Bangla case endings that may follow a name ("রহিমার", "রহিমাকে"), so the
  /// name is still masked; the ending stays after the token.
  static const String _banglaEndings = 'য়ের|দের|এর|ের|কে|য়|র';

  /// [value] where it is not part of a longer word (Bangla letters included),
  /// apart from a Bangla case ending.
  static RegExp _wholeWord(String value) => RegExp(
        r'(?<![\p{L}\p{M}\p{N}])' +
            RegExp.escape(value) +
            r'(?=(?:' +
            _banglaEndings +
            r')?(?![\p{L}\p{M}\p{N}]))',
        caseSensitive: false,
        unicode: true,
      );

  /// "1975-01-25T00:00:00+00:00" → "1975-01-25"; anything else as given.
  static String? _dateOnly(String? s) {
    final match = RegExp(r'^\s*(\d{4}-\d{2}-\d{2})T').firstMatch(s ?? '');
    return match?.group(1) ?? s;
  }

  static String? _nonEmpty(String? s) {
    final trimmed = s?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}
