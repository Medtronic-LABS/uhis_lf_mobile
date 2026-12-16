import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/household_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_option_ids.dart';
import 'package:uhis_next/features/household/enrollment/household_wire_builder.dart';
import 'package:uhis_next/features/visit/forms/form_config.dart';

/// Offline-sync idempotency key (Spice UHIS-2034 `txnId`).
///
/// offline-service drops any item whose txnId it has already ingested
/// (OfflineSyncServiceImpl.filterItemsByTxnId), so a retry must keep its id
/// and every real edit must get a new one.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  final uuidV4 = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  late Database raw;
  late HouseholdDao households;
  late MemberDao members;
  late HouseholdWireBuilder builder;

  setUpAll(() async {
    final config = await FormConfig.load(rootBundle);
    builder = HouseholdWireBuilder(EnrollmentOptionIds(config.fields));
  });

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

  Future<String?> memberTxn(String id) async =>
      (await members.getById(id))!.txnId;
  Future<String?> householdTxn(String id) async =>
      (await households.getById(id))!.txnId;

  Future<String> newMember({String name = 'Rina'}) => members.insertLocal(
    HouseholdMemberEntity(
      id: '0',
      name: name,
      gender: 'female',
      villageId: '5',
      isActive: true,
      syncStatus: 'NotSynced',
    ),
  );

  test('a new row gets a UUID v4 txnId, saved before any push', () async {
    final hhId = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        householdNo: 'HH1',
        villageId: '5',
        syncStatus: 'NotSynced',
      ),
    );
    final mId = await newMember();

    expect(await householdTxn(hhId), matches(uuidV4));
    expect(await memberTxn(mId), matches(uuidV4));
    expect(await householdTxn(hhId), isNot(await memberTxn(mId)));
  });

  test(
    'retries keep the txnId: status flips, server-id stamp, reference id',
    () async {
      final mId = await newMember();
      await members.setReferenceId(mId);
      final original = await memberTxn(mId);

      await members.updateSyncStatus([mId], 'InProgress');
      await members.updateSyncStatus([mId], 'NetworkError');
      await members.updateSyncStatus([mId], 'NotSynced');
      await members.resetStuckInProgress();
      await members.updateFhirId(
        localId: mId,
        fhirId: '9101',
        syncStatus: 'Success',
      );

      expect(await memberTxn(mId), original);
    },
  );

  test('every real edit rotates the txnId, from any write path', () async {
    final mId = await newMember();
    final ids = {await memberTxn(mId)};

    await members.updateActiveStatus(mId, isActive: false);
    ids.add(await memberTxn(mId));

    await members.updateMemberDeceasedReason(
      mId,
      isActive: false,
      deceasedReason: 'Accident',
    );
    ids.add(await memberTxn(mId));

    // Raw SQL from a path that knows nothing about txnId.
    await raw.update(
      AppDatabase.tableMembers,
      {'phone': '01700000000'},
      where: 'id = ?',
      whereArgs: [int.parse(mId)],
    );
    ids.add(await memberTxn(mId));

    expect(ids, hasLength(4));
    expect(ids.every((id) => id != null && uuidV4.hasMatch(id)), isTrue);
  });

  test('re-saving identical values is not an edit', () async {
    final mId = await newMember();
    final before = await memberTxn(mId);
    final row = (await members.getById(mId))!;

    await raw.update(
      AppDatabase.tableMembers,
      row.toDb(includeId: false),
      where: 'id = ?',
      whereArgs: [int.parse(mId)],
    );

    expect(await memberTxn(mId), before);
  });

  test('household head-count bump rotates the household txnId', () async {
    final hhId = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        householdNo: 'HH1',
        villageId: '5',
        memberCount: 2,
      ),
    );
    final before = await householdTxn(hhId);

    for (final name in ['A', 'B', 'C']) {
      await members.insertLocal(
        HouseholdMemberEntity(
          id: '0',
          name: name,
          householdId: hhId,
          villageId: '5',
        ),
      );
    }
    await households.queueUndercountedHouseholds(householdId: hhId);

    expect(await householdTxn(hhId), isNot(before));
  });

  test('a copied entity never carries another row\'s txnId', () async {
    final first = await newMember(name: 'Rina');
    final copy = (await members.getById(first))!.copyWith(id: '0');
    expect(copy.txnId, isNotNull, reason: 'carried in memory only');

    final second = await members.insertLocal(copy);

    expect(copy.toDb().containsKey('txn_id'), isFalse);
    expect(await memberTxn(second), isNot(await memberTxn(first)));
  });

  test('the payload sends exactly the stored txnId', () async {
    final hhId = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        householdNo: 'HH1',
        villageId: '5',
        syncStatus: 'NotSynced',
      ),
    );
    await households.setReferenceId(hhId);
    final mId = await newMember();
    await members.setReferenceId(mId);

    final wire = builder.householdWithMembers(
      (await households.getById(hhId))!,
      [(await members.getById(mId))!],
      provenance: const {'spiceUserId': 5},
      skUserId: 5,
    );

    expect(wire['txnId'], await householdTxn(hhId));
    final m = (wire['householdMembers'] as List).single as Map;
    expect(m['txnId'], await memberTxn(mId));
  });

  test(
    'v62 upgrade gives queued rows a txnId and leaves synced rows alone',
    () async {
      // Simulate a pre-v62 database: no triggers, no ids yet.
      for (final t in [AppDatabase.tableHouseholds, AppDatabase.tableMembers]) {
        await raw.execute('DROP TRIGGER IF EXISTS trg_${t}_txn_insert');
        await raw.execute('DROP TRIGGER IF EXISTS trg_${t}_txn_edit');
      }
      final pending = await newMember(name: 'Queued');
      final synced = await members.insertLocal(
        HouseholdMemberEntity(
          id: '0',
          name: 'Synced',
          villageId: '5',
          syncStatus: 'Success',
        ),
      );
      expect(await memberTxn(pending), isNull);

      await AppDatabase.onUpgrade(raw, 61, 62);

      expect(await memberTxn(pending), matches(uuidV4));
      expect(await memberTxn(synced), isNull);
      // Triggers are live after the upgrade.
      await members.updateActiveStatus(synced, isActive: false);
      expect(await memberTxn(synced), matches(uuidV4));
    },
  );
}
