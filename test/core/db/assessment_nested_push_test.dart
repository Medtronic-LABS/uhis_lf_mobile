import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';

/// LEAP-288 — a member's unsynced assessments go inside that member's push
/// (Spice OfflineSyncRepository.formatMemberForPnc), so the server stamps
/// them with the patientId it generates when it saves the member.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database raw;
  late LocalAssessmentDao assessments;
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
    assessments = LocalAssessmentDao(db);
    members = MemberDao(db);
  });

  tearDown(() => raw.close());

  /// A member saved on the device; [fhirId] is set once the server has it.
  Future<String> member({String? fhirId}) async {
    final id = await members.insertLocal(
      const HouseholdMemberEntity(
        id: '0',
        name: 'Rina',
        gender: 'female',
        villageId: '5',
        isActive: true,
        syncStatus: 'NotSynced',
      ),
    );
    if (fhirId != null) {
      await raw.update(
        AppDatabase.tableMembers,
        {'fhir_id': fhirId},
        where: 'id = ?',
        whereArgs: [int.parse(id)],
      );
    }
    return id;
  }

  Future<void> anc(String id, String memberLocalId) => assessments.insert(
        LocalAssessmentEntity(
          id: id,
          householdMemberLocalId: int.parse(memberLocalId),
          assessmentType: 'ANC',
          assessmentDetails: jsonEncode({'anc': {}}),
          createdAt: DateTime.utc(2026, 12, 1),
        ),
      );

  test('a new member in the push: her assessment nests, not held', () async {
    final m = await member();
    await anc('a1', m);

    final queue = await assessments.getUnsyncedForPush(nestUnderMembers: {m});

    expect(queue.nested[m]?.map((e) => e.id), ['a1']);
    expect(queue.ready, isEmpty);
    expect(queue.blocked, isEmpty);
  });

  test('a new member not in the push: still held, as before', () async {
    final m = await member();
    await anc('a1', m);

    final queue = await assessments.getUnsyncedForPush();

    expect(queue.blocked.map((e) => e.id), ['a1']);
    expect(queue.nested, isEmpty);
  });

  test('only the pushed member nests; others stay top-level', () async {
    final pushed = await member(fhirId: 'M-1');
    final other = await member(fhirId: 'M-2');
    await anc('a1', pushed);
    await anc('a2', other);

    final queue =
        await assessments.getUnsyncedForPush(nestUnderMembers: {pushed});

    expect(queue.nested.keys, [pushed]);
    expect(queue.nested[pushed]?.single.memberId, 'M-1');
    expect(queue.ready.map((e) => e.id), ['a2']);
  });
}
