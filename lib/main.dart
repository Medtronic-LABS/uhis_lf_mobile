import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:sqflite_common/sqflite.dart' show databaseFactoryOrNull;
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import 'app/locale_provider.dart';
import 'core/i18n/app_date_format.dart';
import 'core/i18n/app_locale.dart';
import 'app/router.dart';
import 'app/theme.dart';
import 'app/theme_provider.dart';
import 'core/analytics/analytics.dart';
import 'core/api/api_client.dart';
import 'core/api/realtime_asr_service.dart';
import 'core/preferences/ai_feature_toggles_notifier.dart';
import 'core/preferences/scribe_audio_settings_notifier.dart';
import 'core/preferences/scribe_engine_notifier.dart';
import 'core/preferences/vad_tuning_notifier.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'core/api/scribe_api_service.dart';
import 'core/auth/auth_repository.dart';
import 'core/auth/auth_state.dart';
import 'core/auth/biometric_service.dart';
import 'core/constants/app_strings.dart';
import 'features/visit/forms/form_config.dart';
import 'core/db/ai_response_cache_dao.dart';
import 'core/db/guideline_pack_dao.dart';
import 'core/db/app_database.dart';
import 'core/db/assessment_dao.dart';
import 'core/db/encounter_dao.dart';
import 'core/db/follow_up_dao.dart';
import 'core/db/health_facility_dao.dart';
import 'core/db/household_dao.dart';
import 'core/db/immunisation_dao.dart';
import 'features/visit/immunisation/immunisation_repository.dart';
import 'core/db/local_assessment_dao.dart';
import 'core/db/local_dashboard_repository.dart';
import 'core/db/member_assessment_history_dao.dart';
import 'core/db/member_assessment_history_writer.dart';
import 'core/db/spice_dashboard_dao.dart';
import 'core/db/ss_linked_village_dao.dart';
import 'core/db/member_dao.dart';
import 'core/db/service_member_dao.dart';
import 'core/db/patient_dao.dart';
import 'core/db/patient_programmes_dao.dart';
import 'core/db/pregnancy_detail_dao.dart';
import 'core/db/pregnancy_episode_dao.dart';
import 'core/db/pregnancy_snapshot_dao.dart';
import 'core/sync/pregnancy_mah_projection.dart';
import 'core/db/treatment_presence_dao.dart';
import 'core/db/teleconsult_prescription_dao.dart';
import 'core/db/call_log_history_dao.dart';
import 'core/db/referral_dao.dart';
import 'core/db/sync_meta_dao.dart';
import 'core/risk/risk_scoring_service.dart';
import 'core/sla/priority_scorer.dart';
import 'core/sla/sla_evaluator.dart';
import 'core/auth/user_hierarchy_service.dart';
import 'core/telemetry/telemetry_dao.dart';
import 'core/telemetry/telemetry_uploader.dart';
import 'core/telemetry/telemetry_service.dart';
import 'core/telemetry/value_audit_dao.dart';
import 'core/telemetry/value_audit_uploader.dart';
import 'core/telemetry/visit_content_dao.dart';
import 'core/telemetry/visit_content_service.dart';
import 'core/telemetry/visit_content_uploader.dart';
import 'core/telemetry/assistant_content_dao.dart';
import 'core/telemetry/assistant_content_service.dart';
import 'core/telemetry/assistant_content_uploader.dart';
import 'core/sync/offline_sync_service.dart';
import 'app/post_sync_refresher.dart';
import 'core/sync/sync_foreground_controller.dart';
import 'core/sync/sync_foreground_notifier.dart';
import 'core/sync/offline_push_service.dart';
import 'features/dashboard/dashboard_filter_state.dart';
import 'features/dashboard/dashboard_repository.dart';
import 'features/dashboard/mission_dashboard_repository.dart';
import 'features/dashboard/sk_spice_dashboard_repository.dart';
import 'features/lock/lock_barrier.dart';
import 'features/patient/followup_call_service.dart';
import 'features/patient/followup_repository.dart';
import 'features/patient/member_detail_repository.dart';
import 'features/patient/patient_repository.dart';
import 'features/patient/vitals_repository.dart';
import 'features/referral/referral_repository.dart';
import 'features/search/global_search_repository.dart';
import 'features/search/household_search_repository.dart';
import 'features/search/member_search_repository.dart';
import 'features/search/patient_search_repository.dart';
import 'features/household/enrollment/patient_lookup_repository.dart';
import 'features/visit/assessment_repository.dart';
import 'features/visit/encounter_repository.dart';
import 'features/visit/household_repository.dart';
import 'features/visit/observation_repository.dart';
import 'features/visit/briefing/visit_briefing_repository.dart';
import 'features/visit/naba/guideline_visual_repository.dart';
import 'features/visit/naba/guidelines/guideline_pack_remote_source.dart';
import 'features/visit/naba/guidelines/guideline_pack_repository.dart';
import 'features/visit/naba/guidelines/guideline_pack_sync_service.dart';
import 'features/visit/naba/guidelines/guideline_pack_sync_state.dart';
import 'features/visit/naba/naba_plan_source.dart';
import 'features/visit/naba/naba_repository.dart';
import 'features/visit/naba/offline/anc_offline_naba_composer.dart';
import 'features/visit/naba/offline/anc_pointer_selector.dart';
import 'features/visit/naba/offline/danger_sign_labels.dart';
import 'features/visit/naba/offline/offline_naba_service.dart';
import 'core/api/frappe_client.dart';
import 'features/visit/immunisation/epi_date_extraction_repository.dart';
import 'features/visit/anc/anc_visit_extraction_repository.dart';
import 'features/visit/ncd/ncd_visit_extraction_repository.dart';
import 'features/visit/visit_controller.dart';
import 'core/config/app_config.dart';
import 'core/widgets/environment_banner.dart';
import 'core/services/micro_coaching_service.dart';
import 'features/assistant/assistant_repository.dart';
import 'features/worklist/worklist_repository.dart';
import 'core/sync/sync_connectivity_service.dart';
import 'core/sync/call_log_sync_client.dart';
import 'core/sync/call_log_sync_service.dart';
import 'core/sync/shukhee_encounter_attach_service.dart';
import 'core/sync/shukhee_encounter_link_client.dart';
import 'core/version/app_update_controller.dart';
import 'core/version/app_update_flow.dart';
import 'core/version/play_update_client.dart';
import 'core/version/app_version_enforcer.dart';
import 'core/version/app_version_info.dart';
import 'core/version/app_version_service.dart';
import 'features/scribe/audio_sample_sync_service.dart';


Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SemanticsBinding.instance.ensureSemantics();
  // Draw behind status bar and navigation bar — true edge-to-edge.
  // SafeArea / Scaffold remain responsible for inset-aware content layout.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  if (kIsWeb) {
    databaseFactoryOrNull = databaseFactoryFfiWebNoWebWorker;
  }
  // Offline-first: never fetch fonts from the network. Falls back to bundled
  // assets (if declared in pubspec fonts:) then to system fonts.
  GoogleFonts.config.allowRuntimeFetching = false;
  await loadTranslations();
  // Bengali date symbols. Without this every DateFormat falls back to English
  // month names regardless of app language.
  await AppDateFormat.ensureInitialised();
  await FormConfig.loadAndCache(rootBundle);
  await AppVersionInfo.ensureLoaded();
  // Google Analytics (LEAP-152). Never throws; analytics stays off on failure.
  await Analytics.init();
  final api = await ApiClient.create();
  final appVersionService = AppVersionService(api);
  final appUpdateController = AppUpdateController(
    const InAppUpdatePlayClient(),
    supported: supportsPlayUpdate,
  );
  final authRepo = AuthRepository(
    api,
    appVersionService: appVersionService,
    requiredUpdateResolver: appUpdateController,
  );
  final biometric = BiometricService();
  final appDb = await AppDatabase.open().onError((e, st) async {
    if (kIsWeb) {
      debugPrint('[main] Web DB open failed ($e) — retrying with in-memory path');
      return AppDatabase.openInMemory();
    }
    throw e!;
  });
  AudioSampleSyncService.init(db: appDb, api: ScribeApiService(api));
  final authState = AuthState(
    authRepo,
    biometric,
  );
  authState.bootstrap(); // fire-and-forget — splash shows while bootstrap runs async
  runApp(UhisNextApp(
    api: api,
    authRepo: authRepo,
    authState: authState,
    biometric: biometric,
    appDb: appDb,
    appVersionService: appVersionService,
    appUpdateController: appUpdateController,
  ));
}

class UhisNextApp extends StatefulWidget {
  const UhisNextApp({
    super.key,
    required this.api,
    required this.authRepo,
    required this.authState,
    required this.biometric,
    required this.appDb,
    required this.appVersionService,
    required this.appUpdateController,
  });

  final ApiClient api;
  final AuthRepository authRepo;
  final AuthState authState;
  final BiometricService biometric;
  final AppDatabase appDb;
  final AppVersionService appVersionService;
  final AppUpdateController appUpdateController;

  @override
  State<UhisNextApp> createState() => _UhisNextAppState();
}

class _UhisNextAppState extends State<UhisNextApp>
    with WidgetsBindingObserver {
  late final GoRouter _router = buildRouter(widget.authState);
  final _localeProvider = LocaleProvider();
  late final PatientDao _patientDao = PatientDao(widget.appDb);
  late final PatientProgrammesDao _progDao =
      PatientProgrammesDao(widget.appDb);
  late final FollowUpDao _followUpDao = FollowUpDao(widget.appDb);
  late final ImmunisationDao _immDao = ImmunisationDao(widget.appDb);
  late final ImmunisationRepository _immRepo =
      ImmunisationRepository(widget.api, _immDao);
  late final AssessmentDao _assessmentDao = AssessmentDao(widget.appDb);
  late final LocalAssessmentDao _localAssessmentDao =
      LocalAssessmentDao(widget.appDb);
  late final SyncMetaDao _syncMetaDao = SyncMetaDao(widget.appDb);
  // One client for every Frappe spice_next_ai AI feature (Assistant, Visit
  // Briefing, card scan, NABA visuals) on this app's own session.
  late final FrappeClient _spiceNextAiClient = buildFrappeAiClient(
    widget.api,
    baseUrl: AppConfig.spiceNextAiApiBaseUrl,
  );
  late final HouseholdDao _householdDao = HouseholdDao(widget.appDb);
  late final MemberDao _memberDao = MemberDao(widget.appDb);
  late final ServiceMemberDao _serviceMemberDao =
      ServiceMemberDao(widget.appDb);
  late final PregnancySnapshotDao _pregnancySnapshotDao =
      PregnancySnapshotDao(widget.appDb);
  late final PregnancyEpisodeDao _pregnancyEpisodeDao =
      PregnancyEpisodeDao(widget.appDb, _pregnancySnapshotDao);
  late final TreatmentPresenceDao _treatmentPresenceDao =
      TreatmentPresenceDao(widget.appDb);
  late final EncounterDao _encounterDao = EncounterDao(widget.appDb);
  late final TeleconsultPrescriptionDao _teleconsultPrescriptionDao =
      TeleconsultPrescriptionDao(widget.appDb);
  late final CallLogHistoryDao _callLogHistoryDao = CallLogHistoryDao(widget.appDb);
  late final CallLogSyncClient _callLogSyncClient = CallLogSyncClient(
    baseUrl: AppConfig.spiceNextCoreApiBaseUrl,
    // Same "strip the Bearer prefix" reasoning as
    // features/teleconsult/shukhee_client_factory.dart's buildShukheeClient.
    authTokenProvider: () async {
      final raw = widget.api.exportAuthToken();
      if (raw == null) return null;
      const prefix = 'Bearer ';
      return raw.startsWith(prefix) ? raw.substring(prefix.length) : raw;
    },
    tenantIdProvider: () async => widget.api.tenantId,
  );
  late final CallLogSyncService _callLogSync = CallLogSyncService(
    client: _callLogSyncClient,
    dao: _callLogHistoryDao,
    syncMeta: _syncMetaDao,
  );
  // Same auth pattern as _callLogSyncClient above -- this hits
  // shukhee_integration rather than spice_next_core, but both currently
  // resolve to the same Frappe site/gateway (see AppConfig.shukheeApiBaseUrl's
  // doc comment).
  late final ShukheeEncounterLinkClient _shukheeEncounterLinkClient =
      ShukheeEncounterLinkClient(
    baseUrl: AppConfig.shukheeApiBaseUrl,
    authTokenProvider: () async {
      final raw = widget.api.exportAuthToken();
      if (raw == null) return null;
      const prefix = 'Bearer ';
      return raw.startsWith(prefix) ? raw.substring(prefix.length) : raw;
    },
    tenantIdProvider: () async => widget.api.tenantId,
  );
  // Shared by OfflineSyncService (pull-side catch-up), OfflinePushService and
  // AssessmentRepository (push-side, fires within seconds of a visit
  // finishing) -- see ShukheeEncounterAttachService's own doc comment.
  late final ShukheeEncounterAttachService _shukheeEncounterAttach =
      ShukheeEncounterAttachService(
    callLogHistory: _callLogHistoryDao,
    linkClient: _shukheeEncounterLinkClient,
  );
  late final MemberAssessmentHistoryDao _mahDao =
      MemberAssessmentHistoryDao(widget.appDb);
  late final SsLinkedVillageDao _ssLinkedVillageDao =
      SsLinkedVillageDao(widget.appDb);
  late final SpiceDashboardDao _spiceDashboardDao =
      SpiceDashboardDao(widget.appDb);
  late final PregnancyDetailDao _pregnancyDetailDao = PregnancyDetailDao(
    widget.appDb,
    _mahDao,
    _memberDao,
  );
  late final PregnancyMahProjection _pregnancyMahProjection =
      PregnancyMahProjection(
    pregnancyDetail: _pregnancyDetailDao,
    pregnancyEpisode: _pregnancyEpisodeDao,
    pregnancySnapshot: _pregnancySnapshotDao,
    members: _memberDao,
  );
  late final MemberAssessmentHistoryWriter _mahWriter =
      MemberAssessmentHistoryWriter(
    mah: _mahDao,
    members: _memberDao,
    appDb: widget.appDb,
    pregnancyProjection: _pregnancyMahProjection,
    currentUserFhirId: widget.authRepo.userFhirId,
    syncMeta: _syncMetaDao,
  );
  late final SkSpiceDashboardRepository _skSpiceDashboardRepo =
      SkSpiceDashboardRepository(
    dashboard: _spiceDashboardDao,
    mah: _mahDao,
    mahWriter: _mahWriter,
    pregnancyDetail: _pregnancyDetailDao,
    auth: widget.authRepo,
  );
  late final TelemetryDao _telemetryDao = TelemetryDao(widget.appDb);
  late final TelemetryService _telemetryService = TelemetryService(
    dao: _telemetryDao,
    userIdResolver: widget.authRepo.userId,
    // Parsed to int because the column and the server column are integers;
    // a non-numeric tenant yields null, which degrades to the pre-existing
    // "credit the uploading session" behaviour rather than writing garbage.
    tenantIdResolver: () async {
      final raw = await widget.authRepo.currentTenantId();
      return raw == null ? null : int.tryParse(raw);
    },
  );
  late final TelemetryUploader _telemetryUploader =
      TelemetryUploader(_telemetryDao, widget.api);
  // PHI stream, separate from telemetry all the way down — own dao, own
  // uploader, own flag (AppConfig.valueAuditEnabled), and its table is wiped
  // on SK handover.
  late final ValueAuditDao _valueAuditDao = ValueAuditDao(widget.appDb);
  late final ValueAuditUploader _valueAuditUploader =
      ValueAuditUploader(_valueAuditDao, widget.api);
  late final VisitContentDao _visitContentDao =
      VisitContentDao(widget.appDb);
  late final VisitContentService _visitContentService = VisitContentService(
    dao: _visitContentDao,
    userIdResolver: widget.authRepo.userId,
    tenantIdResolver: () async {
      final raw = await widget.authRepo.currentTenantId();
      return raw == null ? null : int.tryParse(raw);
    },
  );
  late final VisitContentUploader _visitContentUploader =
      VisitContentUploader(_visitContentDao, widget.api);
  late final AssistantContentDao _assistantContentDao =
      AssistantContentDao(widget.appDb);
  late final AssistantContentService _assistantContentService =
      AssistantContentService(
    dao: _assistantContentDao,
    userIdResolver: widget.authRepo.userId,
    tenantIdResolver: () async {
      final raw = await widget.authRepo.currentTenantId();
      return raw == null ? null : int.tryParse(raw);
    },
  );
  late final AssistantContentUploader _assistantContentUploader =
      AssistantContentUploader(_assistantContentDao, widget.api);
  late final LocalDashboardRepository _localDashboard = LocalDashboardRepository(
    households: _householdDao,
    members: _memberDao,
  );
  late final RiskScoringService _risk = const RiskScoringService();

  // ── Referral SLA Engine wiring (initialized early for sync) ─────────────
  late final ReferralDao _referralDao = ReferralDao(widget.appDb);
  late final HealthFacilityDao _healthFacilityDao =
      HealthFacilityDao(widget.appDb);

  late final OfflineSyncService _sync = OfflineSyncService(
    api: widget.api,
    auth: widget.authRepo,
    db: widget.appDb,
    patients: _patientDao,
    programmes: _progDao,
    followUps: _followUpDao,
    immunisations: _immDao,
    assessments: _assessmentDao,
    syncMeta: _syncMetaDao,
    households: _householdDao,
    members: _memberDao,
    pregnancyEpisode: _pregnancyEpisodeDao,
    treatmentPresence: _treatmentPresenceDao,
    encounterDao: _encounterDao,
    encounterAttach: _shukheeEncounterAttach,
    // CCE: project followUp / assessment-history referrals into `referrals`.
    referrals: _referralDao,
    // P1: share the same UserHierarchyService instance so OfflineSyncService
    // can reuse already-fetched static-data without a second user-data call.
    hierarchy: _userHierarchy,
    healthFacilities: _healthFacilityDao,
    assessmentHistoryWriter: _mahWriter,
    pregnancyMahProjection: _pregnancyMahProjection,
  );
  late final WorklistRepository _worklist = WorklistRepository(
    patients: _patientDao,
    programmes: _progDao,
    followUps: _followUpDao,
    immunisations: _immDao,
    risk: _risk,
    localAssessments: _localAssessmentDao,
    assessments: _assessmentDao,
    pregnancySnapshots: _pregnancySnapshotDao,
  );
  late final PatientRepository _patientRepo = PatientRepository(
    patients: _patientDao,
    programmes: _progDao,
  );

  // ── Referral SLA Engine wiring (ReferralDao initialized above) ──────────
  late final SlaEvaluator _slaEvaluator = const SlaEvaluator();
  late final PriorityScorer _priorityScorer = const PriorityScorer();
  // No `notificationScheduler:` — referrals deliberately do NOT post to the OS
  // notification bar. They surface in-app via the dashboard bell badge, the
  // referral alert banner, and the CCE alerts drawer. Leaving this null means
  // ReferralRepository.dispatchPendingNotifications() returns 0 at its own
  // guard, so no future caller can reintroduce the alerts by accident.
  late final ReferralRepository _referrals = ReferralRepository(
    referrals: _referralDao,
    patients: _patientDao,
    programmes: _progDao,
    followUps: _followUpDao,
    slaEvaluator: _slaEvaluator,
    priorityScorer: _priorityScorer,
    localAssessments: _localAssessmentDao,
  );

  // ── Mission Dashboard wiring ──────────────────────────────────────────
  late final MissionDashboardRepository _missionDashboard =
      MissionDashboardRepository(
    worklist: _worklist,
    patients: _patientDao,
    referralDao: _referralDao,
    followUps: _followUpDao,
    households: _householdDao,
    slaEvaluator: _slaEvaluator,
    priorityScorer: _priorityScorer,
    pregnancySnapshot: _pregnancySnapshotDao,
    treatmentPresence: _treatmentPresenceDao,
    assessments: _assessmentDao,
    hierarchy: _userHierarchy,
    members: _memberDao,
  );

  // ── Assessment Repository for offline-first assessment capture ──────────
  late final FollowUpCallService _followUpCallService =
      FollowUpCallService(_followUpDao);
  late final AssessmentRepository _assessmentRepo = AssessmentRepository(
    dao: _localAssessmentDao,
    api: widget.api,
    auth: widget.authRepo,
    historyDao: _assessmentDao,
    followUpCalls: _followUpCallService,
    memberDao: _memberDao,
    encounterAttach: _shukheeEncounterAttach,
    assessmentHistoryWriter: _mahWriter,
    hierarchy: _userHierarchy,
  );
  late final OfflinePushService _offlinePush = OfflinePushService(
    api: widget.api,
    auth: widget.authRepo,
    households: _householdDao,
    members: _memberDao,
    assessments: _localAssessmentDao,
    followUpCalls: _followUpCallService,
    encounterAttach: _shukheeEncounterAttach,
    hierarchy: _userHierarchy,
  );
  /// Runs the Android dataSync foreground service for as long as any sync is
  /// in flight, so a pull that outlives the 30 s screen timeout is not frozen
  /// mid-request. No-op on platforms without the plugin.
  /// Recomputes risk/SLA and refreshes the dashboard whenever a sync finishes,
  /// including connectivity-triggered ones the SK never sees a sync screen for.
  late final PostSyncRefresher _postSync = PostSyncRefresher(
    progress: _sync.progressStream,
    worklist: _worklist,
    referrals: _referrals,
    mission: _missionDashboard,
    telemetry: _telemetryUploader,
    valueAudit: _valueAuditUploader,
    visitContent: _visitContentUploader,
    assistantContent: _assistantContentUploader,
    skDashboardMah: _skSpiceDashboardRepo,
    guidelinePacks: _guidelinePackSync,
  );
  late final SyncForegroundController _syncForeground = SyncForegroundController(
    progress: _sync.progressStream,
    notifier: kIsWeb
        ? const NoopSyncForegroundNotifier()
        : const MethodChannelSyncForegroundNotifier(),
  );
  late final AssessmentDraftDao _draftDao = AssessmentDraftDao(widget.appDb);
  late final AiResponseCacheDao _aiCacheDao = AiResponseCacheDao(widget.appDb);
  late final GuidelinePackDao _guidelinePackDao = GuidelinePackDao(widget.appDb);
  late final GuidelinePackSyncState _guidelinePackState =
      GuidelinePackSyncState(_syncMetaDao);
  late final GuidelinePackSyncService _guidelinePackSync =
      GuidelinePackSyncService(
    remote: FrappeGuidelinePackRemoteSource(_spiceNextAiClient),
    dao: _guidelinePackDao,
    state: _guidelinePackState,
  );
  late final UserHierarchyService _userHierarchy = UserHierarchyService(
    widget.api,
    widget.authRepo,
    healthFacilities: _healthFacilityDao,
    ssLinkedVillages: _ssLinkedVillageDao,
  );

  // Connectivity-aware auto-sync: outbound push + inbound warm pull on reconnect
  // (mirrors Android ScheduledSyncWork CONNECTED).
  late final SyncConnectivityService _connectivitySync = SyncConnectivityService(
    assessmentRepo: _assessmentRepo,
    syncService: _sync,
    pushService: _offlinePush,
    authState: widget.authState,
    authRepo: widget.authRepo,
    callLogSync: _callLogSync,
    flushUploadQueues: _postSync.flushUploadQueues,
  );
  late final AppVersionEnforcer _appVersionEnforcer =
      AppVersionEnforcer(widget.appVersionService);

  @override
  void initState() {
    super.initState();
    // A restart into a downloaded update is only harmless on the home
    // dashboard — never inside a visit or form.
    widget.appUpdateController.bindSafePoint(
      () => _router.routerDelegate.currentConfiguration.uri.path == '/home',
    );
    WidgetsBinding.instance.addObserver(this);
    // Start connectivity monitoring for automatic offline sync retry.
    _connectivitySync.start();
    // Keep the process alive across screen-off for the duration of any sync.
    _syncForeground.attach();
    // Recompute + refresh the dashboard when any sync completes.
    _postSync.attach();
    // These repositories/services are single long-lived instances for the
    // app's whole process (see the `late final` fields above — none are
    // recreated per login), so each caches session data in memory that
    // survives logout (UHIS parity — local DB is kept). Without these hooks,
    // the next user to log in on the same device would briefly see the
    // previous user's dashboard snapshot, hierarchy/village assignment, or
    // training progress until something else happened to refresh it.
    widget.authState.registerLogoutHook(AppVersionService.invalidateSessionCache);
    widget.authState.registerLogoutHook(_missionDashboard.clearCache);
    widget.authState.registerLogoutHook(_userHierarchy.invalidate);
    widget.authState.addListener(_onAuthStateChanged);
    _localeProvider.addListener(_onLocaleChanged);
    // Reset sync progress so the next user's /sync screen does not see
    // isComplete=true from the previous session and skip their cold sync.
    widget.authState.registerLogoutHook(_sync.resetProgress);
    // Best-effort flush of any still-pending assessment writes before sign-out
    // completes — without this, an outcome recorded shortly before logout (or
    // while offline) may not reach the backend until the next login sync.
    widget.authState.registerPreWipeHook(
      () => _assessmentRepo
          .syncPendingAssessments()
          .timeout(const Duration(seconds: 10))
          .then((_) {}, onError: (_) {}),
    );
  }

  @override
  void dispose() {
    widget.appUpdateController.dispose();
    _connectivitySync.dispose();
    unawaited(_syncForeground.dispose());
    unawaited(_postSync.dispose());
    widget.authState.removeListener(_onAuthStateChanged);
    _localeProvider.removeListener(_onLocaleChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Called whenever the user switches app language. Updates SDK language
  /// via setLanguage (no re-init needed — SDK supports live language swap).
  void _onLocaleChanged() {
    final lang = AppLocale.code;
    MicroCoachingService.setLanguage(lang);
  }

  bool _sdkInitialized = false;

  /// GA user = backend user id (never name/phone/NID) + coarse location.
  Future<void> _setAnalyticsUser() async {
    try {
      final repo = widget.authRepo;
      final profile = await repo.userProfileSummary();
      await Analytics.setUser(
        tenantId: await repo.currentTenantId(),
        userId: await repo.userId(),
        upazila: profile.upazila,
        unionArea: profile.area,
        appLanguage: AppLocale.code,
      );
    } catch (e) {
      debugPrint('[Analytics] set user failed: $e');
    }
  }

  Future<void> _onAuthStateChanged() async {
    if (widget.authState.status != AuthStatus.signedIn) return;
    // Refresh server-side feature flags on every sign-in (fresh login or
    // biometric/PIN restore). Non-fatal — defaults remain if the call fails.
    unawaited(_userHierarchy.refreshFeatureFlags());
    unawaited(_userHierarchy.refreshShukheeControls());
    // GA user id + properties on every sign-in (login or PIN/biometric restore).
    unawaited(_setAnalyticsUser());
    if (_sdkInitialized) return;
    _sdkInitialized = true;
    final token = await widget.authRepo.getToken();
    if (token == null || token.isEmpty) {
      debugPrint('[MicroCoaching] token null/empty — SDK init skipped');
      return;
    }
    try {
      final lang = AppLocale.code;
      await MicroCoachingService.initialize(
        authToken: token,
        backendUrl: AppConfig.coachingServiceUrl,
        language: lang,
        hfToken: AppConfig.hfToken,
      );
      // Re-sync language immediately after init in case LocaleProvider's
      // async _loadFromStorage() completed after AppLocale.current was read
      // above (race window on cold start). setLanguage is a no-op if unchanged.
      await MicroCoachingService.setLanguage(AppLocale.code);
      debugPrint('[MicroCoaching] SDK initialized lang=$lang');
    } catch (e) {
      _sdkInitialized = false;
      debugPrint('[MicroCoaching] SDK init failed: $e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // SLA states drift while the device sleeps; refresh on every resume so
      // the dashboard priority pipeline and the CCE alerts drawer see current
      // state. Fire-and-forget — UI listens to ReferralRepository.changes.
      //
      // Deliberately does NOT dispatch OS notifications. Referrals surface
      // in-app only (dashboard bell, referral banner, CCE drawer). Dispatching
      // here fired one notification per open referral on every resume — after a
      // first login that is the entire synced history at once, since cold sync
      // pulls referrals with past due dates that all read as SLA-breached.
      unawaited(_referrals.recomputeAllAfterSync());
      // Play Core requires re-showing an in-progress immediate update on
      // resume; the controller also surfaces a finished flexible download.
      unawaited(widget.appUpdateController.refresh());
    }
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<ApiClient>.value(value: widget.api),
        Provider<AppVersionService>.value(value: widget.appVersionService),
        Provider<AppVersionEnforcer>.value(value: _appVersionEnforcer),
        ChangeNotifierProvider<AppUpdateController>.value(
            value: widget.appUpdateController),
        Provider<AuthRepository>.value(value: widget.authRepo),
        Provider<BiometricService>.value(value: widget.biometric),
        Provider<AppDatabase>.value(value: widget.appDb),
        ChangeNotifierProvider<AuthState>.value(value: widget.authState),
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
        ChangeNotifierProvider<LocaleProvider>.value(value: _localeProvider),
        ChangeNotifierProvider<DashboardFilterState>(
            create: (_) => DashboardFilterState()),
        Provider<DashboardRepository>(
            create: (_) => DashboardRepository(
                widget.api, widget.authRepo, _householdDao, _memberDao)),
        Provider<PatientSearchRepository>(
            create: (_) => PatientSearchRepository(widget.api)),
        // Remote NID → existing-patient lookup for enrollment de-duplication
        Provider<PatientLookupRepository>(
            create: (_) => PatientLookupRepository(widget.api)),
        Provider<MemberSearchRepository>(
            create: (_) =>
                MemberSearchRepository(widget.api, _memberDao)),
        Provider<HouseholdSearchRepository>(
            create: (_) => HouseholdSearchRepository(_householdDao)),
        ProxyProvider2<MemberSearchRepository, HouseholdSearchRepository,
            GlobalSearchRepository>(
          update: (_, m, h, _) => GlobalSearchRepository(m, h),
        ),
        Provider<RiskScoringService>.value(value: _risk),
        ChangeNotifierProvider<OfflineSyncService>.value(value: _sync),
        ChangeNotifierProvider<OfflinePushService>.value(value: _offlinePush),
        Provider<SyncConnectivityService>.value(value: _connectivitySync),
        Provider<WorklistRepository>.value(value: _worklist),
        Provider<PostSyncRefresher>.value(value: _postSync),
        Provider<PatientRepository>.value(value: _patientRepo),
        Provider<ReferralDao>.value(value: _referralDao),
        Provider<SlaEvaluator>.value(value: _slaEvaluator),
        Provider<PriorityScorer>.value(value: _priorityScorer),
        Provider<ReferralRepository>.value(value: _referrals),
        Provider<MissionDashboardRepository>.value(value: _missionDashboard),
        Provider<SkSpiceDashboardRepository>.value(
            value: _skSpiceDashboardRepo),
        Provider<PatientDao>.value(value: _patientDao),
        Provider<HouseholdDao>.value(value: _householdDao),
        Provider<MemberDao>.value(value: _memberDao),
        Provider<ServiceMemberDao>.value(value: _serviceMemberDao),
        Provider<FollowUpDao>.value(value: _followUpDao),
        Provider<FollowUpCallService>.value(value: _followUpCallService),
        Provider<AssessmentDao>.value(value: _assessmentDao),
        Provider<HealthFacilityDao>.value(value: _healthFacilityDao),
        Provider<LocalAssessmentDao>.value(value: _localAssessmentDao),
        Provider<LocalDashboardRepository>.value(value: _localDashboard),
        Provider<PatientProgrammesDao>.value(value: _progDao),
        Provider<PregnancySnapshotDao>.value(value: _pregnancySnapshotDao),
        Provider<PregnancyEpisodeDao>.value(value: _pregnancyEpisodeDao),
        Provider<ObservationRepository>(
            create: (_) => ObservationRepository(widget.api)),
        Provider<MemberDetailRepository>(
            create: (ctx) => MemberDetailRepository(
                  widget.api,
                  widget.authRepo,
                  members: _memberDao,
                  offlineSync: _sync,
                  observations: ctx.read<ObservationRepository>(),
                )),
        // Visit flow providers
        Provider<EncounterDao>.value(value: _encounterDao),
        Provider<TeleconsultPrescriptionDao>.value(value: _teleconsultPrescriptionDao),
        Provider<CallLogHistoryDao>.value(value: _callLogHistoryDao),
        Provider<CallLogSyncService>.value(value: _callLogSync),
        Provider<TelemetryDao>.value(value: _telemetryDao),
        Provider<TelemetryService>.value(value: _telemetryService),
        Provider<TelemetryUploader>.value(value: _telemetryUploader),
        Provider<ValueAuditDao>.value(value: _valueAuditDao),
        Provider<ValueAuditUploader>.value(value: _valueAuditUploader),
        Provider<VisitContentDao>.value(value: _visitContentDao),
        Provider<VisitContentService>.value(value: _visitContentService),
        Provider<VisitContentUploader>.value(value: _visitContentUploader),
        Provider<AssistantContentDao>.value(value: _assistantContentDao),
        Provider<AssistantContentService>.value(
            value: _assistantContentService),
        Provider<AssistantContentUploader>.value(
            value: _assistantContentUploader),
        Provider<EncounterRepository>(
            create: (ctx) => EncounterRepository(
                  widget.api,
                  ctx.read<EncounterDao>(),
                  offlineSync: _sync,
                  draftDao: _draftDao,
                )),
        Provider<VitalsRepository>(
            create: (ctx) => VitalsRepository(
                  widget.api,
                  encounters: ctx.read<EncounterDao>(),
                  observations: ctx.read<ObservationRepository>(),
                )),
        Provider<FollowUpRepository>(
            create: (_) =>
                FollowUpRepository(widget.api, dao: _followUpDao)),
        Provider<HouseholdRepository>(
            create: (_) => HouseholdRepository(widget.api,
                members: _memberDao,
                followUps: _followUpDao,
                immunisations: _immDao)),
        ChangeNotifierProxyProvider<EncounterRepository, VisitController>(
          create: (ctx) => VisitController(ctx.read<EncounterRepository>()),
          update: (_, repo, prev) => prev ?? VisitController(repo),
        ),
        // Assessment offline-first repository
        ChangeNotifierProvider<AssessmentRepository>.value(
            value: _assessmentRepo),
        Provider<AssessmentDraftDao>.value(value: _draftDao),
        Provider<AiResponseCacheDao>.value(value: _aiCacheDao),
        // AI Visit Briefing service
        Provider<VisitBriefingRepository>(
            create: (_) =>
                VisitBriefingRepository(_spiceNextAiClient, cache: _aiCacheDao)),
        // NABA guideline pictures (Step 3) — Frappe spice_next_ai, cached on disk
        Provider<GuidelineVisualRepository>(
            create: (_) => GuidelineVisualRepository(_spiceNextAiClient)),
        // Offline NABA guideline packs: download/refresh and local read
        Provider<GuidelinePackSyncService>.value(value: _guidelinePackSync),
        Provider<GuidelinePackRepository>(
            create: (_) => LocalGuidelinePackRepository(_guidelinePackDao)),
        // Step 3 care plan: the AI service, or the offline guideline plan
        // composed from the stored packs when it is unreachable.
        Provider<NabaPlanSource>(create: (ctx) {
          final naba = NabaRepository(_spiceNextAiClient);
          final offline = OfflineNabaService(
            ctx.read<GuidelinePackRepository>(),
            const [AncPointerSelector()],
            AncOfflineNabaComposer(
              dangerSignLabels: FormConfigDangerSignLabels(FormConfig.instance),
            ),
          );
          return NabaPlanSource(
            online: naba.generate,
            offline: offline.generate,
            serverOfflineEnabled: _guidelinePackState.offlineEnabled,
          );
        }),
        // AI Card Extraction — Gemini-vision date read for scanned EPI cards
        Provider<EpiDateExtractionRepository>(
            create: (_) => EpiDateExtractionRepository(_spiceNextAiClient)),
        // AI Card Extraction — Gemini-vision vitals read for scanned ANC cards
        Provider<AncVisitExtractionRepository>(
            create: (_) => AncVisitExtractionRepository(_spiceNextAiClient)),
        // AI Card Extraction — Gemini-vision vitals read for scanned NCD cards
        Provider<NcdVisitExtractionRepository>(
            create: (_) => NcdVisitExtractionRepository(_spiceNextAiClient)),
        // AI Assistant — conversational Q&A (Tab 3)
        Provider<AssistantRepository>(
            create: (_) => AssistantRepository(_spiceNextAiClient)),
        // AI Scribe API service
        Provider<ScribeApiService>(
            create: (_) => ScribeApiService(widget.api,
                visitUuidFor: _telemetryService.visitUuidFor)),
        // Real-Time ASR (Beta) — live streaming transcription + extraction
        Provider<RealtimeAsrService>(
            create: (_) => RealtimeAsrService(widget.api,
                visitUuidFor: _telemetryService.visitUuidFor)),
        // Persisted scribe engine preference (Gemini vs Live ASR)
        ChangeNotifierProvider<ScribeEngineNotifier>(
          create: (_) =>
              ScribeEngineNotifier(const FlutterSecureStorage())..load(),
        ),
        // Persisted VadGate tuning (Settings → AI Settings) — bandwidth-saving
        // realtime-ASR gate thresholds, field-tunable without a rebuild.
        ChangeNotifierProvider<VadTuningNotifier>(
          create: (_) =>
              VadTuningNotifier(const FlutterSecureStorage())..load(),
        ),
        // Persisted per-step AI widget on/off switches (Settings → AI
        // Settings → AI Widgets) — lets an SK disable an AI surface they
        // don't want without a rebuild.
        ChangeNotifierProvider<AiFeatureTogglesNotifier>(
          create: (_) =>
              AiFeatureTogglesNotifier(const FlutterSecureStorage())..load(),
        ),
        // Persisted mic capture preference (Settings → Microphone capture) —
        // whether scribe capture bypasses the handset's echo-cancellation
        // chain. Consumed by both scribe paths via ScribeRecordConfig.
        ChangeNotifierProvider<ScribeAudioSettingsNotifier>(
          create: (_) =>
              ScribeAudioSettingsNotifier(const FlutterSecureStorage())..load(),
        ),
        // SK → SS → sub-village hierarchy (memory + disk cache; cleared on logout)
        ChangeNotifierProvider<UserHierarchyService>.value(
            value: _userHierarchy),
        // EPI immunisation DAO + repository — exposed for ImmunisationTimelineScreen + PatientContextBuilder
        Provider<ImmunisationDao>.value(value: _immDao),
        Provider<ImmunisationRepository>.value(value: _immRepo),
      ],
      child: Builder(
        builder: (context) {
          final themeProvider = context.watch<ThemeProvider>();
          final localeProvider = context.watch<LocaleProvider>();
          return Provider<GoRouter>.value(
            value: _router,
            // LockBarrier must be outside MaterialApp.router to avoid rebuild
            // conflicts when GoRouter's refreshListenable triggers.
            // Wrap in Directionality since it's outside MaterialApp.
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: _LockBarrierOverlay(
                // GoRouter caches its current page's widgets independently of
                // this ancestor rebuilding — a plain rebuild here does NOT
                // re-invoke the already-built route's build() method, so a
                // language change (read via a plain global flag, not an
                // InheritedWidget like Theme) would silently not appear on
                // the visible screen. Keying MaterialApp on the language
                // forces Flutter to tear down and remount the whole routed
                // subtree on a change, so every widget re-executes build()
                // and re-reads its *Strings getters. GoRouter's own object
                // (`_router`, unchanged) keeps its current location, so the
                // user stays on the same screen — just fully redrawn.
                child: MaterialApp.router(
                  key: ValueKey(localeProvider.language),
                  title: AppStrings.appName,
                  theme: buildAppTheme(),
                  darkTheme: buildDarkTheme(),
                  themeMode: themeProvider.mode,
                  routerConfig: _router,
                  debugShowCheckedModeBanner: false,
                  // Wraps every route with a single insertion point — the
                  // "LW Training" build's persistent non-production warning.
                  // Renders nothing (and this whole wrapper is a no-op) on
                  // the production build.
                  builder: (context, child) => AppConfig.showEnvironmentBanner
                      ? Column(
                          children: [
                            const EnvironmentBanner(),
                            // The banner's SafeArea already takes the status
                            // bar inset; without this every screen below would
                            // pad for it again (e.g. the dashboard header).
                            Expanded(
                              child: MediaQuery.removePadding(
                                context: context,
                                removeTop: true,
                                child: child!,
                              ),
                            ),
                          ],
                        )
                      : child!,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Separate widget to isolate LockBarrier rebuild scope from router rebuilds.
/// Uses direct listener instead of Selector to avoid Provider inheritance
/// conflicts when GoRouter's refreshListenable triggers simultaneously.
class _LockBarrierOverlay extends StatefulWidget {
  const _LockBarrierOverlay({required this.child});
  final Widget? child;

  @override
  State<_LockBarrierOverlay> createState() => _LockBarrierOverlayState();
}

class _LockBarrierOverlayState extends State<_LockBarrierOverlay> {
  AuthState? _authState;
  GoRouter? _router;
  bool _showBarrier = false;
  bool _updateScheduled = false;

  void _onAuthOrRouteChanged() {
    // Defer setState to the next frame to avoid conflicting with GoRouter's
    // rebuild triggered by the same notifyListeners() call.
    if (_updateScheduled) return;
    _updateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateScheduled = false;
      if (!mounted) return;
      _updateBarrierState();
    });
  }

  void _updateBarrierState() {
    final auth = _authState;
    if (auth == null) return;
    // Suppress barrier when the user navigated to the PIN entry screen —
    // the barrier would otherwise sit on top of PinUnlockScreen, blocking it.
    final loc = _router?.routerDelegate.currentConfiguration.uri.path ?? '';
    final shouldShow =
        auth.status == AuthStatus.signedIn &&
        auth.locked &&
        auth.reentryEnabled &&
        loc != '/pin-unlock';
    if (shouldShow != _showBarrier) {
      setState(() => _showBarrier = shouldShow);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final newAuth = context.read<AuthState>();
    if (_authState != newAuth) {
      _authState?.removeListener(_onAuthOrRouteChanged);
      _authState = newAuth;
      _authState!.addListener(_onAuthOrRouteChanged);
      // Defer initial state check to avoid build scope conflicts when
      // GoRouter's refreshListenable triggers simultaneously.
      _onAuthOrRouteChanged();
    }
    final newRouter = context.read<GoRouter>();
    if (_router != newRouter) {
      _router?.routerDelegate.removeListener(_onAuthOrRouteChanged);
      _router = newRouter;
      _router!.routerDelegate.addListener(_onAuthOrRouteChanged);
    }
  }

  @override
  void dispose() {
    _authState?.removeListener(_onAuthOrRouteChanged);
    _router?.routerDelegate.removeListener(_onAuthOrRouteChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = context.watch<ThemeProvider>();
    final brightness = MediaQuery.platformBrightnessOf(context);
    final isDark = themeProvider.mode == ThemeMode.dark ||
        (themeProvider.mode == ThemeMode.system &&
            brightness == Brightness.dark);
    final theme = isDark ? buildDarkTheme() : buildAppTheme();
    return Stack(
      children: [
        widget.child ?? const SizedBox.shrink(),
        if (_showBarrier)
          Positioned.fill(
            child: MediaQuery.fromView(
              view: View.of(context),
              child: Theme(
                data: theme,
                child: const LockBarrier(),
              ),
            ),
          ),
      ],
    );
  }
}
