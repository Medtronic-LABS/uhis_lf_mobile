import 'dart:convert' show HtmlEscape;

/// The household Terms and Conditions text from `static-data/user-data`
/// (`consentForm.household` / `consentForm.householdCulture`), as Spice
/// stores it for `ConsentFormActivity`.
///
/// The backend fills it from the admin's region customisation, so the
/// wording can change without an app release.
class HouseholdConsent {
  const HouseholdConsent({this.english, this.bangla});

  static const none = HouseholdConsent();

  /// `consentForm.household`: HTML shown in English.
  final String? english;

  /// `consentForm.householdCulture`: HTML shown in Bangla.
  final String? bangla;

  /// Reads the `consentForm` map of a user-data response (or of the disk
  /// copy, which keeps the same keys). Anything else gives [none].
  factory HouseholdConsent.fromJson(Object? raw) {
    if (raw is! Map) return none;
    String? text(String key) {
      final v = raw[key];
      if (v is! String) return null;
      return v.trim().isEmpty ? null : v;
    }

    return HouseholdConsent(
      english: text('household'),
      bangla: text('householdCulture'),
    );
  }

  Map<String, dynamic> toJson() => {
        if (english != null) 'household': english,
        if (bangla != null) 'householdCulture': bangla,
      };

  /// The page to show, or null when the server sent none.
  ///
  /// Spice `HouseHoldRepository.getConsentForm`: English users get
  /// `household`, everyone else `householdCulture`. Falls back to the
  /// other language rather than show nothing.
  String? htmlFor({required bool bangla, required String userName}) {
    final raw = bangla ? (this.bangla ?? english) : (english ?? this.bangla);
    return raw == null ? null : format(raw, userName);
  }

  /// Spice `CommonUtils.formatConsent` plus `ConsentFormViewModel`'s name
  /// fill: unescape quotes, drop `contenteditable`, and put the signed-in
  /// user's name in place of `##LOGGEDIN_USER_NAME##`. The name is
  /// HTML-escaped so `<`, `>` or `&` in it can't change the markup.
  static String format(String raw, String userName) => raw
      .replaceAll(r'\"', '"')
      .replaceAll('contenteditable="true"', '')
      .replaceAll(
        '##LOGGEDIN_USER_NAME##',
        const HtmlEscape().convert(userName),
      );
}
