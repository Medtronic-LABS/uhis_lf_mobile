import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/auth/auth_repository.dart';
import 'package:uhis_next/core/auth/user_hierarchy_service.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/household/enrollment/create_household_screen.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_controller.dart';
import 'package:uhis_next/features/household/enrollment/household_location.dart';
import 'package:uhis_next/features/household/enrollment/widgets/enrollment_dropdown.dart';

/// LEAP-303: Create Household shows a mandatory Village (no Union), as
/// Spice. Village choices come from the selected SS; the hidden Union is
/// the chosen village's parent.
void main() {
  const v1 = SubVillageRef(id: '11', name: 'Village A', villageId: '1');
  const v2 = SubVillageRef(id: '12', name: 'Village B', villageId: '1');
  const v3 = SubVillageRef(id: '21', name: 'Village C', villageId: '2');
  const all = [v1, v2, v3];
  const unions = [
    VillageRef(id: '1', name: 'Union One'),
    VillageRef(id: '2', name: 'Union Two'),
  ];

  group('householdVillageOptions', () {
    test('no SS chosen → no villages yet', () {
      expect(householdVillageOptions(null, all), isEmpty);
    });

    test("SS with villages → only that SS's villages", () {
      const ss = SsWorker(id: 's1', name: 'SS', subVillages: [v1, v3]);
      expect(householdVillageOptions(ss, all), [v1, v3]);
    });

    test('SS without villages → every village', () {
      const ss = SsWorker(id: 's2', name: 'SS');
      expect(householdVillageOptions(ss, all), all);
    });
  });

  group('householdUnionFor', () {
    test("is the village's parent", () {
      expect(householdUnionFor(v3, unions)?.name, 'Union Two');
    });

    test('null when no village, no parent or unknown parent', () {
      expect(householdUnionFor(null, unions), isNull);
      expect(
        householdUnionFor(const SubVillageRef(id: 'x', name: 'X'), unions),
        isNull,
      );
      expect(
        householdUnionFor(
          const SubVillageRef(id: 'y', name: 'Y', villageId: '9'),
          unions,
        ),
        isNull,
      );
    });
  });

  group('householdLocationFields', () {
    test("sends the village and its parent Union", () {
      final f = householdLocationFields(v3, unions[1]);
      expect(f.villageId, '2');
      expect(f.villageName, 'Union Two');
      expect(f.subVillageId, '21');
      expect(f.subVillageName, 'Village C');
    });

    test("the village's own parent id wins over the Union", () {
      expect(householdLocationFields(v1, unions[1]).villageId, '1');
    });
  });

  // Review on #828: the Village behaviour on the real screen.
  group('Create Household screen', () {
    const ssOne = SsWorker(id: 's1', name: 'SS One', subVillages: [v1, v2]);
    const ssTwo = SsWorker(id: 's2', name: 'SS Two', subVillages: [v3]);

    Future<void> pump(WidgetTester tester) async {
      final hierarchy = _Hierarchy(
        await ApiClient.create(),
        _NoAuth(),
        ss: const [ssOne, ssTwo],
        subs: all,
        unionList: unions,
      );
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<UserHierarchyService>.value(
              value: hierarchy,
            ),
            ChangeNotifierProvider<EnrollmentController>(
              create: (_) => EnrollmentController(),
            ),
          ],
          child: const MaterialApp(home: CreateHouseholdScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    EnrollmentDropdown dropdown(WidgetTester tester, String label) =>
        tester.widget<EnrollmentDropdown>(
          find.byWidgetPredicate(
            (w) => w is EnrollmentDropdown && w.label == label,
          ),
        );
    EnrollmentDropdown ss(WidgetTester t) =>
        dropdown(t, EnrollmentStrings.healthWorkerLabel);
    EnrollmentDropdown village(WidgetTester t) =>
        dropdown(t, EnrollmentStrings.subVillageLabel);

    Future<void> submit(WidgetTester tester) async {
      final button = find.text(EnrollmentStrings.submit);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    testWidgets('submit without a Village shows Required under it',
        (tester) async {
      await pump(tester);
      await submit(tester);
      expect(village(tester).errorText, CommonStrings.required);
    });

    testWidgets('choosing another SS clears the Village', (tester) async {
      await pump(tester);
      ss(tester).onChanged('SS One');
      await tester.pump();
      village(tester).onChanged('Village A');
      await tester.pump();
      expect(village(tester).value, 'Village A');

      ss(tester).onChanged('SS Two');
      await tester.pump();
      // SS Two has one village, so it is picked; Village A is gone.
      expect(village(tester).value, 'Village C');

      ss(tester).onChanged('SS One');
      await tester.pump();
      expect(village(tester).value, isNull);
    });

    testWidgets("an SS's only village is picked with no stale Required",
        (tester) async {
      await pump(tester);
      await submit(tester);
      expect(village(tester).errorText, CommonStrings.required);

      ss(tester).onChanged('SS Two');
      await tester.pump();
      expect(village(tester).value, 'Village C');
      expect(village(tester).errorText, isNull);
    });
  });
}

class _Hierarchy extends UserHierarchyService {
  _Hierarchy(
    super.api,
    super.auth, {
    required this.ss,
    required this.subs,
    required this.unionList,
  });

  final List<SsWorker> ss;
  final List<SubVillageRef> subs;
  final List<VillageRef> unionList;

  @override
  Future<void> prefetch({bool forceRefresh = false}) async {}

  @override
  List<SsWorker>? get ssWorkers => ss;

  /// Villages (`SubVillageRef`).
  @override
  List<SubVillageRef>? get subVillages => subs;

  /// Unions (`VillageRef`).
  @override
  List<VillageRef>? get villages => unionList;
}

class _NoAuth implements AuthRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}
