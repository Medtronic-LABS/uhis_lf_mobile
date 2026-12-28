/// A failed assessment-history download must not count as a success: the
/// cursor would advance past rows that were never fetched.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/auth/auth_repository.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/assessment_dao.dart';
import 'package:uhis_next/core/db/follow_up_dao.dart';
import 'package:uhis_next/core/db/immunisation_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/core/db/patient_dao.dart';
import 'package:uhis_next/core/db/patient_programmes_dao.dart';
import 'package:uhis_next/core/db/sync_meta_dao.dart';
import 'package:uhis_next/core/sync/offline_sync_service.dart';

class _FakeAuthRepository extends AuthRepository {
  _FakeAuthRepository(super.api);

  @override
  Future<int?> userId() async => 1;

  @override
  Future<String> deviceId() async => 'test-device';
}

class _Reply implements HttpClientAdapter {
  _Reply(this.status);

  final int status;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromBytes(
    utf8.encode(jsonEncode({'entityList': <Object>[]})),
    status,
    headers: {
      'content-type': ['application/json; charset=utf-8'],
    },
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(
      await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppDatabase.schemaVersion,
          onCreate: AppDatabase.createSchema,
        ),
      ),
    );
  });

  tearDown(() => db.close());

  Future<int?> syncHistory(int status) async {
    final api = await ApiClient.create();
    api.dio.httpClientAdapter = _Reply(status);
    return OfflineSyncService(
      api: api,
      auth: _FakeAuthRepository(api),
      db: db,
      patients: PatientDao(db),
      members: MemberDao(db),
      programmes: PatientProgrammesDao(db),
      followUps: FollowUpDao(db),
      immunisations: ImmunisationDao(db),
      assessments: AssessmentDao(db),
      syncMeta: SyncMetaDao(db),
    ).syncAssessmentHistoryForTest([1]);
  }

  test('a failed download is reported as failed', () async {
    expect(await syncHistory(400), isNull);
  });

  test('an empty download is a success', () async {
    expect(await syncHistory(200), 0);
  });
}
