import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/i18n/app_locale.dart';

void main() {
  final saved = AppLocale.current;
  tearDown(() => AppLocale.current = saved);

  test('runAs overrides the language for the body and restores it', () {
    AppLocale.current = AppLanguage.english;
    final seen = AppLocale.runAs(AppLanguage.bangla, () => AppLocale.isBangla);
    expect(seen, isTrue);
    expect(AppLocale.isBangla, isFalse);
  });

  test('runAs restores the language when the body throws', () {
    AppLocale.current = AppLanguage.english;
    expect(
      () => AppLocale.runAs(AppLanguage.bangla, () => throw StateError('x')),
      throwsStateError,
    );
    expect(AppLocale.current, AppLanguage.english);
  });
}
