import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/household_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_repository.dart';

/// Answers every request with [entityList] and counts the calls.
class _StatusAdapter implements HttpClientAdapter {
  _StatusAdapter(this.entityList);
  final List<Map<String, Object?>> entityList;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? _,
    Future<void>? __,
  ) async {
    calls++;
    return ResponseBody.fromString(
      jsonEncode({'entityList': entityList}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Spice OfflineSyncRepository.getSyncStatusForOffline: an empty status reply
/// means the server holds no record of the batch (e.g. it dropped every item
/// as an already-ingested txnId), so the rows are reopened for retry instead
/// of being left InProgress.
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

  Future<({String hh, String member})> pushedRows() async {
    final hh = await households.insertLocal(
      HouseholdEntity(
        id: '0',
        householdNo: 'HH1',
        villageId: '5',
        syncStatus: 'InProgress',
      ),
    );
    final member = await members.insertLocal(
      HouseholdMemberEntity(
        id: '0',
        name: 'M',
        householdId: hh,
        villageId: '5',
        isActive: true,
        syncStatus: 'InProgress',
      ),
    );
    return (hh: hh, member: member);
  }

  Future<(EnrollmentRepository, _StatusAdapter)> repoAnswering(
    List<Map<String, Object?>> entityList,
  ) async {
    final api = await ApiClient.create();
    final adapter = _StatusAdapter(entityList);
    api.dio.httpClientAdapter = adapter;
    return (EnrollmentRepository(api), adapter);
  }

  test('a batch the server has no record of is reopened at once', () async {
    final rows = await pushedRows();
    final (repo, adapter) = await repoAnswering(const []);

    await repo.pollAndApplyFhirIds(
      requestId: 'r1',
      deviceId: 'd',
      userId: 1,
      householdDao: households,
      memberDao: members,
      householdIds: [rows.hh],
      memberIds: [rows.member],
      delayBetween: Duration.zero,
    );

    expect(adapter.calls, 1, reason: 'waiting cannot change the answer');
    expect((await households.getById(rows.hh))!.syncStatus, 'NetworkError');
    expect((await members.getById(rows.member))!.syncStatus, 'NetworkError');
    expect(
      (await households.getUnsynced()).map((h) => h.id),
      [rows.hh],
      reason: 'back in the Offline Sync queue',
    );
  });

  test('reopening keeps the txnId so the resend is deduped', () async {
    final rows = await pushedRows();
    final before = (await households.getById(rows.hh))!.txnId;
    final (repo, _) = await repoAnswering(const []);

    await repo.pollAndApplyFhirIds(
      requestId: 'r1',
      deviceId: 'd',
      userId: 1,
      householdDao: households,
      householdIds: [rows.hh],
      delayBetween: Duration.zero,
    );

    expect((await households.getById(rows.hh))!.txnId, before);
  });

  test('a batch the server knows is still stamped as before', () async {
    final rows = await pushedRows();
    final (repo, _) = await repoAnswering([
      {
        'type': 'Household',
        'status': 'Success',
        'referenceId': rows.hh,
        'fhirId': '900',
      },
    ]);

    await repo.pollAndApplyFhirIds(
      requestId: 'r1',
      deviceId: 'd',
      userId: 1,
      householdDao: households,
      householdIds: [rows.hh],
      delayBetween: Duration.zero,
    );

    final hh = (await households.getById(rows.hh))!;
    expect(hh.syncStatus, 'Success');
    expect(hh.fhirId, '900');
  });
}
