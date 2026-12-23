import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/auth/auth_repository.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/db/member_assessment_history_dao.dart';
import 'package:uhis_next/core/db/member_assessment_history_writer.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/features/visit/assessment_repository.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_gate.dart';

class _FakeApi extends Fake implements ApiClient {}

class _FakeAuth extends Fake implements AuthRepository {}

/// The gate reads what the real save path writes, not a hand-built row.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase app;
  late MemberDao members;
  late AssessmentRepository assessments;
  late CounsellingRatingGate gate;

  Future<String?> skId() async => 'sk-fhir-test';

  setUp(() async {
    app = AppDatabase.forTesting(
      await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppDatabase.schemaVersion,
          onCreate: AppDatabase.createSchema,
          singleInstance: false,
        ),
      ),
    );
    members = MemberDao(app);
    final history = MemberAssessmentHistoryDao(app);
    assessments = AssessmentRepository(
      dao: LocalAssessmentDao(app),
      api: _FakeApi(),
      auth: _FakeAuth(),
      memberDao: members,
      assessmentHistoryWriter: MemberAssessmentHistoryWriter(
        mah: history,
        members: members,
        appDb: app,
        currentUserFhirId: skId,
      ),
    );
    gate = CounsellingRatingGate(
      history: history,
      userFhirId: skId,
      everyNth: 1,
      captureEnabled: true,
    );
  });

  tearDown(() => app.db.close());

  for (final (name, fhirId) in <(String, String?)>[
    ('an offline-registered member', null),
    ('a synced member', 'member-fhir-test'),
  ]) {
    test('a visit saved for $name is due', () async {
      final localId = await members.insertLocal(
        HouseholdMemberEntity(id: '', fhirId: fhirId, syncStatus: 'NotSynced'),
      );
      const visitId = 'visit-test-1';

      final hadVisitToday = await gate.hadVisitToday(localId);
      await assessments.saveAssessment(
        assessmentType: 'NCD',
        assessmentDetails: const {},
        householdMemberLocalId: int.parse(localId),
        patientId: localId,
        encounterId: visitId,
        // Fixed coordinates, so the save does not ask the device for GPS.
        latitude: 1,
        longitude: 1,
      );

      expect(hadVisitToday, isFalse);
      expect(
        await gate.isDue(
          visitId,
          patientId: localId,
          hadVisitToday: hadVisitToday,
        ),
        isTrue,
      );
    });
  }
}
