import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/household/enrollment/widgets/member_qr_field.dart';

/// LEAP-306 — the "Scan QR Code" field on the member form.
void main() {
  Future<void> pump(
    WidgetTester tester, {
    String? errorText,
    bool scanning = false,
    bool mandatory = false,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MemberQrField(
          qrCode: null,
          errorText: errorText,
          scanning: scanning,
          mandatory: mandatory,
          onScan: () {},
          onRemove: () {},
        ),
      ),
    ),
  );

  testWidgets('empty: shows the scan button and the optional hint', (
    tester,
  ) async {
    await pump(tester);
    expect(find.byKey(const Key('memberQrScanButton')), findsOneWidget);
    expect(find.text(EnrollmentStrings.memberQrHint), findsOneWidget);
  });

  testWidgets('mandatory (form config): no "Optional" hint', (tester) async {
    await pump(tester, mandatory: true);
    expect(find.byKey(const Key('memberQrScanButton')), findsOneWidget);
    expect(find.text(EnrollmentStrings.memberQrHint), findsNothing);
  });

  testWidgets('mandatory: the required error shows under the field', (
    tester,
  ) async {
    await pump(
      tester,
      mandatory: true,
      errorText: EnrollmentStrings.memberQrRequiredError,
    );
    expect(find.text(EnrollmentStrings.memberQrRequiredError), findsOneWidget);
  });

  testWidgets('tapping scan asks the screen to scan', (tester) async {
    var scans = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MemberQrField(
            qrCode: null,
            onScan: () => scans++,
            onRemove: () {},
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('memberQrScanButton')));
    expect(scans, 1);
  });

  testWidgets(
    'linked: shows linked state with Rescan and Remove, not the code',
    (tester) async {
      var removes = 0;
      var scans = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MemberQrField(
              qrCode: 'QR-123',
              onScan: () => scans++,
              onRemove: () => removes++,
            ),
          ),
        ),
      );
      // As in UHIS: the scanned value is never displayed.
      expect(find.text('QR-123'), findsNothing);
      expect(find.text(EnrollmentStrings.memberQrLinked), findsOneWidget);
      expect(find.byKey(const Key('memberQrScanButton')), findsNothing);

      await tester.tap(find.text(CommonStrings.remove));
      await tester.tap(find.text(EnrollmentStrings.memberQrRescan));
      expect(removes, 1);
      expect(scans, 1);
    },
  );

  testWidgets('a taken code shows the error instead of the hint', (
    tester,
  ) async {
    await pump(tester, errorText: EnrollmentStrings.memberQrAlreadyUsed);
    expect(find.text(EnrollmentStrings.memberQrAlreadyUsed), findsOneWidget);
    expect(find.text(EnrollmentStrings.memberQrHint), findsNothing);
  });

  testWidgets('while scanning the button is disabled', (tester) async {
    await pump(tester, scanning: true);
    final button = tester.widget<ButtonStyleButton>(
      find.byKey(const Key('memberQrScanButton')),
    );
    expect(button.enabled, isFalse);
  });
}
