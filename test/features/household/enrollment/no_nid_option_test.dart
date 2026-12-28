import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_entry_sheet.dart';

/// LEAP-301: "No NID? Register manually" is gone from the Add Household
/// sheet (Spice's Add Household offers only Add Household), but the member
/// scanner keeps it: it is how someone without an NID is registered.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // Camera permission denied: the scanners show without a camera.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/permissions/methods'),
      (call) async => switch (call.method) {
        'requestPermissions' => {
            for (final p in (call.arguments as List).cast<int>()) p: 0,
          },
        'checkPermissionStatus' => 0,
        _ => null,
      },
    );
  });

  // Don't leak the mock into later tests in this isolate.
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/permissions/methods'),
      null,
    );
  });

  Future<void> open(WidgetTester tester, void Function(BuildContext) show)
      async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => show(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    // The scan line animates forever: pump frames, never settle.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  final noNid = find.text(EnrollmentStrings.entrySheetRegisterManuallyTitle);

  testWidgets('Add Household sheet has no "No NID?" option', (tester) async {
    await open(tester, showEnrollmentEntrySheet);
    expect(find.text(EnrollmentStrings.entrySheetCreateHouseholdSubtitle),
        findsOneWidget);
    expect(noNid, findsNothing);
  });

  testWidgets('member scanner keeps "No NID?"', (tester) async {
    await open(tester, (context) => showNidScannerForMember(context));
    expect(noNid, findsOneWidget);
  });
}
