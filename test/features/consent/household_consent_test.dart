import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/auth/auth_repository.dart';
import 'package:uhis_next/core/auth/household_consent.dart';
import 'package:uhis_next/core/auth/user_hierarchy_service.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/features/consent/consent_screen.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_entry_sheet.dart';

/// LEAP-302: the household Terms and Conditions, as Spice shows them
/// before every Add Household path (`ConsentFormActivity`).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HouseholdConsent', () {
    test('reads consentForm; anything else is none', () {
      final c = HouseholdConsent.fromJson({
        'household': '<p>EN</p>',
        'householdCulture': '<p>BN</p>',
        'HIV': '<p>other form</p>',
      });
      expect(c.english, '<p>EN</p>');
      expect(c.bangla, '<p>BN</p>');
      expect(HouseholdConsent.fromJson(null).english, isNull);
      expect(HouseholdConsent.fromJson('x').bangla, isNull);
      expect(HouseholdConsent.fromJson({'household': '  '}).english, isNull);
    });

    test('formats as Spice: quotes, contenteditable, user name', () {
      expect(
        HouseholdConsent.format(
          r'<p class=\"a\" contenteditable="true">'
          'Hi ##LOGGEDIN_USER_NAME##</p>',
          'Laila K',
        ),
        '<p class="a" >Hi Laila K</p>',
      );
    });

    test('escapes the user name so it cannot change the markup', () {
      expect(
        HouseholdConsent.format('<p>Hi ##LOGGEDIN_USER_NAME##</p>', 'A<b>&"'),
        '<p>Hi A&lt;b&gt;&amp;&quot;</p>',
      );
    });

    test('picks the language, falling back to the other one', () {
      const both = HouseholdConsent(english: 'EN', bangla: 'BN');
      expect(both.htmlFor(bangla: false, userName: ''), 'EN');
      expect(both.htmlFor(bangla: true, userName: ''), 'BN');
      const enOnly = HouseholdConsent(english: 'EN');
      expect(enOnly.htmlFor(bangla: true, userName: ''), 'EN');
      const bnOnly = HouseholdConsent(bangla: 'BN');
      expect(bnOnly.htmlFor(bangla: false, userName: ''), 'BN');
      expect(HouseholdConsent.none.htmlFor(bangla: false, userName: ''),
          isNull);
    });
  });

  group('consent gate', () {
    late UserHierarchyService hierarchy;

    setUp(() async {
      // Nothing loaded: the page shows the built-in text.
      hierarchy = UserHierarchyService(await ApiClient.create(), _NoAuth());
    });

    Future<GoRouter> pump(WidgetTester tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: Text('home')),
          ),
          GoRoute(
            path: householdConsentRoute,
            builder: (_, _) => const ConsentScreen(),
          ),
          GoRoute(
            path: '/target',
            builder: (_, _) => const Scaffold(body: Text('create form')),
          ),
        ],
      );
      await tester.pumpWidget(
        ChangeNotifierProvider<UserHierarchyService>.value(
          value: hierarchy,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      return router;
    }

    testWidgets('Accept opens the form', (tester) async {
      final router = await pump(tester);
      var acceptedBeforeForm = false;
      final done = openAfterHouseholdConsent(
        router,
        '/target',
        // The sheet closes here; the form must not be open yet.
        onAccepted: () =>
            acceptedBeforeForm = find.text('create form').evaluate().isEmpty,
      );
      await tester.pumpAndSettle();

      expect(find.text(ConsentStrings.termsTitle), findsOneWidget);
      expect(find.text(ConsentStrings.introText), findsOneWidget);
      // Accept only: no checkbox, no Decline.
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text(ConsentStrings.declineButton), findsNothing);

      await tester.tap(find.text(ConsentStrings.acceptTerms));
      await tester.pumpAndSettle();
      await done;
      expect(acceptedBeforeForm, isTrue);
      expect(find.text('create form'), findsOneWidget);
    });

    testWidgets('leaving without accepting opens nothing', (tester) async {
      final router = await pump(tester);
      var accepted = false;
      final done = openAfterHouseholdConsent(
        router,
        '/target',
        onAccepted: () => accepted = true,
      );
      await tester.pumpAndSettle();

      router.pop();
      await tester.pumpAndSettle();
      await done;
      expect(find.text('home'), findsOneWidget);
      expect(find.text('create form'), findsNothing);
      // The sheet is not closed, so its NID scan is kept.
      expect(accepted, isFalse);
    });
  });

  group('Terms page with the server text', () {
    final initialLanguage = AppLocale.current;
    tearDown(() => AppLocale.current = initialLanguage);

    Future<void> pump(WidgetTester tester, AppLanguage language) async {
      AppLocale.current = language;
      final hierarchy = _LoadedHierarchy(
        await ApiClient.create(),
        _NoAuth(),
        consent: const HouseholdConsent(
          english: '<p>Hello ##LOGGEDIN_USER_NAME##, EN terms</p>',
          bangla: '<p>BN terms for ##LOGGEDIN_USER_NAME##</p>',
        ),
        profile: const SkProfile(id: '1', name: 'Laila K'),
      );
      await tester.pumpWidget(
        ChangeNotifierProvider<UserHierarchyService>.value(
          value: hierarchy,
          child: const MaterialApp(home: ConsentScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder text(String s) => find.textContaining(s, findRichText: true);

    testWidgets('English: server text with the SK name', (tester) async {
      await pump(tester, AppLanguage.english);
      expect(text('Hello Laila K, EN terms'), findsOneWidget);
      expect(text('BN terms'), findsNothing);
      expect(find.text(ConsentStrings.introText), findsNothing);
    });

    testWidgets('Bangla: the Bangla server text', (tester) async {
      await pump(tester, AppLanguage.bangla);
      expect(text('BN terms for Laila K'), findsOneWidget);
      expect(text('EN terms'), findsNothing);
    });
  });
}

/// A hierarchy with the consent text and SK profile already loaded.
class _LoadedHierarchy extends UserHierarchyService {
  _LoadedHierarchy(
    super.api,
    super.auth, {
    required this.consent,
    required this.profile,
  });

  final HouseholdConsent consent;
  final SkProfile profile;

  @override
  HouseholdConsent get householdConsent => consent;

  @override
  SkProfile? get skProfile => profile;
}

class _NoAuth implements AuthRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}
