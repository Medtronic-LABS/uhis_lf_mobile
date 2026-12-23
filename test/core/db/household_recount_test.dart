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
  /// [registeredOnDevice] false = pulled, or registered by an older build.
  Future<String> syncedHousehold({
    int count = 1,
    int disabled = 0,
    String status = 'Success',
    bool registeredOnDevice = true,
  }) async {
    final hhId = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        fhirId: 'fhir-${DateTime.now().microsecondsSinceEpoch}',
        registeredOnDevice: registeredOnDevice,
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

  test(
    'a pulled household gets the count locally but is never re-sent',
    () async {
      // The server's household update blanks every field it is not sent, and
      // a pulled row lacks type / occupation / income / createdAt.
      final hhId = await syncedHousehold(registeredOnDevice: false);

      await addMember(hhId, disability: 'present');
      await households.queueUndercountedHouseholds(householdId: hhId);

      final hh = (await households.getById(hhId))!;
      expect(hh.memberCount, 2);
      expect(hh.disabilityPersonsCount, 1);
      expect(hh.syncStatus, 'Success', reason: 'not queued for push');
    },
  );

  test(
    'the sweep queues only unpushed and phone-registered households',
    () async {
      final pulled = await syncedHousehold(registeredOnDevice: false);
      final mine = await syncedHousehold();
      final unpushed = await households.insertLocal(
        HouseholdEntity(
          id: '0',
          fhirId: '',
          householdNo: 'U',
          villageId: '5',
          memberCount: 0,
          syncStatus: 'NetworkError',
        ),
      );
      for (final id in [pulled, mine, unpushed]) {
        await addMember(id);
      }

      await households.queueUndercountedHouseholds();

      expect((await households.getById(pulled))!.syncStatus, 'Success');
      expect((await households.getById(mine))!.syncStatus, 'NotSynced');
      expect((await households.getById(unpushed))!.syncStatus, 'NotSynced');
    },
  );

  test('a NULL disability count (pre-v62 row) is not an under-count', () async {
    final hhId = await syncedHousehold(disabled: 1);
    await raw.update(
      AppDatabase.tableHouseholds,
      {'disability_persons_count': null},
      where: 'id = ?',
      whereArgs: [int.parse(hhId)],
    );

    expect(await households.queueUndercountedHouseholds(), 0);
    expect((await households.getById(hhId))!.syncStatus, 'Success');
  });

  test(
    'a pull keeps the registered flag and the registration fields',
    () async {
      final hhId = await households.insertLocal(
        HouseholdEntity(
          id: '0',
          fhirId: 'fhir-reg',
          householdNo: 'HH1',
          villageId: '5',
          householdType: 'rural',
          householdHeadOccupation: 'farmer',
          otherOccupation: 'x',
          monthlyIncomeRange: 'r2',
          monthlyIncome: 5000,
          disabilityPersonsCount: 1,
          registeredOnDevice: true,
          syncStatus: 'Success',
        ),
      );
      await households.upsertManyFromBE([
        HouseholdEntity(
          id: '0',
          fhirId: 'fhir-reg',
          householdNo: 'HH1',
          villageId: '5',
        ),
      ]);

      final hh = (await households.getById(hhId))!;
      expect(hh.registeredOnDevice, isTrue);
      expect(hh.householdType, 'rural');
      expect(hh.householdHeadOccupation, 'farmer');
      expect(hh.otherOccupation, 'x');
      expect(hh.monthlyIncomeRange, 'r2');
      expect(hh.monthlyIncome, 5000);
      expect(hh.disabilityPersonsCount, 1);
    },
  );

  test('a household first seen in a pull is not marked registered', () async {
    await households.upsertManyFromBE([
      HouseholdEntity(
        id: '0',
        fhirId: 'fhir-new',
        householdNo: 'HH9',
        villageId: '5',
        registeredOnDevice: true,
      ),
    ]);
    final row = (await raw.query(
      AppDatabase.tableHouseholds,
      where: 'fhir_id = ?',
      whereArgs: ['fhir-new'],
    )).single;
    expect(row['registered_on_device'], 0);
  });

  test(
    'upgrading to v63 adds the column and leaves old rows unregistered',
    () async {
      final db = await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await db.execute(
        'CREATE TABLE ${AppDatabase.tableHouseholds} '
        '(id INTEGER PRIMARY KEY, fhir_id TEXT)',
      );
      await db.insert(AppDatabase.tableHouseholds, {'id': 1, 'fhir_id': 'f'});
      // Every database this old has it, and v66 alters it.
      await db.execute(
        'CREATE TABLE ${AppDatabase.tableVisitContentTelemetry} '
        '(id TEXT PRIMARY KEY)',
      );

      await AppDatabase.onUpgrade(db, 62, AppDatabase.schemaVersion);

      final row = (await db.query(AppDatabase.tableHouseholds)).single;
      expect(row['registered_on_device'], 0);
      await db.close();
    },
  );
}
