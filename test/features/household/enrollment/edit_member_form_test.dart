import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/household_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/core/db/patient_dao.dart';
import 'package:uhis_next/features/household/enrollment/add_household_member_screen.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_controller.dart';
import 'package:uhis_next/features/visit/forms/form_config.dart';

/// Member edit: the add-member form opened on a saved member.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await FormConfig.loadAndCache(rootBundle);
  });

  testWidgets('opens filled in, with gender and date of birth locked',
      (tester) async {
    late Database raw;
    late AppDatabase db;
    late String id;
    await tester.runAsync(() async {
      raw = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppDatabase.schemaVersion,
          onCreate: AppDatabase.createSchema,
          singleInstance: false,
        ),
      );
      db = AppDatabase.forTesting(raw);
      id = await MemberDao(db).insertLocal(const HouseholdMemberEntity(
        id: '0',
        fhirId: 'm-1',
        householdId: '1',
        name: 'Rahima Begum',
        gender: 'female',
        dob: '1995-03-02',
        phone: '01711111111',
        phoneNumberCategory: 'personal',
        idType: 'brn',
        nationalId: '20195512345678901',
        maritalStatus: 'married',
        disability: 'absent',
        qrCode: 'QR-1',
      ));
    });
    addTearDown(() => tester.runAsync(raw.close));
    // Tall enough that the list builds every question.
    tester.view.physicalSize = const Size(1080, 9000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<MemberDao>.value(value: MemberDao(db)),
        Provider<HouseholdDao>.value(value: HouseholdDao(db)),
        Provider<PatientDao>.value(value: PatientDao(db)),
        ChangeNotifierProvider(create: (_) => EnrollmentController()),
      ],
      child: MaterialApp(
        home: AddHouseholdMemberScreen(
          editMemberId: id,
          existingHouseholdId: '1',
        ),
      ),
    ));
    // The member loads from the database after the first frame.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }

    expect(find.text(MemberEditStrings.title), findsOneWidget);
    expect(find.text(MemberEditStrings.saveCta), findsOneWidget);
    expect(find.text('Rahima Begum'), findsOneWidget);
    expect(find.text('01711111111'), findsOneWidget);
    expect(find.text('20195512345678901'), findsOneWidget);
    expect(find.text('02-03-1995'), findsOneWidget);
    // The saved QR shows as linked; no NID scan button on edit.
    expect(find.text(EnrollmentStrings.memberQrLinked), findsOneWidget);
    // As in Spice, a linked card can be replaced but not removed.
    expect(find.byKey(const Key('memberQrScanNew')), findsOneWidget);
    expect(find.text(EnrollmentStrings.memberQrRescan), findsNothing);
    expect(find.text(CommonStrings.remove), findsNothing);
    expect(find.text(EnrollmentStrings.nidScanButtonLabel), findsNothing);
    expect(find.text(MemberEditStrings.lockedHint), findsOneWidget);

    final gender = find.ancestor(
      of: find.byKey(const ValueKey('add-member-gender')),
      matching: find.byType(IgnorePointer),
    );
    expect(
      tester.widgetList<IgnorePointer>(gender).any((w) => w.ignoring),
      isTrue,
    );
  });
}
