import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/features/visit/visit_flow_screen.dart';

/// PR #818 review: the Step 3 referral card localises the child visit
/// reasons the same way as the timeline (referral_narrative).
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTranslations();
  });
  tearDown(() => AppLocale.current = AppLanguage.english);

  test('Bengali: both child formats are fully translated', () {
    AppLocale.current = AppLanguage.bangla;
    expect(
      step3ReferralReasonLabel('Childhood Visit Signs - Childhood Visit  2'),
      '${VisitFlowStrings.reasonChildhoodVisitSigns} - '
      '${VisitFlowStrings.childhoodVisitLabel('2')}',
    );
    expect(
      step3ReferralReasonLabel('Childhood Visit  3'),
      VisitFlowStrings.childhoodVisitLabel('3'),
    );
    expect(
      step3ReferralReasonLabel('Childhood Visit  3'),
      isNot(contains('Childhood')),
    );
  });

  test('English: Spice double space normalised', () {
    AppLocale.current = AppLanguage.english;
    expect(
      step3ReferralReasonLabel('Childhood Visit Signs - Childhood Visit  2'),
      'Childhood Visit Signs - Childhood Visit 2',
    );
  });

  test('ANC and PNC labels unchanged', () {
    AppLocale.current = AppLanguage.bangla;
    expect(
      step3ReferralReasonLabel('ANC Visit 2'),
      VisitFlowStrings.ancVisitLabel('2'),
    );
    expect(
      step3ReferralReasonLabel('PNC Visit 1'),
      VisitFlowStrings.pncVisitLabel('1'),
    );
  });
}
