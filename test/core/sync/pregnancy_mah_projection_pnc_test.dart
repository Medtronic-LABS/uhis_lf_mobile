import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/member_assessment_history_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/core/db/pregnancy_detail_dao.dart';
import 'package:uhis_next/core/db/pregnancy_episode_dao.dart';
import 'package:uhis_next/core/db/pregnancy_snapshot_dao.dart';
import 'package:uhis_next/core/sync/pregnancy_mah_projection.dart';

/// LEAP-288 — the projection that runs after each PNC save replaced the
/// snapshot without a PNC count, so a woman's second PNC visit was numbered
/// 1 again. Spice sets PregnancyDetail.pncVisitNo = the episode's PNC count.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Database raw;
  late MemberAssessmentHistoryDao mah;
  late MemberDao members;
  late PregnancySnapshotDao snapshots;
  late PregnancyMahProjection projection;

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
    mah = MemberAssessmentHistoryDao(db);
    members = MemberDao(db);
    snapshots = PregnancySnapshotDao(db);
    projection = PregnancyMahProjection(
      pregnancyDetail: PregnancyDetailDao(db, mah, members),
      pregnancyEpisode: PregnancyEpisodeDao(db, snapshots),
      pregnancySnapshot: snapshots,
      members: members,
    );
  });

  tearDown(() => raw.close());

  Future<int> mother() async => int.parse(
        await members.insertLocal(
          const HouseholdMemberEntity(
            id: '0',
            name: 'Rina',
            gender: 'female',
            villageId: '5',
            isActive: true,
            syncStatus: 'Success',
          ),
        ),
      );

  var nextId = 1;
  Future<void> visit(int member, String service, String date) =>
      mah.upsertMany([
        MemberAssessmentHistoryRow(
          memberId: member,
          visitDate: date,
          serviceProvided: service,
          encounterId: 'enc-${nextId++}',
          observationsJson: jsonEncode({
            'pregnancyEpisodeId': 'e1',
            if (service == 'pregnancyOutcome') 'dateOfDelivery': '2026-12-18',
          }),
        ),
      ]);

  test('the PNC count the save stored survives the projection', () async {
    final m = await mother();
    await visit(m, 'pregnancyOutcome', '2026-12-18T00:00:00+00:00');
    await visit(m, 'PNC_MOTHER', '2026-12-20T00:00:00+00:00');
    // What the PNC save does before the projection runs.
    await snapshots.setPncVisitNo('$m', 1);

    await projection.rebuildMembersAndProject([m]);

    expect((await snapshots.byPatient('$m'))?.pncVisitNo, 1);
    expect(await snapshots.nextPncVisitNo('$m'), 2);
  });

  test('second PNC visit: the count follows the visits, 2', () async {
    final m = await mother();
    await visit(m, 'pregnancyOutcome', '2026-12-18T00:00:00+00:00');
    await visit(m, 'PNC_MOTHER', '2026-12-20T00:00:00+00:00');
    await visit(m, 'PNC_MOTHER', '2026-12-21T00:00:00+00:00');

    await projection.rebuildMembersAndProject([m]);

    expect(await snapshots.nextPncVisitNo('$m'), 3);
  });
}
