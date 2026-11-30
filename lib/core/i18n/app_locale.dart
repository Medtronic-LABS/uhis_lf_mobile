/// Global, context-free current-language flag — the localization seam
/// `app_strings.dart`'s own doc comment describes ("swap each `static const
/// String` for a locale lookup... without touching a single widget"). Set by
/// `LocaleProvider` on a language change; read directly by `*Strings` getters
/// with no `BuildContext` needed, so call sites never change.
library;

enum AppLanguage { english, bangla }

abstract final class AppLocale {
  AppLocale._();

  /// Default Bangla for first launch / before storage loads (BD SK primary).
  static AppLanguage current = AppLanguage.bangla;

  static bool get isBangla => current == AppLanguage.bangla;

  /// Runs [body] with [language] as the current language, then restores it.
  ///
  /// Synchronous only: [body] must not `await`, or other code would see the
  /// override. Lets content that is always one language (the Bangla WhatsApp
  /// message) reuse the normal string getters and digit localisation.
  static T runAs<T>(AppLanguage language, T Function() body) {
    final previous = current;
    current = language;
    try {
      return body();
    } finally {
      current = previous;
    }
  }

  /// `bn` / `en` for the current language.
  static String get code => current.code;
}

extension AppLanguageCode on AppLanguage {
  /// `bn` / `en`, the wire and storage code for this language.
  String get code => this == AppLanguage.bangla ? 'bn' : 'en';
}
