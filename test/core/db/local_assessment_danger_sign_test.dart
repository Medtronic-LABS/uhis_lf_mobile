import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';

/// Worklist danger-sign flag (Band 1): "None" is not a danger sign.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late AppDatabase appDb;
  late LocalAssessmentDao dao;

  setUp(() async {
    final raw = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
      ),
    );
    appDb = AppDatabase.forTesting(raw);
    dao = LocalAssessmentDao(appDb);
  });

  tearDown(() => appDb.close());

  Future<bool?> hasDangerSign(Map<String, dynamic> signs) async {
    await appDb.db.insert(LocalAssessmentDao.tableName, {
      'id': 'a1',
      'household_member_local_id': 1,
      'patient_id': 'p1',
      'assessment_type': 'ANC',
      'assessment_details': jsonEncode({
        'medicalHistoryPhysicalExamination': {'systolic': 110},
        'dangerSignsRiskIdentification': signs,
      }),
      'is_referred': 0,
      'latitude': 0.0,
      'longitude': 0.0,
      'sync_status': 'pending',
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
    final vitals = await dao.latestClinicalVitalsForMany(['p1']);
    return vitals['p1']?.hasDangerSign;
  }

  test('"None" (code) is not a danger sign', () async {
    expect(
      await hasDangerSign({
        'dangerSignsExperienced28To40': ['none'],
      }),
      isFalse,
    );
  });

  test('"None" (option id) is not a danger sign', () async {
    expect(
      await hasDangerSign({
        'dangerSignsExperienced12': ['6'],
      }),
      isFalse,
    );
  });

  test('a real sign is', () async {
    expect(
      await hasDangerSign({
        'dangerSignsExperienced28To40': ['fits'],
      }),
      isTrue,
    );
  });

  test('"Other" still counts on the worklist', () async {
    expect(
      await hasDangerSign({
        'dangerSignsExperienced13To27': ['other'],
      }),
      isTrue,
    );
  });

  test('Spice-style {id, name, value} items: "None" is still skipped',
      () async {
    expect(
      await hasDangerSign({
        'dangerSignsExperienced28To40': [
          {'id': 7, 'name': 'None', 'value': 'none'},
        ],
      }),
      isFalse,
    );
  });
}
