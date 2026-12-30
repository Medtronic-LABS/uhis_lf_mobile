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
  /// question or history turn on its way to the model. Case is ignored for
  /// the full name and the village. A single part of the name is masked too,
  /// so "Is Rahima diabetic?" goes out with the token, but a part in English
  /// letters only when it starts with a capital, so "her BP rose" stays as
  /// typed for a patient called Rose. The phone number, NID and date of birth
  /// are matched by their digits, in English or Bangla digits and with spaces,
  /// dashes or other separators. Longer values go first, so the full name wins
  /// over a part.
  String mask(String text) {
    final swaps = [
      for (final MapEntry(key: field, value: value) in _values.entries)
        ..._swapsFor(field, value),
    ]..sort((a, b) => b.length.compareTo(a.length));
    var out = text;
    for (final swap in swaps) {
      out = out.replaceAllMapped(
        swap.pattern,
        (m) => swap.accepts(m[0]!) ? swap.token : m[0]!,
      );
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

  static List<_Swap> _swapsFor(PiiField field, String value) {
    final token = field.token;
    final digits = _asciiDigits(value);
    final hasNumber = digits.length >= _minNumberDigits;
    final date = field == PiiField.dateOfBirth ? _dateSource(value) : null;
    return [
      _Swap(_wholeWord(RegExp.escape(value)), token, value.length),
      if (field == PiiField.name)
        for (final part in value.split(RegExp(r'\s+')))
          if (part.length >= _minNamePartLength && part != value)
            _Swap(
              _wholeWord(RegExp.escape(part)),
              token,
              part.length,
              capitalisedOnly: true,
            ),
      if (field == PiiField.phone && hasNumber)
        _Swap(_wholeWord(_phoneSource(digits)), token, value.length),
      if (field == PiiField.nationalId && hasNumber)
        _Swap(_wholeWord(_digitsSource(digits)), token, value.length),
      if (date != null) _Swap(_wholeWord(date), token, value.length),
    ];
  }

  /// A phone number or NID with fewer digits than this is matched only as
  /// typed.
  static const int _minNumberDigits = 6;

  /// What may sit between two digits of a typed number: "01234-567890",
  /// "1234 5678 9012".
  static const String _digitSeparator = r'[\s.\-]?';

  /// A Bangladeshi number with or without the country code: a local
  /// "01234567890" also matches "+880 1234 567890", and a stored
  /// "+8801234567890" also matches "01234567890".
  static String _phoneSource(String digits) {
    final local = digits.startsWith('880') ? digits.substring(2) : digits;
    if (!local.startsWith('0')) return _digitsSource(local);
    final countryCode =
        '(?:\\+?\\s?${_digitsSource('88', separator: '')}'
        '$_digitSeparator)?';
    return countryCode + _digitsSource(local);
  }

  /// "1975-01-25" written day first, month first or year first, with "/",
  /// "-", "." or spaces between, with or without leading zeros, in English or
  /// Bangla digits. Null for a date in any other format.
  static String? _dateSource(String value) {
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
    if (match == null) return null;
    final year = _digitsSource(match[1]!, separator: '');
    String twoDigit(String s) =>
        '(?:[0০])?${_digitsSource(int.parse(s).toString(), separator: '')}';
    final month = twoDigit(match[2]!);
    final day = twoDigit(match[3]!);
    const sep = r'\s*[/.\-]\s*|\s+';
    String date(String a, String b, String c) => '$a(?:$sep)$b(?:$sep)$c';
    return '(?:${date(day, month, year)}|${date(month, day, year)}'
        '|${date(year, month, day)})';
  }

  /// [digits] as a pattern that takes each digit in English or Bangla, with
  /// [separator] allowed between digits.
  static String _digitsSource(
    String digits, {
    String separator = _digitSeparator,
  }) => digits
      .split('')
      .map((d) {
        final bangla = String.fromCharCode(_banglaZero + int.parse(d));
        return '[$d$bangla]';
      })
      .join(separator);

  /// The digits of [s], Bangla digits turned into English ones.
  static String _asciiDigits(String s) => s
      .replaceAllMapped(
        RegExp('[০-৯]'),
        (m) => '${m[0]!.codeUnitAt(0) - _banglaZero}',
      )
      .replaceAll(RegExp(r'\D'), '');

  /// "০", the Bangla digit zero; the other Bangla digits follow it.
  static const int _banglaZero = 0x09E6;

  /// Bangla case endings that may follow a name ("রহিমার", "রহিমাকে"), so the
  /// name is still masked; the ending stays after the token.
  static const String _banglaEndings = 'য়ের|দের|এর|ের|কে|য়|র';

  /// [source] where it is not part of a longer word (Bangla letters included)
  /// or of a token already in the text, apart from a Bangla case ending.
  static RegExp _wholeWord(String source) => RegExp(
    r'(?<![\p{L}\p{M}\p{N}_])(?:' +
        source +
        r')(?=(?:' +
        _banglaEndings +
        r')?(?![\p{L}\p{M}\p{N}_]))',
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

/// One value to mask: where it matches, it becomes [token].
class _Swap {
  _Swap(this.pattern, this.token, this.length, {this.capitalisedOnly = false});

  final RegExp pattern;
  final String token;

  /// The real value's length, so longer values are masked first.
  final int length;

  /// Mask only a match that starts with a capital letter, or with a letter
  /// that has no case (Bangla).
  final bool capitalisedOnly;

  bool accepts(String match) {
    if (!capitalisedOnly) return true;
    final first = match.substring(0, 1);
    return first.toUpperCase() == first;
  }
}
