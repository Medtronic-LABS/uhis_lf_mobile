/// Pumps `VisitFlowScreen` at Step 3 with every provider that step reads,
/// backed by in-memory fakes: no database, no network.
///
/// Shared by the Step 3 widget tests. Pass a [NabaPlanSource] to script the AI
/// call and the offline plan; pass [toggles] to switch Step 3 AI surfaces off.
library;

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:uhis_next/app/locale_provider.dart';
import 'package:uhis_next/core/api/frappe_client.dart';
import 'package:uhis_next/core/auth/user_hierarchy_service.dart';
import 'package:uhis_next/core/db/health_facility_dao.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/core/db/patient_dao.dart';
import 'package:uhis_next/core/db/patient_programmes_dao.dart';
import 'package:uhis_next/core/sync/sync_connectivity_service.dart';
import 'package:uhis_next/core/telemetry/visit_content_dao.dart';
import 'package:uhis_next/core/models/assessment_history_item.dart';
import 'package:uhis_next/core/models/patient.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/core/preferences/ai_feature_toggles_notifier.dart';
import 'package:uhis_next/core/telemetry/telemetry_service.dart';
import 'package:uhis_next/core/telemetry/visit_content_service.dart';
import 'package:uhis_next/features/dashboard/mission_dashboard_repository.dart';
import 'package:uhis_next/features/patient/followup_call_service.dart';
import 'package:uhis_next/features/visit/assessment_repository.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/forms/vitals_trend.dart';
import 'package:uhis_next/features/visit/naba/naba_plan_source.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_gate.dart';
import 'package:uhis_next/features/visit/visit_flow_screen.dart';
import 'package:uhis_next/features/worklist/worklist_repository.dart';

import 'fake_form_deps.dart';

/// Scripts the rating gate and counts its calls. Never due by default.
class FakeRatingGate implements CounsellingRatingGate {
  FakeRatingGate({
    Future<bool?> Function()? hadVisitToday,
    Future<bool> Function()? isDue,
  }) : _hadVisitToday = hadVisitToday ?? (() async => false),
       _isDue = isDue ?? (() async => false);

  final Future<bool?> Function() _hadVisitToday;
  final Future<bool> Function() _isDue;
  int hadVisitTodayCalls = 0;
  int isDueCalls = 0;

  @override
  Future<bool?> hadVisitToday(String patientId) {
    hadVisitTodayCalls++;
    return _hadVisitToday();
  }

  @override
  Future<bool> isDue(
    String visitId, {
    required String patientId,
    required bool? hadVisitToday,
  }) {
    isDueCalls++;
    return _isDue();
  }
}

class _FakeMemberDao implements MemberDao {
  _FakeMemberDao(this.household);

  final List<HouseholdMemberEntity> household;

  @override
  Future<HouseholdMemberEntity?> getByPatientId(String patientId) async => null;

  @override
  Future<HouseholdMemberEntity?> getById(String id) async => null;

  @override
  Future<HouseholdMemberEntity?> getByFhirId(String fhirId) async => null;

  @override
  Future<List<HouseholdMemberEntity>> getByHouseholdId(String id) async =>
      household;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

class _FakePatientDao implements PatientDao {
  @override
  Future<Patient?> byAnyId(String id) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

class _FakePatientProgrammesDao implements PatientProgrammesDao {
  @override
  Future<Map<String, Set<Programme>>> programmesForMany(
    List<String> patientIds,
  ) async => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

class _FakeHealthFacilityDao implements HealthFacilityDao {
  @override
  Future<List<HealthFacilityRow>> nearestFacilities() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

class _FakeLocalAssessmentDao implements LocalAssessmentDao {
  @override
  Future<List<LocalAssessmentEntity>> getByPatientId(String id) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

/// Counts the Step 3 saves; each one stamps the summary once.
class FakeAssessmentRepository extends ChangeNotifier
    implements AssessmentRepository {
  int saves = 0;

  @override
  Future<int> applyStep3Summary({
    required String encounterId,
    DateTime? nextVisitDate,
    required bool isReferred,
    String? referralFacilityType,
    String? referredSiteId,
    String? otherServicesFacilityType,
  }) async => ++saves;

  @override
  Future<int> syncPendingAssessments({String syncMode = 'ManualSync'}) async =>
      0;

  @override
  Future<List<VisitVitals>> ancVitalsHistory(
    String patientId, {
    String? alsoId,
  }) async => const [];

  @override
  Future<List<AssessmentHistoryItem>> visitHistory(
    String patientId, {
    String? alsoId,
    Iterable<String>? extraIds,
    String? excludeEncounterId,
    DateTime? excludeVisitsOn,
  }) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

class _FakeUserHierarchyService extends ChangeNotifier
    implements UserHierarchyService {
  @override
  ShukheeControls get shukheeControls => ShukheeControls.defaults;

  @override
  Future<void> refreshShukheeControls() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

// What Save & Go Home reads besides the assessments. Calls left unfaked are
// ones the save treats as non-blocking.
class _FakeFollowUps extends Fake implements FollowUpCallService {}

class _FakeWorklist extends Fake implements WorklistRepository {}

class _FakeMissionDashboard extends Fake
    implements MissionDashboardRepository {}

class _FakeSync extends Fake implements SyncConnectivityService {
  @override
  void syncIfSessionReady({bool includeWarmPull = true}) {}
}

class _FixedToggles extends AiFeatureTogglesNotifier {
  _FixedToggles(this._fixed) : super(const FlutterSecureStorage());

  final AiFeatureToggles _fixed;

  @override
  AiFeatureToggles get toggles => _fixed;
}

/// A [NabaPlanSource] that never reaches the network and finds no offline
/// plan: Step 3 falls back to the rule-based plan.
NabaPlanSource offlineOnlyRuleBased() => NabaPlanSource(
  online: (_) async => throw const FrappeException(
    FrappeErrorKind.network,
    'no network in widget tests',
  ),
  offline: (_) async => null,
  offlineEnabled: false,
  serverOfflineEnabled: () async => false,
);

/// Pumps [VisitFlowScreen] at Step 3 and settles. Returns the router.
Future<GoRouter> pumpVisitFlowAtStep3(
  WidgetTester tester, {
  NabaPlanSource? planSource,
  AiFeatureToggles? toggles,
  String visitId = 'v1',
  String patientId = 'p1',
  String? patientName = 'Test Patient',
  int? gestationalWeeks,
  Set<Programme> confirmedProgrammes = const {},
  List<NabaReferralAssessment> nabaReferralAssessments = const [],
  CounsellingRatingGate? ratingGate,
  VisitContentDao? visitContentDao,
  VisitContentService? visitContentService,
  FakeAssessmentRepository? assessments,
  String? householdId,
  List<HouseholdMemberEntity> householdMembers = const [],
}) async {
  final router = GoRouter(
    initialLocation: '/flow',
    routes: [
      GoRoute(
        path: '/flow',
        builder: (_, _) => VisitFlowScreen(
          visitId: visitId,
          patientId: patientId,
          patientName: patientName,
          householdId: householdId,
          gestationalWeeks: gestationalWeeks,
          debugConfirmedProgrammes: confirmedProgrammes,
          debugNabaReferralAssessments: nabaReferralAssessments,
          debugInitialStep: 2,
        ),
      ),
      GoRoute(path: '/home', builder: (_, _) => const Text('home-route')),
      GoRoute(
        path: '/patients/:id',
        builder: (_, _) => const Text('patient-route'),
      ),
    ],
  );
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<NabaPlanSource>.value(
          value: planSource ?? offlineOnlyRuleBased(),
        ),
        ChangeNotifierProvider<AiFeatureTogglesNotifier>.value(
          value: _FixedToggles(toggles ?? AiFeatureToggles.defaults()),
        ),
        Provider<TelemetryService>.value(value: CapturingTelemetryService()),
        ChangeNotifierProvider<AssessmentRepository>.value(
          value: assessments ?? FakeAssessmentRepository(),
        ),
        Provider<FollowUpCallService>.value(value: _FakeFollowUps()),
        Provider<WorklistRepository>.value(value: _FakeWorklist()),
        Provider<MissionDashboardRepository>.value(
          value: _FakeMissionDashboard(),
        ),
        Provider<SyncConnectivityService>.value(value: _FakeSync()),
        Provider<LocalAssessmentDao>.value(value: _FakeLocalAssessmentDao()),
        Provider<MemberDao>.value(value: _FakeMemberDao(householdMembers)),
        Provider<CounsellingRatingGate>.value(
          value: ratingGate ?? FakeRatingGate(),
        ),
        if (visitContentService != null)
          Provider<VisitContentService>.value(value: visitContentService),
        if (visitContentDao != null)
          Provider<VisitContentDao>.value(value: visitContentDao),
        Provider<PatientDao>.value(value: _FakePatientDao()),
        Provider<PatientProgrammesDao>.value(
          value: _FakePatientProgrammesDao(),
        ),
        Provider<HealthFacilityDao>.value(value: _FakeHealthFacilityDao()),
        ChangeNotifierProvider<UserHierarchyService>.value(
          value: _FakeUserHierarchyService(),
        ),
        ChangeNotifierProvider<LocaleProvider>(create: (_) => LocaleProvider()),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  // Step 3 runs a looping loading animation, so pumpAndSettle never settles;
  // advance a fixed number of frames instead.
  await settleStep3(tester);
  return router;
}

/// Advances time in small steps so futures complete and the screen rebuilds.
Future<void> settleStep3(WidgetTester tester, {int frames = 30}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
