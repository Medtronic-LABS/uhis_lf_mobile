import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/household_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';

/// Adding a member must update the household on the server too, as Spice's
/// HouseholdMemberRepository does (updateHeadCountIfUnderCounted /
/// updateDisabilityPersonsCountIfUnderCounted).
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database raw;
  late HouseholdDao households;
  late MemberDao members;

  setUp(() async {
    raw = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
        singleInstance: false,
      ),
    );
    final db = AppDatabase.forTesting(raw);
    households = HouseholdDao(db);
    members = MemberDao(db);
  });

  tearDown(() => raw.close());

  Future<void> addMember(String hhId, {String disability = 'absent'}) =>
      members.insertLocal(
        HouseholdMemberEntity(
          id: '0',
          name: 'M',
          householdId: hhId,
          villageId: '5',
          disability: disability,
        ),
      );

  /// A household already on the server with [count] people, all present.
  Future<String> syncedHousehold({
    int count = 1,
    int disabled = 0,
    String status = 'Success',
  }) async {
    final hhId = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        fhirId: 'fhir-${DateTime.now().microsecondsSinceEpoch}',
        householdNo: 'HH1',
        villageId: '5',
        memberCount: count,
        disabilityPersonsCount: disabled,
        syncStatus: status,
      ),
    );
    for (var i = 0; i < count; i++) {
      await addMember(hhId, disability: i < disabled ? 'present' : 'absent');
    }
    return hhId;
  }

  test('adding a member raises noOfPeople and queues the household', () async {
    final hhId = await syncedHousehold();
    final txnBefore = (await households.getById(hhId))!.txnId;

    await addMember(hhId);
    final changed = await households.queueUndercountedHouseholds(
      householdId: hhId,
    );

    final hh = (await households.getById(hhId))!;
    expect(changed, greaterThan(0));
    expect(hh.memberCount, 2);
    expect(hh.syncStatus, 'NotSynced');
    expect(hh.txnId, isNot(txnBefore), reason: 'an edit needs a new txnId');
  });

  test('a member with a disability raises disabilityPersonsCount', () async {
    final hhId = await syncedHousehold();

    await addMember(hhId, disability: 'present');
    await households.queueUndercountedHouseholds(householdId: hhId);

    final hh = (await households.getById(hhId))!;
    expect(hh.memberCount, 2);
    expect(hh.disabilityPersonsCount, 1);
  });

  test('nothing is queued when the count already covers the members', () async {
    // Server says 3 people; only 2 are on this phone.
    final hhId = await syncedHousehold(count: 2);
    await raw.update(
      AppDatabase.tableHouseholds,
      {'member_count': 3},
      where: 'id = ?',
      whereArgs: [int.parse(hhId)],
    );
    await households.updateSyncStatus([hhId], 'Success');

    final changed = await households.queueUndercountedHouseholds(
      householdId: hhId,
    );

    final hh = (await households.getById(hhId))!;
    expect(changed, 0);
    expect(hh.memberCount, 3, reason: 'counts never go down');
    expect(hh.syncStatus, 'Success');
  });

  test(
    'a household mid-push keeps InProgress but gets the new count',
    () async {
      final hhId = await syncedHousehold(status: 'InProgress');

      await addMember(hhId);
      await households.queueUndercountedHouseholds(householdId: hhId);

      final hh = (await households.getById(hhId))!;
      expect(hh.memberCount, 2);
      expect(hh.syncStatus, 'InProgress');
    },
  );

  test('only the named household is touched', () async {
    final target = await syncedHousehold();
    final other = await syncedHousehold();
    await addMember(target);
    await addMember(other);

    await households.queueUndercountedHouseholds(householdId: target);

    expect((await households.getById(target))!.syncStatus, 'NotSynced');
    expect((await households.getById(other))!.syncStatus, 'Success');
    expect((await households.getById(other))!.memberCount, 1);
  });

  test('the after-pull sweep corrects every undercounted household', () async {
    // Two households the server holds with too low a count (e.g. a member
    // added before this fix never sent the household update).
    final a = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        householdNo: 'A',
        villageId: '5',
        memberCount: 1,
        syncStatus: 'Success',
      ),
    );
    final b = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        householdNo: 'B',
        villageId: '5',
        memberCount: 2,
        syncStatus: 'Success',
      ),
    );
    await addMember(a);
    await addMember(a);
    await addMember(b);
    await addMember(b);

    expect(await households.queueUndercountedHouseholds(), 1);

    final ha = (await households.getById(a))!;
    final hb = (await households.getById(b))!;
    expect(ha.memberCount, 2);
    expect(ha.syncStatus, 'NotSynced');
    expect(hb.syncStatus, 'Success', reason: 'its count already covers 2');
  });

  test('a pull that leaves out the SS keeps the stored SS', () async {
    // PR #806 review: blanking it here made the next push send the SK's id.
    final hhId = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        fhirId: 'fhir-ss',
        householdNo: 'HH1',
        villageId: '5',
        shasthyaShebikaId: '77',
        syncStatus: 'Success',
      ),
    );
    await households.upsertManyFromBE([
      HouseholdEntity(
        id: '0',
        fhirId: 'fhir-ss',
        householdNo: 'HH1',
        villageId: '5',
      ),
    ]);
    expect((await households.getById(hhId))?.shasthyaShebikaId, '77');
  });
}
