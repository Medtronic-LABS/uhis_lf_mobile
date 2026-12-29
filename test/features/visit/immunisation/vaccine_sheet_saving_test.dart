/// The vaccine sheets must stay open while a dose is being saved: the save can
/// wait on a location fix, and Step 3 must not read storage before it lands.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/db/assessment_dao.dart';
import 'package:uhis_next/core/db/immunisation_dao.dart';
import 'package:uhis_next/core/db/patient_dao.dart';
import 'package:uhis_next/core/models/patient.dart';
import 'package:uhis_next/core/telemetry/telemetry_service.dart';
import 'package:uhis_next/core/theme/app_theme.dart';
import 'package:uhis_next/core/widgets/busy_sheet_guard.dart';
import 'package:uhis_next/features/patient/member_detail_repository.dart';
import 'package:uhis_next/features/visit/assessment_repository.dart';
import 'package:uhis_next/features/visit/immunisation/epi_card_scanner.dart';
import 'package:uhis_next/features/visit/immunisation/epi_scan_review_sheet.dart';
import 'package:uhis_next/features/visit/immunisation/epi_schedule_engine.dart';
import 'package:uhis_next/features/visit/immunisation/immunisation_repository.dart';
import 'package:uhis_next/features/visit/immunisation/immunisation_timeline_screen.dart';

class _FakeImmunisationDao implements ImmunisationDao {
  @override
  Future<Map<String, List<ImmunisationRow>>> forMany(List<String> ids) async =>
      const {};

  @override
  Future<void> upsertMany(List<ImmunisationRow> rows) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Holds every save open until the test completes or fails it.
class _SlowAssessmentRepository implements AssessmentRepository {
  final save = Completer<String>();

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #saveAssessment) return save.future;
    if (invocation.memberName == #syncPendingAssessments) {
      return Future<int>.value(0);
    }
    return super.noSuchMethod(invocation);
  }
}

class _FakePatientDao implements PatientDao {
  @override
  Future<Patient?> byAnyId(String id) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Offline: the screen falls back to the bundled schedule.
class _FakeImmunisationRepository implements ImmunisationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('offline');
}

class _FakeMemberDetailRepository implements MemberDetailRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('history not available in this test');
}

class _FakeAssessmentDao implements AssessmentDao {
  @override
  Future<Map<String, List<AssessmentRow>>> forMany(List<String> ids) async =>
      const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTelemetry implements TelemetryService {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #recordEpiVaccinationUpdate) {
      return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}

Widget _app(AssessmentRepository assessmentRepo, Widget home) => MultiProvider(
  providers: [
    Provider<ImmunisationDao>(create: (_) => _FakeImmunisationDao()),
    Provider<AssessmentRepository>.value(value: assessmentRepo),
    Provider<PatientDao>(create: (_) => _FakePatientDao()),
    Provider<ImmunisationRepository>(
      create: (_) => _FakeImmunisationRepository(),
    ),
    Provider<MemberDetailRepository>(
      create: (_) => _FakeMemberDetailRepository(),
    ),
    Provider<AssessmentDao>(create: (_) => _FakeAssessmentDao()),
    Provider<TelemetryService>(create: (_) => _FakeTelemetry()),
  ],
  child: MaterialApp(theme: buildAppTheme(), home: home),
);

/// The due-now dot and the saving spinner animate forever, so `pumpAndSettle`
/// cannot be used.
Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _openUpdateSheet(
  WidgetTester tester,
  AssessmentRepository repo,
) async {
  final dob = DateTime.now().subtract(const Duration(days: 60));
  await tester.pumpWidget(
    _app(
      repo,
      ImmunisationTimelineScreen(
        patientId: 'test-patient',
        patientName: 'Test Child',
        dob: dob.toIso8601String(),
        showChildAssessment: false,
      ),
    ),
  );
  // The schedule comes from a bundled asset, which loads in real time.
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 200)),
  );
  await _pumpFrames(tester);
  await tester.tap(find.text(EpiStrings.updateStatusCta).first);
  await _pumpFrames(tester);
}

Future<void> _openReviewSheet(
  WidgetTester tester,
  AssessmentRepository repo,
) async {
  final today = DateTime.now();
  final milestone = VaccineMilestone(
    label: '6 Weeks',
    scheduledDate: today,
    offsetType: 'week',
    offsetValue: 6,
    vaccines: [
      VaccineEntry(
        code: 'TEST-1',
        display: 'Test dose',
        category: 'test',
        description: '',
        route: '',
        cardGroup: 1,
        scheduledDate: today,
        status: VaccineStatus.dueNow,
      ),
    ],
  );
  await tester.pumpWidget(
    _app(
      repo,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showBusyGuardedSheet<bool>(
              context: context,
              builder: (_) => EpiScanReviewSheet(
                milestones: [milestone],
                scanResult: EpiScanResult(
                  matchedCodes: const ['TEST-1'],
                  extractedDate: today,
                  rawText: '',
                ),
                patient: null,
                patientId: 'test-patient',
                patientName: 'Test Child',
                ageLabel: '',
                onSaved: () {},
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await _pumpFrames(tester);
}

String _slashDate(DateTime date) =>
    '${date.day.toString().padLeft(2, '0')}/'
    '${date.month.toString().padLeft(2, '0')}/${date.year}';

/// Runs a button's action without a pointer, as a second finger would while a
/// picker or menu is already on its way up.
void _press(WidgetTester tester, String label) => tester
    .widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    )
    .onPressed!();

/// Switches the update sheet to its referral flow and picks a facility.
Future<void> _fillReferral(WidgetTester tester) async {
  await tester.tap(find.text(EpiStrings.referCta));
  await _pumpFrames(tester);
  await tester.enterText(find.byType(TextField), 'test reason');
  await tester.tap(find.byType(DropdownButtonFormField<String>));
  await _pumpFrames(tester);
  await tester.tap(find.text(_facilityName).last);
  await _pumpFrames(tester);
}

final _facilityName = EpiStrings.referralFacilityLabelOf(
  referralFacilityOptions.first,
);

class _Sheet {
  const _Sheet(
    this.name,
    this.open,
    this.saveLabel,
    this.title,
    this.dateField,
  );
  final String name;
  final Future<void> Function(WidgetTester, AssessmentRepository) open;
  final String saveLabel;
  final Finder Function() title;
  final Finder Function() dateField;
}

final _sheets = [
  _Sheet(
    'update status sheet',
    _openUpdateSheet,
    EpiStrings.markCompleted,
    () => find.text(EpiStrings.dateAdministered.toUpperCase()),
    () => find.byIcon(Icons.calendar_today_outlined),
  ),
  _Sheet(
    'scan review sheet',
    _openReviewSheet,
    EpiStrings.scanReviewUpdateCta(1),
    () => find.text(EpiStrings.scanReviewTitle),
    () => find.text(_slashDate(DateTime.now())),
  ),
];

final _dismissals = <String, Future<void> Function(WidgetTester, Finder)>{
  'swipe from the top edge': (tester, title) {
    final sheet = tester.getRect(find.byType(BottomSheet));
    return tester.flingFrom(
      Offset(sheet.center.dx, sheet.top + 20),
      const Offset(0, 600),
      2000,
    );
  },
  'swipe down': (tester, title) =>
      tester.fling(title, const Offset(0, 600), 2000),
  'barrier tap': (tester, title) => tester.tapAt(const Offset(10, 10)),
  'system back': (tester, title) => tester.binding.handlePopRoute(),
  'close button': (tester, title) =>
      tester.tap(find.byIcon(Icons.close_rounded)),
};

void main() {
  // The repository fake is Listenable; these tests never listen to it.
  Provider.debugCheckInvalidValueType = null;
  // A schedule load cached in one test's fake-async zone never completes in
  // the next one.
  setUp(rootBundle.clear);

  for (final sheet in _sheets) {
    group(sheet.name, () {
      Future<_SlowAssessmentRepository> open(WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 2000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final repo = _SlowAssessmentRepository();
        await sheet.open(tester, repo);
        expect(sheet.title(), findsOneWidget);
        return repo;
      }

      Future<void> startSave(WidgetTester tester) async {
        await tester.tap(find.text(sheet.saveLabel));
        await tester.pump();
      }

      for (final dismissal in _dismissals.entries) {
        testWidgets('${dismissal.key} dismisses before saving', (tester) async {
          await open(tester);

          await dismissal.value(tester, sheet.title());
          await _pumpFrames(tester);

          expect(sheet.title(), findsNothing);
        });

        testWidgets('${dismissal.key} is ignored while saving', (tester) async {
          final repo = await open(tester);
          await startSave(tester);

          await dismissal.value(tester, sheet.title());
          await _pumpFrames(tester);

          expect(sheet.title(), findsOneWidget);
          repo.save.complete('saved');
          await _pumpFrames(tester);
        });

        testWidgets('${dismissal.key} dismisses after a failed save', (
          tester,
        ) async {
          final repo = await open(tester);
          await startSave(tester);
          repo.save.completeError(StateError('save failed'));
          await _pumpFrames(tester);
          expect(sheet.title(), findsOneWidget);

          await dismissal.value(tester, sheet.title());
          await _pumpFrames(tester);

          expect(sheet.title(), findsNothing);
        });
      }

      testWidgets('a date field does nothing while saving', (tester) async {
        final repo = await open(tester);
        await startSave(tester);

        await tester.tap(sheet.dateField(), warnIfMissed: false);
        await _pumpFrames(tester);

        expect(find.byType(DatePickerDialog), findsNothing);
        repo.save.complete('saved');
        await _pumpFrames(tester);
      });

      testWidgets('closes under a date picker that is already open', (
        tester,
      ) async {
        final repo = await open(tester);
        await tester.tap(sheet.dateField());
        await _pumpFrames(tester);
        _press(tester, sheet.saveLabel);
        await tester.pump();

        repo.save.complete('saved');
        await _pumpFrames(tester);

        expect(sheet.title(), findsNothing);
        await tester.tap(find.text('OK'));
        await _pumpFrames(tester);
        expect(find.byType(DatePickerDialog), findsNothing);
      });

      testWidgets('closes itself once the save completes', (tester) async {
        final repo = await open(tester);
        await startSave(tester);

        repo.save.complete('saved');
        await _pumpFrames(tester);

        expect(sheet.title(), findsNothing);
      });
    });
  }

  testWidgets('the update sheet header stays below the status bar with the '
      'keyboard up', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 48);
    addTearDown(tester.view.reset);
    await _openUpdateSheet(tester, _SlowAssessmentRepository());

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _pumpFrames(tester);

    expect(
      tester.getTopLeft(find.byIcon(Icons.close_rounded)).dy,
      greaterThanOrEqualTo(48),
    );
  });

  group('update status sheet inputs', () {
    Future<_SlowAssessmentRepository> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = _SlowAssessmentRepository();
      await _openUpdateSheet(tester, repo);
      return repo;
    }

    testWidgets('a focused text field loses focus on save', (tester) async {
      final repo = await open(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();

      await tester.tap(find.text(EpiStrings.markCompleted));
      await _pumpFrames(tester);

      expect(tester.testTextInput.hasAnyClients, isFalse);
      repo.save.complete('saved');
      await _pumpFrames(tester);
    });

    testWidgets('the facility dropdown does not open while saving', (
      tester,
    ) async {
      final repo = await open(tester);
      await _fillReferral(tester);
      final shown = find.text(_facilityName).evaluate().length;
      await tester.tap(find.text(EpiStrings.confirmReferralCta));
      await tester.pump();

      await tester.tap(
        find.byType(DropdownButtonFormField<String>),
        warnIfMissed: false,
      );
      await _pumpFrames(tester);

      expect(find.text(_facilityName).evaluate().length, shown);
      repo.save.complete('saved');
      await _pumpFrames(tester);
    });

    testWidgets('closes under a facility menu that is already open', (
      tester,
    ) async {
      final repo = await open(tester);
      await _fillReferral(tester);
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await _pumpFrames(tester);
      _press(tester, EpiStrings.confirmReferralCta);
      await tester.pump();

      repo.save.complete('saved');
      await _pumpFrames(tester);

      expect(find.text(EpiStrings.confirmReferralCta), findsNothing);
      expect(find.text(_facilityName), findsNothing);
    });
  });
}
