import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/auth/user_hierarchy_service.dart';
import 'package:uhis_next/features/household/enrollment/create_household_screen.dart';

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
}
