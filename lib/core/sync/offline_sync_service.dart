import 'dart:async';
import 'dart:convert';
import 'dart:io' show GZipCodec;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../analytics/analytics.dart';
import '../analytics/analytics_events.dart';

import '../api/api_client.dart';
import '../debug/console_log.dart';
import '../api/endpoints.dart';
import '../auth/auth_repository.dart';
import '../auth/user_hierarchy_service.dart';
import '../config/app_config.dart';
import '../version/app_version_info.dart';
import '../errors/domain_exceptions.dart';
import '../models/assessment_history_item.dart';
import '../db/app_database.dart';
import '../db/assessment_dao.dart';
import '../db/encounter_dao.dart';
import '../db/follow_up_dao.dart';
import '../db/health_facility_dao.dart';
import '../db/household_dao.dart';
import '../db/immunisation_dao.dart';
import '../db/member_assessment_history_writer.dart';
import '../db/member_dao.dart';
import '../db/patient_dao.dart';
import '../db/patient_programmes_dao.dart';
import '../db/pregnancy_episode_dao.dart';
import '../db/referral_dao.dart';
import '../db/roster_revision.dart';
import '../db/sync_meta_dao.dart';
import '../db/treatment_presence_dao.dart';
import '../models/json_read.dart';
import '../models/patient.dart';
import '../models/programme.dart';
import '../models/referral.dart';
import '../referral/referral_ingest_mapper.dart';
import 'latest_visit_follow_up.dart';
import 'pregnancy_delivery_sync.dart';
import 'pregnancy_mah_projection.dart';
import 'shukhee_encounter_attach_service.dart';
import 'sync_activity.dart';
import 'sync_progress.dart';
import 'sync_report.dart';
import '../clinical/assessment_thresholds.dart';

/// Pulls worklist input data from the UHIS platform services into the local
/// SQLite cache. Risk *scoring* is a separate concern handled by
/// `RiskScoringService` / `WorklistRepository.recomputeAllAfterSync`.
///
/// Entity pull (Spice Android parity): parallel `households`, `members`,
/// `follow-ups`, then `member-assessment-history`; pregnancy tables are
/// filled from MAH via [PregnancyMahProjection], not `pregnancyInfos[]`.
class OfflineSyncService extends ChangeNotifier {
  OfflineSyncService({
    required ApiClient api,
    required AuthRepository auth,
    required AppDatabase db,
    required PatientDao patients,
    required PatientProgrammesDao programmes,
    required FollowUpDao followUps,
    required ImmunisationDao immunisations,
    required AssessmentDao assessments,
    required SyncMetaDao syncMeta,
    HouseholdDao? households,
    MemberDao? members,
    PregnancyEpisodeDao? pregnancyEpisode,
    TreatmentPresenceDao? treatmentPresence,
    EncounterDao? encounterDao,
    // Durably attaches a visit's FHIR Encounter id onto its local Call Logs
    // row, run as a best-effort step of the assessment-history persist path
    // so the Shukhee call/prescription link survives a full local data wipe
    // or a new device. Also fed (much sooner) from OfflinePushService's and
    // AssessmentRepository's push+poll paths -- see ShukheeEncounterAttachService.
    ShukheeEncounterAttachService? encounterAttach,
    // CCE: ingest open referrals from followUps / assessment history into
    // the local `referrals` table (SLA recompute runs after sync in UI).
    ReferralDao? referrals,
    // P1: injected so OfflineSyncService can reuse already-fetched static-data
    // instead of making a second user-data HTTP call on every full sync.
    UserHierarchyService? hierarchy,
    HealthFacilityDao? healthFacilities,
    MemberAssessmentHistoryWriter? assessmentHistoryWriter,
    PregnancyMahProjection? pregnancyMahProjection,
  })  : _api = api,
        _auth = auth,
        _db = db,
        _patients = patients,
        _programmes = programmes,
        _followUps = followUps,
        _immunisations = immunisations,
        _assessments = assessments,
        _syncMeta = syncMeta,
        _households = households,
        _members = members,
        _pregnancyEpisode = pregnancyEpisode,
        _treatmentPresence = treatmentPresence,
        _encounterDao = encounterDao,
        _encounterAttach = encounterAttach,
        _referrals = referrals,
        _hierarchy = hierarchy,
        _healthFacilities = healthFacilities,
        _assessmentHistoryWriter = assessmentHistoryWriter,
        _pregnancyMahProjection = pregnancyMahProjection;

  /// Legacy monolithic cursor — kept for [lastSyncedAt] fallback after upgrade.
  static const String _entityKey = 'worklist';

  static const String _householdsEntityKey = 'offlineSyncHouseholds';
  static const String _membersEntityKey = 'offlineSyncMembers';
  static const String _followUpsEntityKey = 'offlineSyncFollowUps';

  /// Separate `sync_meta` entity for the assessment-history endpoint, which
  /// has always fetched full village scope regardless of cold/warm/relogin —
  /// tracked independently of [_entityKey] so it can go incremental without
  /// disturbing the main bundle's own cursor.
  static const String _assessmentHistoryEntityKey = 'assessmentHistory';

  final ApiClient _api;
  final AuthRepository _auth;
  final AppDatabase _db;
  final PatientDao _patients;
  final PatientProgrammesDao _programmes;
  final FollowUpDao _followUps;
  final HouseholdDao? _households;
  final MemberDao? _members;
  final ImmunisationDao _immunisations;
  final AssessmentDao _assessments;
  final SyncMetaDao _syncMeta;
  final PregnancyEpisodeDao? _pregnancyEpisode;
  final TreatmentPresenceDao? _treatmentPresence;
  final EncounterDao? _encounterDao;
  final ShukheeEncounterAttachService? _encounterAttach;
  final ReferralDao? _referrals;
  // P1: shared hierarchy service — avoids second user-data call on full sync
  final UserHierarchyService? _hierarchy;
  final HealthFacilityDao? _healthFacilities;
  final MemberAssessmentHistoryWriter? _assessmentHistoryWriter;
  final PregnancyMahProjection? _pregnancyMahProjection;

  bool _running = false;

  static bool _isEntityPullPath(String path) {
    return path == Endpoints.offlineSyncHouseholds ||
        path == Endpoints.offlineSyncMembers ||
        path == Endpoints.offlineSyncFollowUps;
  }

  /// Stream controller for sync progress updates.
  final _progressController = StreamController<SyncProgress>.broadcast();

  /// Stream of sync progress updates for UI consumption.
  Stream<SyncProgress> get progressStream => _progressController.stream;

  /// Current progress state.
  SyncProgress _progress = SyncProgress.initial;
  SyncProgress get progress => _progress;

  /// Last persist emission, used to throttle. Unthrottled, the members loop
  /// alone would emit 3566 events — each a setState on the sync screen, a strip
  /// rebuild and a MethodChannel hop to the notification, which Android
  /// rate-limits to roughly one update per second anyway.
  DateTime? _lastPersistEmit;
  static const _persistEmitInterval = Duration(milliseconds: 250);

  /// Reports progress inside the local write. [done] == [total] always emits,
  /// so a phase never appears to stall just short of finishing.
  void _emitPersistProgress(
    SyncPersistPhase phase,
    int done,
    int total, {
    bool force = false,
  }) {
    final now = DateTime.now();
    final due = force ||
        done >= total ||
        _lastPersistEmit == null ||
        now.difference(_lastPersistEmit!) >= _persistEmitInterval;
    if (!due) return;
    _lastPersistEmit = now;
    _emitProgress(SyncProgress(
      currentStep: SyncStep.processingData,
      persistPhase: phase,
      itemsDone: done,
      itemsTotal: total,
    ));
  }

  void _emitProgress(SyncProgress p) {
    _progress = p;
    // Every state transition is logged. Without this a missing downstream
    // reaction (e.g. PostSyncRefresher not firing) is undiagnosable: the
    // absence of a completion event and the absence of a *reaction* to one
    // look identical in logcat.
    debugPrint(
      '[SyncProgress] step=${p.currentStep.name} '
      'phase=${p.persistPhase?.name ?? '-'} '
      'complete=${p.isComplete} error=${p.hasError} '
      'items=${p.itemsDone}/${p.itemsTotal}'
      '${p.isRetrying ? ' retry=${p.retryAttempt}/${p.retryMaxAttempts}' : ''}',
    );
    _progressController.add(p);
    notifyListeners();
  }

  /// True when a sync is currently in flight — `WorklistView` consumes this to
  /// disable manual refresh.
  bool get isRunning => _running;

  /// Reset progress state on logout so the next user's sync screen starts
  /// fresh and doesn't see the previous session's isComplete=true shortcut.
  void resetProgress() {
    _progress = SyncProgress.initial;
    _running = false;
    notifyListeners();
  }

  Future<DateTime?> lastSyncedAt() async {
    int? maxMs;
    for (final key in [
      _householdsEntityKey,
      _membersEntityKey,
      _followUpsEntityKey,
      _entityKey,
    ]) {
      final t = (await _syncMeta.read(key))?.lastSyncTime;
      if (t != null && (maxMs == null || t > maxMs)) maxMs = t;
    }
    return maxMs == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(maxMs);
  }

  /// First sync after login — full pull, no `lastSyncTime` filter.
  ///
  /// [wipeBeforeSync] truncates every local table before the pull — set only
  /// by the online-login flow (`SyncProgressScreen`), never by
  /// `worklist_screen.dart`'s cold-sync safety net, so an already-signed-in
  /// user who simply hasn't synced yet never has their data wiped.
  Future<SyncReport> coldSync({bool wipeBeforeSync = false}) => _tracked(
      wipeBeforeSync ? AnalyticsValue.firstLogin : AnalyticsValue.fullSync,
      () => _runSync(fullSync: true, wipeBeforeSync: wipeBeforeSync));

  /// Pull-to-refresh — delta filter using the cached `lastSyncTime`. Never
  /// wipes local data.
  ///
  /// [trigger] is only the GA `sync_completed.trigger` label (LEAP-152):
  /// `manual`, `pull_refresh` or `auto`.
  Future<SyncReport> warmSync({String trigger = AnalyticsValue.manual}) =>
      _tracked(trigger, () => _runSync(fullSync: false));

  /// Same-user relogin after session expiry: delta record filter (bandwidth-
  /// friendly) but an always-fresh village/sub-village scope (a relogin gap
  /// is exactly when a server-side reassignment is most plausible).
  Future<SyncReport> reloginSync() {
    debugPrint('[OfflineSyncService] reloginSync() — delta fetch, fresh village scope');
    return _tracked(AnalyticsValue.relogin,
        () => _runSync(fullSync: false, refreshVillageIds: true));
  }

  /// True when [_runSync] would short-circuit with "Sync already running".
  bool get _busy =>
      _running ||
      SyncActivity.householdMemberPushInFlight ||
      SyncActivity.assessmentPushInFlight;

  /// GA `sync_started` / `sync_completed` around one pull (LEAP-152).
  /// Skips the no-op "already running" short-circuit, so every
  /// `sync_started` has a matching `sync_completed`.
  Future<SyncReport> _tracked(
      String trigger, Future<SyncReport> Function() run) async {
    if (_busy) return run();
    Analytics.event(
        AnalyticsEvent.syncStarted, {AnalyticsParam.trigger: trigger});
    final report = await run();
    if (report.skipped) return report;
    Analytics.event(
        AnalyticsEvent.syncCompleted, syncCompletedParams(trigger, report));
    return report;
  }

  /// GA `sync_completed` params for [report]. The failure reason comes from
  /// the typed error the sync stopped on, never from its message text.
  @visibleForTesting
  static Map<String, Object?> syncCompletedParams(
          String trigger, SyncReport report) =>
      {
        AnalyticsParam.trigger: trigger,
        AnalyticsParam.result:
            report.ok ? AnalyticsValue.success : AnalyticsValue.failed,
        AnalyticsParam.failureReason: report.ok
            ? null
            : (report.failure == null
                ? AnalyticsValue.other
                : Analytics.failureReason(report.failure!)),
        AnalyticsParam.durationMs:
            report.finishedAt.difference(report.startedAt).inMilliseconds,
        AnalyticsParam.households: report.households,
        AnalyticsParam.members: report.members,
      };

  Future<SyncReport> _runSync({
    required bool fullSync,
    bool wipeBeforeSync = false,
    bool? refreshVillageIds,
  }) async {
    if (_busy) {
      return SyncReport.empty().copyWith(
        errors: const ['Sync already running'],
        skipped: true,
      );
    }
    _running = true;
    SyncActivity.pullInFlight = true;
    _emitProgress(const SyncProgress(currentStep: SyncStep.connecting));
    final started = DateTime.now();
    var report = SyncReport(startedAt: started, finishedAt: started)
        .copyWith(wasFullSync: fullSync);
    try {
      if (wipeBeforeSync) {
        await _db.wipeAllData();
      }

      // userId is required by the server — fail fast rather than sending a
      // request without it and getting an empty/rejected bundle silently.
      final syncUserId = await _auth.userId();
      if (syncUserId == null) {
        const msg = 'userId not available — re-login required before sync';
        _emitProgress(SyncProgress.failed(msg));
        return report.copyWith(
          finishedAt: DateTime.now(),
          errors: const [msg],
          failure: const SessionExpiredException(),
        );
      }

      // Resolve village IDs for the bundle fetch. On a full sync we need the
      // most authoritative scope (shasthyaShebikas[].subVillages) to avoid
      // over-broad bundles. Two paths:
      //
      // P1 fast-path: if UserHierarchyService has already fetched static-data,
      // or has one in flight (e.g. login_screen.dart fires prefetch() and
      // coldSync() in the same tick after login), await/reuse it — prefetch()
      // is single-flight internally, so this never fires a second, concurrent
      // static-data call even when the fetch it started moments earlier
      // hasn't resolved yet.
      //
      // Fallback: call _fetchAndSaveVillageIds() ourselves so that a cold
      // OfflineSyncService start (no UserHierarchyService reference at all)
      // still gets the authoritative ids.
      // reloginSync() forces this true even on a delta pull — a relogin gap
      // is exactly when a server-side village reassignment is most plausible,
      // so warmSync's cheaper "just reuse the cached list" isn't safe there.
      final resolveVillageIds = refreshVillageIds ?? fullSync;
      var villageIds = <int>[];
      if (resolveVillageIds) {
        if (_hierarchy != null) {
          if (_hierarchy.ssWorkers == null) {
            await _hierarchy.prefetch();
          }
          villageIds = await _auth.villageIds();
          debugPrint(
            '[OfflineSyncService] P1: reusing hierarchy cache — '
            '${villageIds.length} village IDs, no independent user-data call',
          );
        } else {
          villageIds = await _fetchAndSaveVillageIds();
        }
      }
      if (villageIds.isEmpty) {
        villageIds = await _auth.villageIds();
      }
      if (villageIds.isEmpty) {
        villageIds = await _fetchAndSaveVillageIds();
      }
      if (villageIds.isEmpty) {
        _emitProgress(SyncProgress.failed('No villages assigned'));
        return report.copyWith(
          finishedAt: DateTime.now(),
          errors: const [
            'No villages assigned to this SK — nothing to sync',
          ],
        );
      }

      await _bootstrapLegacyEntityCursors();

      // Step 1: Fetch households, members, follow-ups (Spice 3+1 entity APIs).
      _emitProgress(const SyncProgress(
        currentStep: SyncStep.fetchingPatients,
      ));

      _SyncedEntityDownload? entityDownload;
      _api.onRetryAttempt = (path, attempt, maxAttempts) {
        if (!_isEntityPullPath(path)) return;
        _emitProgress(SyncProgress(
          currentStep: SyncStep.fetchingPatients,
          retryAttempt: attempt,
          retryMaxAttempts: maxAttempts,
        ));
      };
      try {
        entityDownload = await _fetchSyncedEntities(
          villageIds: villageIds,
          fullSync: fullSync,
        );
      } catch (e) {
        throw NetworkException(cause: e, message: NetworkErrorMapper.friendly(e));
      } finally {
        _api.onRetryAttempt = null;
      }

      if (entityDownload == null) {
        const msg = 'Entity sync download failed';
        _emitProgress(SyncProgress.failed(msg));
        return report.copyWith(
          finishedAt: DateTime.now(),
          errors: const [msg],
        );
      }
      final bundle = entityDownload.bundle;

      // Step 2: Process and persist bundle (includes households/members if in bundle - Android pattern)
      _emitProgress(const SyncProgress(
        currentStep: SyncStep.processingData,
      ));
      debugPrint(
        '[OfflineSyncService] Bundle top-level keys: ${bundle.keys.toList()}',
      );
      // The bundle is already scoped by the `villageIds` sent in the request —
      // Android persists it verbatim, so no client-side caseload filter here.
      final ownerUserId = await _auth.userId();
      var out = await _persistBundle(
        bundle,
        ownerUserId: ownerUserId,
        fullSync: fullSync,
      );
      debugPrint(
        '[OfflineSyncService] Bundle persisted: patients=${out.patients} '
        'households=${out.households} members=${out.members} '
        'followUps=${out.followUps} immunisations=${out.immunisations} '
        'assessments=${out.assessments}',
      );

      // Bundle returns API-internal village IDs (e.g. 5) but the request used
      // static-data IDs (e.g. 26). When there is exactly one village, every
      // member row belongs to that village — stamp it unconditionally so filters
      // using static-data IDs find the rows.
      if (villageIds.length == 1 && _members != null) {
        await _members.setVillageIdForAll(villageIds.first.toString());
      }

      final int totalHouseholds = out.households;
      final int totalMembers = out.members;
      
      // Step 3c: Merge assessment history serviceProvided → patient_programmes
      // and project open referrals into the CCE `referrals` table.
      // Runs after the member sync so the member→patientId map is fully built.
      DateTime? historySince;
      if (!fullSync) {
        final lastHistory = await _syncMeta.read(_assessmentHistoryEntityKey);
        if (lastHistory?.lastSyncTime != null) {
          historySince =
              DateTime.fromMillisecondsSinceEpoch(lastHistory!.lastSyncTime!);
        }
      }
      final historyReferrals = await _syncAssessmentHistoryProgrammes(
        villageIds,
        since: historySince,
        replaceMahOnFullSync: fullSync,
      );

      final cursorAt = entityDownload.cursorAt;
      debugPrint(
        '[OfflineSyncService] entity sync cursor='
        '${_toOffsetDateTime(cursorAt)}',
      );

      // Only stamp assessment-history once that pull succeeded.
      if (historyReferrals != null) {
        if (fullSync) {
          await _syncMeta.stampFull(_assessmentHistoryEntityKey, cursorAt);
        } else {
          await _syncMeta.stampWarm(_assessmentHistoryEntityKey, cursorAt);
        }
      }

      report = report.copyWith(
        finishedAt: DateTime.now(),
        patients: out.patients,
        followUps: out.followUps,
        immunisations: out.immunisations,
        assessments: out.assessments,
        households: totalHouseholds,
        members: totalMembers,
        referrals: out.referrals + (historyReferrals ?? 0),
      );

      await _stampEntityCursors(entityDownload, fullSync: fullSync, cursorAt: cursorAt);

      // Server rows just landed — nudge any mounted roster screen to re-query.
      // One bump per sync (not per row), so a large bundle can't turn into a
      // reload storm.
      final rosterChanged =
          totalHouseholds > 0 || totalMembers > 0 || out.patients > 0;
      if (rosterChanged) {
        bumpRosterRevision();
      }

      // Broader than [rosterChanged]: the derived-data recompute downstream
      // also depends on follow-ups, assessments, immunisations and referrals,
      // any of which can change without a household or member doing so.
      final anythingChanged = rosterChanged ||
          out.followUps > 0 ||
          out.assessments > 0 ||
          out.immunisations > 0 ||
          out.referrals > 0 ||
          (historyReferrals ?? 0) > 0;

      // Done!
      _emitProgress(SyncProgress.completed(hasChanges: anythingChanged));
      return report;
    } catch (e) {
      _emitProgress(SyncProgress.failed('Sync failed: $e'));
      return report.copyWith(
        finishedAt: DateTime.now(),
        errors: ['Sync failed: $e'],
        failure: e,
      );
    } finally {
      _running = false;
      SyncActivity.pullInFlight = false;
      notifyListeners();
    }
  }

  // App version is sourced from [AppVersionInfo] (pubspec `version:` field),
  // matching Spice Android's BuildConfig.VERSION_NAME / VERSION_CODE contract.

  /// Formats [dt] as `"2024-01-15T10:30:00+00:00"` — matching Android's
  /// `DateTimeFormatter.ISO_OFFSET_DATE_TIME` output (no millis, explicit offset).
  static String _toOffsetDateTime(DateTime dt) {
    final s = dt.toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+'), '');
    return s.endsWith('Z') ? '${s.substring(0, s.length - 1)}+00:00' : s;
  }

  /// Parses `lastSyncTime` from the offline-sync response.
  ///
  /// Backend (`OfflineSyncServiceImpl.fetchSyncedData`) sets this to server
  /// `currentSyncTime` at request start. Jackson may emit ISO-8601 or epoch
  /// millis depending on config — accept both (UHIS Android stores the string
  /// as returned).
  static DateTime? _parseServerLastSyncTime(Map<String, dynamic> bundle) {
    final raw = bundle['lastSyncTime'];
    if (raw == null) return null;
    if (raw is int) {
      return DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true);
    }
    if (raw is num) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt(), isUtc: true);
    }
    if (raw is String) {
      final s = raw.trim();
      if (s.isEmpty) return null;
      final asInt = int.tryParse(s);
      if (asInt != null) {
        return DateTime.fromMillisecondsSinceEpoch(asInt, isUtc: true);
      }
      return DateTime.tryParse(s)?.toUtc();
    }
    return null;
  }

  Future<void> _bootstrapLegacyEntityCursors() async {
    final legacy = await _syncMeta.read(_entityKey);
    final legacyMs = legacy?.lastSyncTime;
    if (legacyMs == null) return;
    for (final key in [
      _householdsEntityKey,
      _membersEntityKey,
      _followUpsEntityKey,
    ]) {
      final row = await _syncMeta.read(key);
      if (row?.lastSyncTime == null) {
        await _syncMeta.stampWarm(
          key,
          DateTime.fromMillisecondsSinceEpoch(legacyMs, isUtc: true),
        );
      }
    }
  }

  Future<DateTime?> _resolveEntityLastSyncTime(
    String entityKey, {
    required bool fullSync,
  }) async {
    if (fullSync) return null;
    final last = await _syncMeta.read(entityKey);
    if (last?.lastSyncTime == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(last!.lastSyncTime!, isUtc: true);
  }

  Future<_SyncedEntityDownload?> _fetchSyncedEntities({
    required List<int> villageIds,
    required bool fullSync,
  }) async {
    try {
      final results = await Future.wait([
        _postEntitySlice(
          Endpoints.offlineSyncHouseholds,
          villageIds: villageIds,
          entityKey: _householdsEntityKey,
          fullSync: fullSync,
        ),
        _postEntitySlice(
          Endpoints.offlineSyncMembers,
          villageIds: villageIds,
          entityKey: _membersEntityKey,
          fullSync: fullSync,
        ),
        _postEntitySlice(
          Endpoints.offlineSyncFollowUps,
          villageIds: villageIds,
          entityKey: _followUpsEntityKey,
          fullSync: fullSync,
        ),
      ]);
      final householdsBody = results[0];
      final membersBody = results[1];
      final followUpsBody = results[2];
      if (householdsBody == null ||
          membersBody == null ||
          followUpsBody == null) {
        return null;
      }
      final bundle = <String, dynamic>{
        if (householdsBody['households'] != null)
          'households': householdsBody['households'],
        if (membersBody['members'] != null) 'members': membersBody['members'],
        if (followUpsBody['followUps'] != null)
          'followUps': followUpsBody['followUps'],
        if (followUpsBody['followUpCriteria'] != null)
          'followUpCriteria': followUpsBody['followUpCriteria'],
      };
      return _SyncedEntityDownload(
        bundle: bundle,
        householdsLastSynced: householdsBody['lastSyncTime']?.toString(),
        membersLastSynced: membersBody['lastSyncTime']?.toString(),
        followUpsLastSynced: followUpsBody['lastSyncTime']?.toString(),
      );
    } catch (e) {
      debugPrint('[OfflineSyncService] entity download failed: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> _postEntitySlice(
    String path, {
    required List<int> villageIds,
    required String entityKey,
    required bool fullSync,
  }) async {
    final userId = await _auth.userId();
    final deviceId = await _auth.deviceId();
    final since = await _resolveEntityLastSyncTime(
      entityKey,
      fullSync: fullSync,
    );
    final body = <String, dynamic>{
      'villageIds': villageIds,
      if (since != null) 'lastSyncTime': _toOffsetDateTime(since),
      'userId': ?userId,
      'appVersionName': AppVersionInfo.current.versionName,
      'appVersionCode': AppVersionInfo.current.versionCode,
      if (deviceId.isNotEmpty) 'deviceId': deviceId,
      'appType': AppConfig.appType,
      'memberIds': <int>[],
    };
    ConsoleLog.banner('[PayloadDebug] $path\n${body.toString()}');
    final resp = await _api.dio.post<List<int>>(
      path,
      data: body,
      options: Options(responseType: ResponseType.bytes),
    );
    final status = resp.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      debugPrint('[OfflineSyncService] $path HTTP $status');
      return null;
    }
    final bytes = resp.data;
    if (bytes == null || bytes.isEmpty) return <String, dynamic>{};
    final decoded = _maybeDecompress(Uint8List.fromList(bytes));
    final text = utf8.decode(decoded);
    if (text.isEmpty) return <String, dynamic>{};
    final parsed = jsonDecode(text);
    if (parsed is Map<String, dynamic>) return parsed;
    if (parsed is Map) return Map<String, dynamic>.from(parsed);
    return <String, dynamic>{};
  }

  Future<void> _stampEntityCursors(
    _SyncedEntityDownload download, {
    required bool fullSync,
    required DateTime cursorAt,
  }) async {
    Future<void> stampKey(String key, String? lastSyncedWire) async {
      final at = _parseServerLastSyncTime({'lastSyncTime': lastSyncedWire}) ??
          cursorAt;
      if (fullSync) {
        await _syncMeta.stampFull(key, at);
      } else {
        await _syncMeta.stampWarm(key, at);
      }
    }

    await stampKey(_householdsEntityKey, download.householdsLastSynced);
    await stampKey(_membersEntityKey, download.membersLastSynced);
    await stampKey(_followUpsEntityKey, download.followUpsLastSynced);
    if (fullSync) {
      await _syncMeta.stampFull(_entityKey, cursorAt);
    } else {
      await _syncMeta.stampWarm(_entityKey, cursorAt);
    }
  }

  static Uint8List _maybeDecompress(Uint8List raw) {
    // GZIP magic bytes 1F 8B. Server may also return plain JSON when the
    // payload is small enough.
    if (raw.length >= 2 && raw[0] == 0x1F && raw[1] == 0x8B) {
      return Uint8List.fromList(GZipCodec().decode(raw));
    }
    return raw;
  }

  Future<_PersistTotals> _persistBundle(
    Map<String, dynamic> bundle, {
    int? ownerUserId,
    required bool fullSync,
  }) async {
    if (bundle.isEmpty) return const _PersistTotals();

    // ── Phase timing (diagnostic) ────────────────────────────────────────────
    // The persist phase measured ~46 s on a Pixel 10a for 1398 households /
    // 3566 members. Before optimising or building a determinate progress bar,
    // measure where the time actually goes rather than inferring it from log
    // timestamps. Emits one line per phase plus a total.
    final persistWatch = Stopwatch()..start();
    void mark(String phase, [int rows = -1]) {
      if (rows >= 0) {
        debugPrint('[SyncPersist] $phase=$rows');
      }
    }

    // ── Households (Android: ResponseInitialDownload.households) ──────────
    final householdNodes = _listFromAny(bundle, const [
      'households',
      'householdList',
    ]);
    
    // ── Members (Android: ResponseInitialDownload.members / householdMemberLinks) ─
    final memberNodes = _listFromAny(bundle, const [
      'members',
      'memberList',
      'householdMembers',
      'householdMemberLinks',
    ]);

    // Bundle key names vary across spice / offline-service versions. Accept a
    // small set of synonyms and treat any list-typed entry under those keys
    // as the entity list.
    final patientNodes = _listFromAny(bundle, const [
      'patients',
      'patientList',
      'patientDetails',
    ]);
    final followUpNodes = _listFromAny(bundle, const [
      'followUps',
      'follow_ups',
      'followUpList',
    ]);
    debugPrint('[OfflineSyncService] followUpNodes: ${followUpNodes.length} raw items in bundle');
    final immunisationNodes = _listFromAny(bundle, const [
      'immunisations',
      'immunizations',
      'immunisationList',
    ]);
    final assessmentNodes = _listFromAny(bundle, const [
      'assessments',
      'assessmentList',
      'assessmentHistory',
    ]);

    final patients = <Patient>[];
    final programmes = <String, Set<Programme>>{};
    for (final raw in patientNodes) {
      if (raw is! Map) continue;
      final p = Patient.fromApiJson(raw);
      if (p == null) continue;
      patients.add(p);
      programmes[p.id] = _extractProgrammes(raw);
    }

    final followUps = <FollowUpRow>[];
    int followUpDropped = 0;
    for (final raw in followUpNodes) {
      if (raw is! Map) continue;
      final row = _followUpRowFrom(raw);
      if (row != null) {
        followUps.add(row);
      } else {
        followUpDropped++;
      }
    }
    if (followUpDropped > 0) {
      debugPrint('[OfflineSyncService] followUps: dropped $followUpDropped items (missing patientId)');
    }
    final immunisations = <ImmunisationRow>[];
    for (final raw in immunisationNodes) {
      if (raw is! Map) continue;
      final row = _immunisationRowFrom(raw);
      if (row != null) immunisations.add(row);
    }

    final assessments = <AssessmentRow>[];
    for (final raw in assessmentNodes) {
      if (raw is! Map) continue;
      final row = _assessmentRowFrom(raw);
      if (row != null) assessments.add(row);
    }

    // ── Parse households from bundle (Android: ResponseInitialDownload) ────
    final households = <HouseholdEntity>[];

    // Build referenceId → {villageId, subVillageId} BEFORE fromApiJson discards
    // the referenceId field. Member.householdId references the household's
    // referenceId (small internal ID), not the FHIR ID stored as
    // HouseholdEntity.id. We use this map to propagate village data to members
    // whose village_id is absent from the bundle payload.
    final hhRefToVillage = <String, String>{};
    final hhRefToSubVillage = <String, String>{};

    for (final raw in householdNodes) {
      if (raw is! Map) continue;
      final rawMap = Map<String, dynamic>.from(raw);

      final hh = HouseholdEntity.fromApiJson(rawMap);
      final hhFhir = hh.fhirId;
      if (hhFhir != null && hhFhir.isNotEmpty) {
        households.add(hh);
      }

      final ref = raw['referenceId']?.toString();
      if (ref != null && ref.isNotEmpty) {
        final vid = (raw['villageId'] ?? raw['village_id'])?.toString();
        final svid = (raw['subVillageId'] ?? raw['sub_village_id'])?.toString();
        if (vid != null && vid.isNotEmpty) hhRefToVillage[ref] = vid;
        if (svid != null && svid.isNotEmpty) hhRefToSubVillage[ref] = svid;
      }
    }
    debugPrint(
      '[OfflineSyncService] Parsed ${households.length} households from bundle '
      '(${hhRefToVillage.length} with referenceId→village mapping)',
    );

    // ── Parse members from bundle (Android: ResponseInitialDownload) ────────
    final members = <HouseholdMemberEntity>[];
    final ownedMemberIds = <String>{};
    for (final raw in memberNodes) {
      if (raw is! Map) continue;
      var m = HouseholdMemberEntity.fromApiJson(Map<String, dynamic>.from(raw));
      // Need a FHIR id to merge; skip incomplete bundle rows.
      if (m.fhirId == null || m.fhirId!.isEmpty) continue;

      // Enrich village/sub-village from household reference map if missing.
      final hhKey = m.householdReferenceId ?? m.householdFhirId;
      if (hhKey != null) {
        final vid = m.villageId ?? hhRefToVillage[hhKey];
        final svid = m.subVillageId ?? hhRefToSubVillage[hhKey];
        if (vid != m.villageId || svid != m.subVillageId) {
          m = m.copyWithVillage(villageId: vid, subVillageId: svid);
        }
      }

      if (m.shasthyaShebikaId == null) {
        final ssRaw = raw['shasthyaShebikaId']
            ?? raw['shasthyaShebika']?['id']
            ?? raw['ssId'];
        final ssId = ssRaw?.toString();
        if (ssId != null && ssId.isNotEmpty) {
          m = m.copyWithVillage(shasthyaShebikaId: ssId);
        }
      }

      members.add(m);
      if (ownerUserId != null) {
        final skRaw = raw['shasthyaKormiId'];
        final sk = skRaw is int
            ? skRaw
            : (skRaw is num
                ? skRaw.toInt()
                : (skRaw is String ? int.tryParse(skRaw.trim()) : null));
        if (sk == ownerUserId) {
          ownedMemberIds.add(m.fhirId!);
        }
      }
    }
    debugPrint(
      '[OfflineSyncService] Parsed ${members.length} members from bundle '
      '(${ownedMemberIds.length} owned by user $ownerUserId)',
    );
    // Verify household-member linking (by household FHIR id before local FK resolve)
    if (households.isNotEmpty && members.isNotEmpty) {
      final householdFhirIds =
          households.map((h) => h.fhirId).whereType<String>().toSet();
      final linkedMembers = members
          .where((m) =>
              m.householdFhirId != null &&
              householdFhirIds.contains(m.householdFhirId))
          .length;
      final unassignedMembers =
          members.where((m) => m.householdFhirId == null).length;
      debugPrint(
          '[OfflineSyncService] Member-household linking: $linkedMembers linked, '
          '$unassignedMembers unassigned');
    }

    // Persist households and members — Spice merge by fhir_id, keep local PK.
    // Patient bridge runs AFTER merge so patient.id = stable local member id.
    final bridgedPatients = <Patient>[];
    Map<String, String> hhFhirToLocal = {};
    final memberFhirToLocal = <String, String>{};
    if (households.isNotEmpty && _households != null) {
      mark('parse', households.length + members.length);
      _emitPersistProgress(SyncPersistPhase.households, 0, households.length,
          force: true);
      hhFhirToLocal = await _households.upsertManyFromBE(
        households,
        onProgress: (done) => _emitPersistProgress(
            SyncPersistPhase.households, done, households.length),
      );
      mark('households', households.length);
    }
    var persistedMembers = 0;
    var orphanMembers = 0;
    if (members.isNotEmpty && _members != null) {
      if (_households != null) {
        final missingHhFhirIds = <String>{
          for (final m in members)
            if (m.householdFhirId != null &&
                m.householdFhirId!.isNotEmpty &&
                !hhFhirToLocal.containsKey(m.householdFhirId!))
              m.householdFhirId!,
        };
        if (missingHhFhirIds.isNotEmpty) {
          hhFhirToLocal.addAll(
            await _households.fhirToLocalIds(missingHhFhirIds),
          );
        }
      }
      final linkedMembers = <HouseholdMemberEntity>[];
      for (final m in members) {
        String? localHhId = m.householdFhirId != null
            ? hhFhirToLocal[m.householdFhirId!]
            : null;
        if (localHhId == null && m.householdFhirId != null) {
          orphanMembers++;
          continue;
        }
        linkedMembers.add(m.copyWith(householdId: localHhId));
      }
      memberFhirToLocal.addAll(
        await _members.upsertManyFromBE(
          linkedMembers,
          onProgress: (done) => _emitPersistProgress(
            SyncPersistPhase.members,
            done,
            linkedMembers.length,
          ),
        ),
      );
      persistedMembers = linkedMembers.length;
      for (final linked in linkedMembers) {
        final fhir = linked.fhirId;
        if (fhir == null || fhir.isEmpty) continue;
        final localId = memberFhirToLocal[fhir];
        if (localId == null) continue;
        final p = _memberToPatient(linked.copyWith(id: localId));
        if (p != null) bridgedPatients.add(p);
      }
      // members.patient_id must equal the local key the patients row uses, or
      // the household screens (which look programmes/assessments up by it) and
      // getByPatientId() find nothing.
      mark('members+patientBridge', members.length);
      await _members.backfillPatientIds();
      mark('backfillPatientIds');
      debugPrint(
        '[OfflineSyncService] Members persisted: $persistedMembers '
        '($orphanMembers dropped — household FHIR id not resolvable)',
      );
    }

    // A household whose count is below its members on this phone (e.g. the
    // server never received the bump after a member was added) is corrected
    // and queued, so the next push sends the fixed count. Spice runs the same
    // sweep after every pull (OfflineSyncRepository.saveRequestInitialDownload
    // → updateUndercountedHouseholds / …DisabilityHouseholds).
    try {
      final corrected =
          await _households?.queueUndercountedHouseholds() ?? 0;
      if (corrected > 0) {
        debugPrint('[OfflineSyncService] Undercounted households queued: '
            '$corrected count correction(s)');
      }
    } catch (e) {
      debugPrint('[OfflineSyncService] undercount sweep skipped: $e');
    }

    // Always bridge members → patients. Babies created at pregnancy outcome
    // (and any member absent from a non-empty `patients[]` bundle) must still
    // get a `patients` row — SymptomPicker / PatientContextBuilder look there
    // and otherwise show "Patient not found in local database".
    if (bridgedPatients.isNotEmpty) {
      final fromBundle = patients.length;
      final existingIds = patients.map((p) => p.id).toSet();
      var added = 0;
      for (final p in bridgedPatients) {
        final existingIdx = patients.indexWhere((e) => e.id == p.id);
        if (existingIdx >= 0) {
          final cur = patients[existingIdx];
          if ((cur.patientId == null || cur.patientId!.isEmpty) &&
              p.patientId != null &&
              p.patientId!.isNotEmpty) {
            patients[existingIdx] = Patient(
              id: cur.id,
              patientId: p.patientId,
              name: cur.name ?? p.name,
              gender: cur.gender ?? p.gender,
              dob: cur.dob ?? p.dob,
              phone: cur.phone ?? p.phone,
              nationalId: cur.nationalId ?? p.nationalId,
              householdId: cur.householdId ?? p.householdId,
              villageId: cur.villageId ?? p.villageId,
              villageName: cur.villageName ?? p.villageName,
              isActive: cur.isActive ?? p.isActive,
              updatedAt: p.updatedAt ?? cur.updatedAt,
              rawJson: cur.rawJson,
              age: cur.age ?? p.age,
              riskScore: cur.riskScore,
              riskBand: cur.riskBand,
              riskModifier: cur.riskModifier,
              riskReasons: cur.riskReasons,
              riskHintLevel: cur.riskHintLevel,
              riskHintColor: cur.riskHintColor,
              redFlag: cur.redFlag,
              lastVisitAt: cur.lastVisitAt,
              nextDueAt: cur.nextDueAt,
              missedVisitCount: cur.missedVisitCount,
            );
            added++;
          }
          continue;
        }
        if (existingIds.add(p.id)) {
          patients.add(p);
          added++;
        }
      }
      debugPrint(
        '[OfflineSyncService] Bridged $added members→patients '
        '(bundle patients=$fromBundle, total=${patients.length})',
      );
    }

    // ── Programme inference from bundle side-tables ──────────────────────────
    // Every id the bundle might use for a member resolves to that member's
    // local PK — the same value `_memberToPatient` writes as `patients.id`.
    // Keying side tables by a server id instead would hide the row from the
    // worklist, which joins programmes and follow-ups on `patients.id`.
    final memberIdToPatientId = <String, String>{};
    for (final m in members) {
      final localId = memberFhirToLocal[m.fhirId] ?? m.id;
      if (localId.isEmpty || localId == '0') continue;
      for (final alias in [localId, m.id, m.fhirId, m.referenceId, m.patientId]) {
        if (alias == null || alias.isEmpty || alias == '0') continue;
        memberIdToPatientId[alias] = localId;
      }
    }
    void mergeProgramme(String? patientKey, Programme? programme) {
      if (patientKey == null || patientKey.isEmpty || programme == null) {
        return;
      }
      final patientId = memberIdToPatientId[patientKey] ?? patientKey;
      programmes.putIfAbsent(patientId, () => <Programme>{}).add(programme);
    }

    // Pregnancy read models: [PregnancyMahProjection] after MAH sync — not
    // from fetch-all `pregnancyInfos[]` (removed with 3+1 entity pull).

    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;

    const treatmentKeys = [
      'treatmentDetails',
      'treatmentDetailsList',
      'treatments',
    ];
    final hasTreatmentSlice = _bundleHasListKey(bundle, treatmentKeys);
    final treatmentNodes =
        hasTreatmentSlice ? _listFromAny(bundle, treatmentKeys) : const [];
    final treatmentPatientIds = <String>{};
    for (final raw in treatmentNodes) {
      if (raw is! Map) continue;
      final memberKey = JsonRead.firstString(raw, const [
        'patientId',
        'memberId',
        'householdMemberId',
      ]);
      if (memberKey == null || memberKey.isEmpty) continue;
      final patientId = memberIdToPatientId[memberKey] ?? memberKey;
      if (patientId.isEmpty) continue;
      treatmentPatientIds.add(patientId);
    }

    for (final raw in followUpNodes) {
      if (raw is! Map) continue;
      final memberKey = JsonRead.firstString(raw, const [
        'patientId',
        'memberId',
        'householdMemberId',
      ]);
      final encounter = JsonRead.firstString(raw, const [
        'encounterType',
        'encounterName',
      ]);
      mergeProgramme(memberKey, Programme.fromTag(encounter));
      if (raw['isCompleted'] == true) continue;
      final status = JsonRead.firstString(raw, const [
        'patientStatus',
        'currentPatientStatus',
        'referralStatus',
      ]);
      if (!_isOnTreatmentPatientStatus(status)) continue;
      if (memberKey == null || memberKey.isEmpty) continue;
      final patientId = memberIdToPatientId[memberKey] ?? memberKey;
      if (patientId.isNotEmpty) treatmentPatientIds.add(patientId);
    }

    // Upsert patients instead of clear+insert to preserve any existing rows.
    // The upsert handles both new inserts and updates to existing rows.
    mark('programmeInference');
    _emitPersistProgress(SyncPersistPhase.patients, 0, patients.length,
        force: true);
    await _patients.upsertMany(patients);
    final backfilledServerIds =
        await _patients.syncServerPatientIdsFromMembers();
    if (backfilledServerIds > 0) {
      debugPrint(
        '[OfflineSyncService] Backfilled patient_id on $backfilledServerIds '
        'patient row(s) from members.fhir_id',
      );
    }
    mark('patients', patients.length);
    if (programmes.isNotEmpty) {
      _emitPersistProgress(
        SyncPersistPhase.programmes,
        0,
        programmes.length,
        force: true,
      );
      await _programmes.replaceForMany(programmes);
      _emitPersistProgress(
        SyncPersistPhase.programmes,
        programmes.length,
        programmes.length,
        force: true,
      );
    }
    mark('programmes', programmes.length);
    // Remap follow-up patientIds through the member→BRN translation built above
    // so they match the IDs stored in the patients table.
    final remappedFollowUps = followUps.map((row) {
      final mapped = memberIdToPatientId[row.patientId];
      return (mapped != null && mapped != row.patientId)
          ? row.copyWith(patientId: mapped)
          : row;
    }).toList();
    _emitPersistProgress(
        SyncPersistPhase.followUps, 0, remappedFollowUps.length, force: true);
    await _followUps.upsertMany(remappedFollowUps);
    mark('followUps', remappedFollowUps.length);
    await _immunisations.upsertMany(immunisations);
    mark('immunisations', immunisations.length);
    await _assessments.upsertMany(assessments);
    mark('assessments', assessments.length);
    // Referrals, pregnancy episodes, snapshots and treatment presence — several
    // small loops measured together at 10-16 s. Reported as one indeterminate
    // phase rather than faking a count across four unrelated things.
    _emitPersistProgress(SyncPersistPhase.finalising, 0, 0, force: true);

    // CCE: project open follow-up referrals into the `referrals` table.
    final patientById = <String, Patient>{
      for (final p in patients) p.id: p,
    };
    var referralCount = 0;
    if (_referrals != null) {
      final referralRows = <Referral>[];
      for (final fu in remappedFollowUps) {
        final patient = patientById[fu.patientId];
        final mapped = ReferralIngestMapper.fromFollowUp(
          fu,
          householdId: patient?.householdId,
          villageId: patient?.villageId,
        );
        if (mapped != null) referralRows.add(mapped);
      }
      if (referralRows.isNotEmpty) {
        await _referrals.upsertMany(referralRows);
        referralCount = referralRows.length;
        debugPrint(
          '[OfflineSyncService] CCE: ingested $referralCount referrals from followUps',
        );
      }
    }

    // Back-propagate village data via in-memory map (handles rows saved by
    // earlier syncs without enrichment). Idempotent — already-set rows skipped.
    if (_members != null && hhRefToVillage.isNotEmpty) {
      await _members.propagateVillageFromHouseholds(
        hhRefToVillage,
        hhRefToSubVillage: hhRefToSubVillage,
      );
    }

    // SQL JOIN fallback: use households.village_id to fill any remaining
    // member rows with null village_id.
    if (_members != null) {
      await _members.propagateVillageFromHouseholdTable();
    }

    if (_treatmentPresence != null) {
      if (fullSync && hasTreatmentSlice) {
        await _treatmentPresence.clearAll();
        if (treatmentPatientIds.isNotEmpty) {
          await _treatmentPresence
              .upsertAll(treatmentPatientIds, updatedAt: nowMs);
        }
      } else if (fullSync) {
        final prior = await _treatmentPresence.getAll();
        final merged = {...prior, ...treatmentPatientIds};
        debugPrint(
          '[OfflineSyncService] treatment-presence full sync (no slice): '
          'prior=${prior.length} merged=${merged.length}',
        );
        await _treatmentPresence.clearAll();
        if (merged.isNotEmpty) {
          await _treatmentPresence.upsertAll(merged, updatedAt: nowMs);
        }
      } else {
        // Delta bundle only carries patients that changed since `since` —
        // absence means "unchanged", not "no longer on treatment". Merge
        // with prior state so warm/relogin syncs can't silently wipe
        // untouched patients' flags (same defect class _pregnancySnapshot
        // above already guards against, one table over).
        final prior = await _treatmentPresence.getAll();
        final merged = {...prior, ...treatmentPatientIds};
        debugPrint(
          '[OfflineSyncService] treatment-presence delta merge: '
          'prior=${prior.length} thisBundle=${treatmentPatientIds.length} merged=${merged.length}',
        );
        await _treatmentPresence.clearAll();
        if (merged.isNotEmpty) {
          await _treatmentPresence.upsertAll(merged, updatedAt: nowMs);
        }
      }
    }

    mark('tail(referrals/pregnancy/treatment)');
    debugPrint(
      '[SyncPersist] complete '
      'households=${households.length} members=$persistedMembers '
      'patients=${patients.length} programmes=${programmes.length} '
      'followUps=${remappedFollowUps.length} immunisations=${immunisations.length} '
      'assessments=${assessments.length} referrals=$referralCount '
      'pregnancy=from-mah '
      'totalMs=${persistWatch.elapsedMilliseconds}',
    );

    return _PersistTotals(
      patients: patients.length,
      followUps: followUps.length,
      immunisations: immunisations.length,
      assessments: assessments.length,
      households: households.length,
      members: persistedMembers,
      referrals: referralCount,
    );
  }

  /// Map a household member row into the minimum Patient shape the worklist
  /// query selects. The uhis-dev backend treats every household member as a
  /// candidate patient — there is no separate `patients` array in the bundle.
  /// Returns null if the member lacks a usable identifier.
  static Patient? _memberToPatient(HouseholdMemberEntity m) {
    if (m.id.isEmpty) return null;
    // Derive age in years from DOB when available — the JSON bundle never carries
    // a pre-computed `age` field for household members, so without this the
    // patient.age stays null and all age-gated sections show for every member.
    int? ageYears;
    if (m.dob != null) {
      final dob = DateTime.tryParse(m.dob!);
      if (dob != null) {
        final now = DateTime.now();
        ageYears = now.year - dob.year;
        if (now.month < dob.month ||
            (now.month == dob.month && now.day < dob.day)) {
          ageYears--;
        }
        if (ageYears < 0) ageYears = 0;
      }
    }
    return Patient(
      // Stable local member PK — never swap for FHIR (Option A / Spice).
      id: m.id,
      // Server-facing id kept in its own column; `fhir_id` is authoritative
      // because `members.patient_id` mirrors the local key (see backfillPatientIds).
      patientId: m.fhirId ?? m.patientId,
      name: m.name,
      gender: m.gender,
      dob: m.dob,
      phone: m.phone,
      nationalId: m.nationalId,
      householdId: m.householdId,
      // Mirror Android AssessmentEntity: use the sub-village ID as the canonical
      // villageId so that assessment payloads scope to the same granularity that
      // the Android SK's pull request uses (getAllSubVillageIds → [203, 204, 206]).
      // Without this, Flutter tags assessments with the parent village (34) and
      // Android's member-assessment-history pull (scoped to sub-villages) never
      // finds them.
      villageId: m.subVillageId ?? m.villageId,
      villageName: m.subVillageName ?? m.villageName,
      isActive: m.isActive,
      updatedAt: m.updatedAt,
      rawJson: m.rawJson ?? '{}',
      age: ageYears,
    );
  }

  static bool _bundleHasListKey(Map bundle, List<String> keys) {
    for (final k in keys) {
      final v = bundle[k];
      if (v is List) return true;
      if (v is Map &&
          (v['entityList'] is List || v['data'] is List)) {
        return true;
      }
    }
    return false;
  }

  static bool _isOnTreatmentPatientStatus(String? status) {
    if (status == null || status.trim().isEmpty) return false;
    final normalized = status.trim().toLowerCase().replaceAll(' ', '');
    return normalized == 'ontreatment' ||
        normalized == 'patientontreatment' ||
        normalized == 'on_treatment';
  }

  static List _listFromAny(Map bundle, List<String> keys) {
    for (final k in keys) {
      final v = bundle[k];
      if (v is List) return v;
      if (v is Map) {
        if (v['entityList'] is List) return v['entityList'] as List;
        if (v['data'] is List) return v['data'] as List;
      }
    }
    return const [];
  }

  static Set<Programme> _extractProgrammes(Map raw) {
    final out = <Programme>{};
    final diag = raw['diagnosisType'];
    if (diag is List) {
      for (final d in diag) {
        final p = Programme.fromTag(d?.toString());
        if (p != null) out.add(p);
      }
    }
    // Common enrolment markers — server fields vary across versions.
    if (_truthy(raw['isPregnant']) || _truthy(raw['isAncEnrolled'])) {
      out.add(Programme.anc);
    }
    if (_truthy(raw['isNcdEnrolled']) || _truthy(raw['isDiabetic']) ||
        _truthy(raw['isHypertensive'])) {
      out.add(Programme.ncd);
    }
    if (_truthy(raw['isTbEnrolled']) ||
        _truthy(raw['presumptiveTb']) ||
        raw['presumptiveTbNo'] != null) {
      out.add(Programme.tb);
    }
    final age = JsonRead.firstInt(raw, const ['age']);
    if (age != null && age < 5) out.add(Programme.imci);
    return out;
  }

  /// Infer programme from `observations.confirmDiagnosis` in an assessment
  /// history row. The field is a comma-separated string of SNOMED display
  /// terms sent by the UHIS backend when serviceProvided="enrollment".
  static Programme? _inferProgrammeFromObservations(Map<String, dynamic> raw) {
    final obs = raw['observations'];
    if (obs is! Map) return null;
    final diag = obs['confirmDiagnosis']?.toString().toLowerCase() ?? '';
    if (diag.isEmpty) return null;
    if (diag.contains('hypertension') ||
        diag.contains('diabetes') ||
        diag.contains('cardiovascular') ||
        diag.contains('heart disease') ||
        diag.contains('copd') ||
        diag.contains('chronic kidney')) {
      return Programme.ncd;
    }
    if (diag.contains('pregnan') || diag.contains('antenatal') || diag.contains('anc')) {
      return Programme.anc;
    }
    if (diag.contains('tuberculosis') || diag.contains(' tb')) {
      return Programme.tb;
    }
    return null;
  }

  static bool _truthy(Object? v) {
    if (v == null) return false;
    if (v is bool) return v;
    if (v is num) return v != 0;
    final s = v.toString().trim().toLowerCase();
    return s == 'true' || s == 'yes' || s == 'y' || s == '1';
  }

  FollowUpRow? _followUpRowFrom(Map raw) {
    // Android FollowUp.id is Long? — server may return null for newly-created
    // records not yet server-committed. Generate a deterministic synthetic ID
    // so those records are not silently dropped (P3 fix).
    String? id = JsonRead.firstString(raw, const ['id', 'fhirId', 'uuid']);
    final patientId = JsonRead.firstString(raw, const [
      'patientId',
      'memberId',
      'householdMemberId',
      'patientReference',
    ]);
    if (patientId == null) return null;
    if (id == null) {
      // Derive a stable key from (patientId, type, dueDate) so a re-sync
      // produces the same row rather than inserting duplicates.
      final kind = JsonRead.firstString(raw, const ['type', 'followUpType', 'encounterType']);
      final due = JsonRead.firstString(raw, const ['nextFollowUpDate', 'dueDate', 'nextVisitDate']);
      id = 'fu-$patientId-${kind ?? "generic"}-${due ?? "0"}';
    }
    final kind = JsonRead.firstString(raw, const ['type', 'followUpType']);
    final dueAt = JsonRead.epochMillis(raw, const [
      'nextFollowUpDate',
      'dueDate',
      'nextVisitDate',
      'visitDate',
    ]);
    // UHIS/spice close follow-ups with `isCompleted` on CallRegister — not
    // always a dedicated completedAt timestamp. Do not treat encounter
    // `visitDate` as completion (that keeps open tickets wrongly closed or,
    // when missing isCompleted, leaves completed tickets on the open list).
    var completedAt = JsonRead.epochMillis(
        raw, const ['completedAt', 'completedDate']);
    if (completedAt == null && _truthy(raw['isCompleted'])) {
      completedAt = JsonRead.epochMillis(raw, const [
            'updatedAt',
            'calledAt',
          ]) ??
          DateTime.now().millisecondsSinceEpoch;
    }
    final attempts = JsonRead.firstInt(raw, const ['attempts', 'visits']);
    final unsuccessful = JsonRead.firstInt(raw, const [
      'unsuccessfulAttempts',
      'failedAttempts',
    ]);
    final referredSiteId = JsonRead.firstString(raw, const [
      'referredSiteId',
      'referralSiteId',
    ]);
    // Server `type` enum stored verbatim (`REFERRED` / `SCREENED` /
    // `LOST_TO_FOLLOW_UP` / `MEDICAL_REVIEW`). Orthogonal to [kind] which
    // is the risk-scoring bucket.
    final wireType = JsonRead.firstString(raw, const [
      'type',
      'followUpType',
    ])?.toUpperCase();
    final isLost = _truthy(raw['isLostToFollowUp']) ||
        _truthy(raw['lostToFollowUp']) ||
        _truthy(raw['isWrongNumber']) ||
        (kind != null && kind.toLowerCase().contains('lost')) ||
        wireType == 'LOST_TO_FOLLOW_UP';
    final backendId = (raw['id'] as num?)?.toInt();
    final updatedAt = JsonRead.epochMillis(raw, const [
          'updatedAt',
          'updated_at',
        ]) ??
        JsonRead.epochMillis(raw, const ['createdAt', 'created_at']);
    return FollowUpRow(
      id: id,
      patientId: patientId,
      kind: _normaliseFollowUpKind(kind),
      dueAt: dueAt,
      completedAt: completedAt,
      attempts: attempts,
      unsuccessfulAttempts: unsuccessful,
      type: wireType,
      referredSiteId: referredSiteId,
      isLost: isLost,
      backendId: backendId,
      updatedAt: updatedAt,
      rawJson: JsonRead.encode(raw),
    );
  }

  /// Extracts a normalised vitals map from an assessment-history raw JSON row.
  /// The server places clinical values in `observations` (e.g. weight, height,
  /// bp "110/80", bg) which are merged with the top-level row and normalised to
  /// the keys [VitalsRepository.latestFromLocal] reads (`systolic`, `diastolic`,
  /// `weight`, `height`, `bmi`, `temperature`, `glucoseValue`, `spO2`,
  /// `respiratoryRate`). Returns null when no recognisable vital is found.
  @visibleForTesting
  static Map<String, dynamic>? vitalsFromAssessmentRawForTesting(
    Map<String, dynamic> raw,
  ) =>
      _vitalsFromAssessmentRaw(raw);

  static Map<String, dynamic>? _vitalsFromAssessmentRaw(
      Map<String, dynamic> raw) {
    final src = <String, dynamic>{};
    // Primary key used by the assessment-history endpoint.
    for (final key in const ['observations', 'assessmentDetails']) {
      final details = raw[key];
      if (details is Map) {
        for (final e in details.entries) {
          src.putIfAbsent(e.key.toString(), () => e.value);
        }
      }
    }
    // Merge top-level fields as fallback (some backends inline vitals directly).
    for (final e in raw.entries) {
      src.putIfAbsent(e.key, () => e.value);
    }

    double? num_(String key) {
      final v = src[key];
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v);
      return null;
    }

    final vitals = <String, dynamic>{};

    // BP — `bp` arrives as "110/80" slash-string; also handle avgSystolic/avgDiastolic forms.
    final bpStr = src['bp'];
    if (bpStr is String && bpStr.contains('/')) {
      final parts = bpStr.split('/');
      if (parts.length == 2) {
        final s = double.tryParse(parts[0].trim());
        final d = double.tryParse(parts[1].trim());
        if (s != null) src.putIfAbsent('systolic', () => s);
        if (d != null) src.putIfAbsent('diastolic', () => d);
      }
    }
    final sys = num_('avgSystolic') ?? num_('systolicBp') ?? num_('systolic');
    final dia = num_('avgDiastolic') ?? num_('diastolicBp') ?? num_('diastolic');
    if (sys != null) vitals['systolic'] = sys;
    if (dia != null) vitals['diastolic'] = dia;

    // Direct-key matches for VitalsRepository field names.
    for (final key in const [
      'weight', 'height', 'bmi', 'temperature', 'spO2', 'respiratoryRate', 'muac',
    ]) {
      final v = num_(key);
      if (v != null) vitals[key] = v;
    }

    // Haemoglobin — drives ANC anaemia bands in RiskScoringService.
    // 0 means not tested (Spice `takeIf { it > 0 }`): no reading, not Band 1.
    final hb = measuredHemoglobin(num_('hemoglobin') ?? num_('hb'));
    if (hb != null) vitals['hemoglobin'] = hb;

    // Glucose — `bg` is the observations field; also handle longer names.
    final glucose =
        num_('bg') ?? num_('glucoseValue') ?? num_('glucose') ?? num_('bloodGlucose');
    if (glucose != null) vitals['glucoseValue'] = glucose;

    return vitals.isEmpty ? null : vitals;
  }

  static String _normaliseFollowUpKind(String? wire) {
    if (wire == null) return FollowUpKind.generic;
    final w = wire.toLowerCase();
    if (w.contains('ncd')) return FollowUpKind.ncd;
    if (w.contains('screening')) return FollowUpKind.screening;
    if (w.contains('medical')) return FollowUpKind.medicalReview;
    if (w.contains('assessment')) return FollowUpKind.assessment;
    if (w.contains('lost')) return FollowUpKind.lost;
    return FollowUpKind.generic;
  }

  ImmunisationRow? _immunisationRowFrom(Map raw) {
    final id = JsonRead.firstString(raw, const ['id', 'uuid', 'fhirId']);
    if (id == null) return null;
    final patientId =
        JsonRead.firstString(raw, const ['patientId', 'memberId']);
    if (patientId == null) return null;
    return ImmunisationRow(
      id: id,
      patientId: patientId,
      vaccineCode: JsonRead.firstString(
          raw, const ['vaccineCode', 'vaccine', 'antigen']),
      dueAt: JsonRead.epochMillis(raw, const ['dueDate', 'scheduledAt']),
      givenAt: JsonRead.epochMillis(raw, const ['givenAt', 'administeredAt']),
      rawJson: JsonRead.encode(raw),
    );
  }

  AssessmentRow? _assessmentRowFrom(Map raw) {
    final id = JsonRead.firstString(raw, const ['id', 'uuid', 'fhirId']);
    if (id == null) return null;
    final patientId = JsonRead.firstString(raw, const [
      'patientId',
      'memberId',
      'householdMemberId',
    ]);
    if (patientId == null) return null;
    return AssessmentRow(
      id: id,
      patientId: patientId,
      kind: JsonRead.firstString(
          raw, const ['type', 'assessmentType', 'kind']),
      occurredAt: JsonRead.epochMillis(
          raw, const ['occurredAt', 'date', 'assessmentDate']),
      rawJson: JsonRead.encode(raw),
    );
  }

  @visibleForTesting
  Future<int?> syncAssessmentHistoryForTest(List<int> villageIds) =>
      _syncAssessmentHistoryProgrammes(villageIds);

  /// Fetches assessment history and merges `serviceProvided` values into the
  /// local `patient_programmes` table. Also projects open referrals into the
  /// CCE `referrals` table. Called after `_persistBundle` so that the
  /// member→patient ID map is fully built before we do the lookup.
  ///
  /// This supplements the programme extraction done in `_persistBundle` (which
  /// uses `pregnancyInfos`, `treatmentDetails`, and `followUps.encounterType`).
  /// Assessment history provides the most up-to-date service type per member.
  ///
  /// Returns the number of referral rows ingested for [SyncReport.referrals].
  /// Returns the CCE referral count on success (0 or more), or `null` if the
  /// call failed — callers must not advance an incremental cursor on `null`,
  /// since that would skip re-fetching these rows on the next attempt.
  Future<int?> _syncAssessmentHistoryProgrammes(
    List<int> villageIds, {
    DateTime? since,
    bool replaceMahOnFullSync = false,
  }) async {
    if (_members == null) return 0;
    try {
      final items = await _requestAssessmentHistory(
        villageIds: villageIds,
        since: since,
      );
      if (items == null) return null;
      if (items.isEmpty) return 0;

      if (replaceMahOnFullSync) {
        // The old rows are removed where the new ones are written, further
        // down, in one transaction: clearing here left the table empty (and
        // open to a rebuild from the stale cache) until then.
        debugPrint(
          '[OfflineSyncService] full sync — replacing MAH with '
          '${items.length} assessment-history row(s)',
        );
      }

      // Collect unique member IDs and bulk-resolve to patient IDs.
      final memberIds = items
          .map((i) => i.householdMemberId)
          .toSet()
          .toList(growable: false);
      final memberToPatient =
          await _members.patientIdsByMemberIds(memberIds);

      // Group programmes, latest visitDate, and nextFollowUpDate per patientId.
      final newProgrammes = <String, Set<Programme>>{};
      final latestVisitMs = <String, int>{};   // patientId → ms of last visit
      final lastAncVisitMs = <String, int>{};  // patientId → ms of last ANC visit
      final latestPoDeliveryMs = <String, int>{}; // patientId → delivery from PO
      final latestPoVisitMs = <String, int>{}; // patientId → visit ms for PO row
      final followUpRows = <LatestVisitFollowUpRow>[];

      for (final item in items) {
        final patientId = memberToPatient[item.householdMemberId];
        if (patientId == null || patientId.isEmpty) continue;

        // Primary: map serviceProvided tag directly.
        var programme = Programme.fromTag(item.serviceProvided);

        // Fallback: when serviceProvided is "enrollment" or otherwise unmapped,
        // infer the programme from observations.confirmDiagnosis. The UHIS
        // backend sends confirmDiagnosis as a comma-separated string of SNOMED
        // display terms (e.g. "Hypertension, Diabetes mellitus type 2 (disorder)").
        if (programme == null || programme == Programme.unknown) {
          programme = _inferProgrammeFromObservations(item.rawJson);
        }

        if (programme != null && programme != Programme.unknown) {
          newProgrammes
              .putIfAbsent(patientId, () => <Programme>{})
              .add(programme);
        }

        // Track latest visit per patient (assessment history rows are not
        // guaranteed to be in order — take the maximum visitDate).
        final visitMs = item.visitDate.millisecondsSinceEpoch;
        final prev = latestVisitMs[patientId];
        if (prev == null || visitMs > prev) latestVisitMs[patientId] = visitMs;

        // Track latest ANC visit specifically — feeds the pregnancy episode's
        // lastAncVisitDateMs (revisit-interval lock), which otherwise only
        // gets set by a local ANC form submission on this install and is lost
        // whenever the local DB is wiped (logout) and rebuilt from a fresh
        // login sync.
        if (programme == Programme.anc) {
          final prevAnc = lastAncVisitMs[patientId];
          if (prevAnc == null || visitMs > prevAnc) {
            lastAncVisitMs[patientId] = visitMs;
          }
        }

        if (PregnancyDeliverySync.isPregnancyOutcomeType(item.serviceProvided)) {
          final deliveryMs =
              PregnancyDeliverySync.deliveryDateMillisFromMap(item.rawJson);
          if (deliveryMs != null &&
              PregnancyDeliverySync.isWithinPostpartumWindow(deliveryMs)) {
            final prevVisit = latestPoVisitMs[patientId];
            if (prevVisit == null || visitMs >= prevVisit) {
              latestPoVisitMs[patientId] = visitMs;
              latestPoDeliveryMs[patientId] = deliveryMs;
            }
          }
        }

        followUpRows.add(LatestVisitFollowUpRow(
          patientId: patientId,
          visitDate: item.visitDate,
          nextFollowUpDate: item.nextFollowUpDate,
        ));
      }

      // Latest visit only — null follow-up on that visit clears the due date
      // (never fall back to an older assessment's nextFollowUpDate).
      final resolvedFollowUps = LatestVisitFollowUp.resolve(rows: followUpRows);
      final nextFollowUpMs = <String, int>{
        for (final e in resolvedFollowUps.entries)
          if (e.value != null) e.key: e.value!,
      };
      final clearNextDueIds = <String>{
        for (final e in resolvedFollowUps.entries)
          if (e.value == null) e.key,
      };

      // Merge programmes into patient_programmes — add, never remove.
      final existingProgrammes =
          await _programmes.programmesForMany(newProgrammes.keys.toList());
      final programmesToWrite = <String, Set<Programme>>{};
      for (final entry in newProgrammes.entries) {
        final existing = existingProgrammes[entry.key] ?? const <Programme>{};
        final merged = {...existing, ...entry.value};
        if (merged.length > existing.length) {
          programmesToWrite[entry.key] = merged;
        }
      }
      await _programmes.replaceForMany(programmesToWrite);
      final progUpdated = programmesToWrite.length;

      // Seed last_visit_at / next_due_at from assessment history. When the
      // latest visit has no follow-up date, explicitly clear next_due_at —
      // patchVisitTiming otherwise leaves the prior value unchanged.
      final timingPatches = <PatientVisitTimingPatch>[
        for (final pid in latestVisitMs.keys)
          PatientVisitTimingPatch(
            patientId: pid,
            lastVisitAt: latestVisitMs[pid],
            nextDueAt:
                clearNextDueIds.contains(pid) ? null : nextFollowUpMs[pid],
            clearNextDueAt: clearNextDueIds.contains(pid),
          ),
      ];
      await _patients.patchVisitTimingMany(timingPatches);
      final schedUpdated = timingPatches.length;

      if (clearNextDueIds.isNotEmpty) {
        final removed = await _followUps
            .deleteHistorySeededForPatients(clearNextDueIds.toList());
        if (removed > 0) {
          debugPrint(
            '[OfflineSyncService] cleared $removed hist-fu follow-up(s) '
            'for ${clearNextDueIds.length} patient(s) with null latest follow-up',
          );
        }
      }

      // Seed lastAncVisitDateMs onto the patient's open pregnancy episode so
      // the ANC revisit-interval lock (symptom_picker_screen.dart) survives a
      // logout/relogin cycle, not just the current install's local form
      // submissions. Only writes when an episode is already open — if none
      // is open, ANC is locked by !isPW regardless, so there's nothing to
      // seed (and we must not fabricate a new episode just for this date).
      // Never regresses an already-newer local value (e.g. a visit submitted
      // today, ahead of what a delta assessment-history pull returns).
      int ancDateSeeded = 0;
      if (_pregnancyEpisode != null && lastAncVisitMs.isNotEmpty) {
        ancDateSeeded =
            await _pregnancyEpisode.seedLastAncVisitDates(lastAncVisitMs);
        if (ancDateSeeded > 0) {
          debugPrint(
            '[OfflineSyncService] seeded lastAncVisitDateMs for $ancDateSeeded patient(s) from assessment history',
          );
        }
      }

      int poDeliverySeeded = 0;
      if (_pregnancyEpisode != null) {
        for (final entry in latestPoDeliveryMs.entries) {
          await _pregnancyEpisode.applyDeliveryFromAssessmentHistory(
            patientId: entry.key,
            deliveryDateMillis: entry.value,
          );
          poDeliverySeeded++;
        }
        if (poDeliverySeeded > 0) {
          debugPrint(
            '[OfflineSyncService] closed/refreshed postpartum episode for '
            '$poDeliverySeeded patient(s) from PO assessment history',
          );
        }
      }

      // P3: Synthesise FollowUpRow entries from assessment-history nextFollowUpDate
      // so the follow_ups table is populated even when the bulk-sync bundle
      // contains no followUps (e.g. for NCD patients whose open follow-up was not
      // yet included in the bundle). Mirrors Android's behaviour: every assessment
      // with a scheduled nextVisitDate creates/updates a follow-up record.
      // Uses a deterministic id keyed on (patientId, programme, dueDate) so
      // re-syncing is idempotent.
      final historyFollowUps = <FollowUpRow>[];
      for (final pid in nextFollowUpMs.keys) {
        final dueAt = nextFollowUpMs[pid]!;
        final programme = newProgrammes[pid]?.firstOrNull?.name ?? 'generic';
        historyFollowUps.add(FollowUpRow(
          id: 'hist-fu-$pid-$programme',
          patientId: pid,
          kind: _normaliseFollowUpKind(programme),
          dueAt: dueAt,
          rawJson: '{"source":"assessment-history"}',
        ));
      }
      if (historyFollowUps.isNotEmpty) {
        await _followUps.upsertMany(historyFollowUps);
        debugPrint(
          '[OfflineSyncService] P3: seeded ${historyFollowUps.length} follow-up rows from assessment history',
        );
      }

      // Write an encounter row for every assessment-history item, not just
      // ones carrying extractable vitals (NCD/ANC/PNC have BP/weight etc. --
      // Eye Care/Cataract and other vitals-less programmes do not). Vitals
      // are an optional enrichment (VitalsRepository's own
      // recentWithVitalsForPatient already filters on vitals_json being
      // non-null/non-empty, so a null here is invisible to it), never a
      // gate on the row's existence -- gating on vitals meant the
      // `encounters` table never reflected a vitals-less visit at all once
      // synced, silently breaking anything keyed off `encounters.id` for
      // that visit (e.g. TeleconsultHistorySection's encounter_id join for a
      // Shukhee call booked from an Eye Care visit).
      int encounterRowsWritten = 0;
      // client-minted draft id -> the server's own FHIR Encounter id for the
      // same visit, collected below whenever findPendingDraftId reconciles
      // one -- fed to _attachPendingFhirEncounterIds afterward so a Shukhee
      // Call Logs row for that same visit can have its FHIR id durably
      // attached server-side (see that method's doc comment).
      final draftToServerEncounterId = <String, String>{};
      if (_encounterDao != null) {
        final encounterDao = _encounterDao;
        final encounterRows = <EncounterRow>[];
        for (final item in items) {
          final patientId = memberToPatient[item.householdMemberId];
          if (patientId == null || patientId.isEmpty) continue;
          final vitals = _vitalsFromAssessmentRaw(item.rawJson);
          final programme = (item.serviceProvided ?? 'assessment').toLowerCase();
          // Reconcile onto a matching local draft's own id when one exists,
          // so anything already anchored to that client-minted id (e.g. a
          // Shukhee Call Logs row's encounter_id) doesn't go stale the
          // moment this device syncs -- see EncounterDao.findPendingDraftId.
          final draftId = await encounterDao.findPendingDraftId(
            patientId: patientId,
            programme: programme,
            around: item.visitDate,
          );
          if (draftId != null) {
            draftToServerEncounterId[draftId] = item.encounterId;
          }
          encounterRows.add(EncounterRow(
            id: draftId ?? item.encounterId,
            patientId: patientId,
            programme: programme,
            startedAt: item.visitDate.millisecondsSinceEpoch,
            completedAt: item.visitDate.millisecondsSinceEpoch,
            status: EncounterStatus.synced,
            syncStatus: SyncStatus.synced,
            serverVisitId: draftId != null ? item.encounterId : null,
            vitalsJson: vitals == null ? null : jsonEncode(vitals),
          ));
        }
        if (encounterRows.isNotEmpty) {
          await encounterDao.upsertMany(encounterRows);
          encounterRowsWritten = encounterRows.length;
        }
      }
      if (draftToServerEncounterId.isNotEmpty) {
        await _encounterAttach?.attachAll(draftToServerEncounterId);
      }

      // Write assessment rows keyed by FHIR patient ID so AssessmentDao queries
      // by patientId resolve correctly (assessment history uses numeric
      // householdMemberId; the bulk-sync bundle may use a different field).
      // Fall back to householdMemberId itself when the lookup fails — a row
      // stored under the member's own ID is better than silently dropping it;
      // the screen's local-assessment query can still find it via that key.
      final assessmentRows = <AssessmentRow>[];
      for (final item in items) {
        final patientId =
            memberToPatient[item.householdMemberId] ?? item.householdMemberId;
        if (patientId.isEmpty) continue;
        assessmentRows.add(AssessmentRow(
          id: item.encounterId,
          patientId: patientId,
          kind: item.serviceProvided,
          occurredAt: item.visitDate.millisecondsSinceEpoch,
          rawJson: jsonEncode(item.rawJson),
        ));
      }
      if (assessmentRows.isNotEmpty) {
        await _assessments.upsertMany(assessmentRows);
      }

      await _assessmentHistoryWriter?.upsertFromHistoryItems(
        items,
        replaceAll: replaceMahOnFullSync,
      );
      if (replaceMahOnFullSync) {
        // Pending visits live in local_assessments, not server history — restore
        // them into MAH before post-sync/dashboard so KPIs are not briefly empty.
        await _assessmentHistoryWriter?.rebuildFromLocalAssessments();
      }

      final projection = _pregnancyMahProjection;
      if (projection != null) {
        if (replaceMahOnFullSync) {
          await projection.rebuildAllAndProject();
        } else {
          final memberLocalIds = memberToPatient.values
              .map(int.tryParse)
              .whereType<int>()
              .toSet()
              .toList();
          if (memberLocalIds.isNotEmpty) {
            await projection.rebuildMembersAndProject(memberLocalIds);
          }
        }
      }

      // CCE: open referred visits → local referrals table (dedupe by encounter).
      var referralCount = 0;
      if (_referrals != null) {
        final referralRows = <Referral>[];
        final seen = <String>{};
        for (final item in items) {
          final patientId = memberToPatient[item.householdMemberId];
          if (patientId == null || patientId.isEmpty) continue;
          final mapped = ReferralIngestMapper.fromAssessmentHistory(
            item,
            patientId: patientId,
          );
          if (mapped == null) continue;
          if (!seen.add(mapped.id)) continue;
          referralRows.add(mapped);
        }
        if (referralRows.isNotEmpty) {
          await _referrals.upsertMany(referralRows);
          referralCount = referralRows.length;
        }
      }

      debugPrint(
        '[SyncPersist] assessmentHistory=${items.length} '
        'programmes=$progUpdated visitSchedule=$schedUpdated '
        'encounters=$encounterRowsWritten assessments=${assessmentRows.length} '
        'referrals=$referralCount',
      );
      return referralCount;
    } catch (e) {
      debugPrint(
        '[OfflineSyncService] assessment-history programme sync failed: $e',
      );
      return null;
    }
  }

  /// Best-effort: for every visit this sync pass just reconciled onto its
  /// original client-minted id ([draftToServerEncounterId], keyed by that
  /// draft id -> the server's own FHIR Encounter id), durably attaches the
  /// FHIR id onto that visit's local Shukhee Call Logs row, if any
  /// ([ShukheeEncounterAttachService.attachAll]).
  ///
  /// This is a redundant catch-up path: `OfflinePushService`/
  /// `AssessmentRepository`'s push+poll normally attaches this far sooner
  /// (seconds after the visit, not on the next full sync) -- see
  /// `ShukheeEncounterAttachService.attachForVisit`. This one covers a call
  /// whose push/poll never ran on this device (offline for a long stretch,
  /// or synced in from a different device).
  ///
  /// Test-only entry point -- lets a test exercise this step directly
  /// against a real in-memory `CallLogHistoryDao` + a scripted
  /// `ShukheeEncounterLinkClient`, without needing to mock the full
  /// assessment-history HTTP fetch this is normally reached through. Same
  /// pattern as `AppDatabase.forTesting`.
  @visibleForTesting
  Future<void> attachPendingFhirEncounterIdsForTest(
    Map<String, String> draftToServerEncounterId,
  ) =>
      _encounterAttach?.attachAll(draftToServerEncounterId) ?? Future.value();

  /// Calls `POST /spice-service/static-data/user-data`, extracts village IDs
  /// and the user's FHIR Practitioner ID, persists both, and returns the list.
  /// Returns an empty list if the endpoint fails or returns no villages.
  ///
  /// Android MetaDataResponse.userProfile.fhirId mirrors ProvanceDto.userId —
  /// storing it here prevents HAPI-1094 Practitioner/numericId not found.
  Future<List<int>> _fetchAndSaveVillageIds() async {
    try {
      final resp = await _api.dio.post(Endpoints.staticUserData);
      final data = resp.data;
      Map<String, dynamic> entity;
      if (data is Map && data['entity'] is Map) {
        entity = Map<String, dynamic>.from(data['entity'] as Map);
      } else if (data is Map) {
        entity = Map<String, dynamic>.from(data);
      } else {
        return const [];
      }

      // Log entity top-level keys so we can identify org FHIR ID field name.
      debugPrint('[OfflineSyncService] entity keys: ${entity.keys.toList()}');

      // Persist FHIR Practitioner ID from userProfile so provenance.userId
      // references a real Practitioner resource (mirrors Android saveFhirId()).
      final userProfile = entity['userProfile'];
      if (userProfile is Map) {
        debugPrint('[OfflineSyncService] userProfile keys: ${userProfile.keys.toList()}');
        final fhirId = userProfile['fhirId'] as String?;
        if (fhirId != null && fhirId.isNotEmpty) {
          await _auth.saveUserFhirId(fhirId);
          debugPrint('[OfflineSyncService] Saved userFhirId: $fhirId');
        }
      }

      // Persist FHIR Organization ID (mirrors Android healthFacility.fhirId →
      // SecuredPreference.ORGANIZATION_FHIR_ID). Try common response key names.
      String? orgFhirId;
      for (final key in const [
        'defaultHealthFacility',
        'healthFacility',
        'organization',
        'facility',
      ]) {
        final fac = entity[key];
        if (fac is Map) {
          debugPrint('[OfflineSyncService] $key keys: ${fac.keys.toList()}');
          final fid = fac['fhirId'] as String? ?? fac['fhir_id'] as String?;
          if (fid != null && fid.isNotEmpty) {
            orgFhirId = fid;
            debugPrint('[OfflineSyncService] orgFhirId from $key.fhirId: $fid');
            break;
          }
        }
      }
      // Fallback: iterate healthFacilities list for isDefault=true.
      if (orgFhirId == null) {
        final facilities = entity['healthFacilities'];
        if (facilities is List) {
          debugPrint('[OfflineSyncService] healthFacilities count: ${facilities.length}');
          for (final fac in facilities) {
            if (fac is! Map) continue;
            final isDefault = fac['isDefault'] == true || fac['isDefault'] == 1;
            debugPrint('[OfflineSyncService] facility id=${fac['id']} fhirId=${fac['fhirId']} isDefault=$isDefault');
            if (isDefault) {
              final fid = fac['fhirId'] as String?;
              if (fid != null && fid.isNotEmpty) {
                orgFhirId = fid;
                debugPrint('[OfflineSyncService] orgFhirId from healthFacilities[default].fhirId: $fid');
                break;
              }
            }
          }
          if (orgFhirId == null && facilities.isNotEmpty) {
            final first = facilities.first;
            if (first is Map) {
              final fid = first['fhirId'] as String?;
              if (fid != null && fid.isNotEmpty) {
                orgFhirId = fid;
                debugPrint('[OfflineSyncService] orgFhirId from healthFacilities[0].fhirId: $fid');
              }
            }
          }
        }
      }
      if (orgFhirId != null) {
        await _auth.saveOrganizationFhirId(orgFhirId);
      } else {
        debugPrint('[OfflineSyncService] WARNING: orgFhirId not found — entity keys: ${entity.keys.toList()}');
      }

      // Android MetaRepository.saveHealthFacilityInDb — keep spinner data
      // fresh when this path fetches user-data without UserHierarchyService.
      final facilitiesDao = _healthFacilities;
      if (facilitiesDao != null) {
        try {
          final n = await facilitiesDao.replaceFromUserDataEntity(entity);
          debugPrint(
            '[OfflineSyncService] Saved $n health facilities for referral spinner',
          );
        } on Object catch (e) {
          debugPrint(
            '[OfflineSyncService] health facilities persist failed: $e',
          );
        }
      }

      // Mirror Android MetaRepository: use sub-villages nested within
      // shasthyaShebikas (most specific scope) before falling back to the
      // top-level subVillages list or village IDs.
      List<int> extractSubVillageIds(dynamic raw) => (raw is List)
          ? raw
              .whereType<Map>()
              .map((m) {
                final id = m['id'];
                if (id is int) return id;
                if (id is num) return id.toInt();
                if (id is String) return int.tryParse(id);
                return null;
              })
              .whereType<int>()
              .toList()
          : const <int>[];

      // 1. shasthyaShebikas[].subVillages — SK's specific area
      final ssRaw = entity['shasthyaShebikas'];
      final ssSubIds = (ssRaw is List)
          ? ssRaw
              .whereType<Map>()
              .expand((ss) => extractSubVillageIds(ss['subVillages']))
              .toList()
          : const <int>[];

      // 2. Top-level subVillages
      final topSubIds = extractSubVillageIds(entity['subVillages']);

      // 3. Top-level villages (broadest, last resort)
      final villageIds = extractSubVillageIds(entity['villages']);

      final ids = ssSubIds.isNotEmpty
          ? ssSubIds
          : (topSubIds.isNotEmpty ? topSubIds : villageIds);

      debugPrint(
          '[OfflineSyncService] static-data village candidates: '
          'ssSubIds=${ssSubIds.length} topSubIds=${topSubIds.length} '
          'villageIds=${villageIds.length} → using ${ids.length}');

      if (ids.isNotEmpty) {
        await _auth.saveLinkedVillageIds(ids);
        debugPrint('[OfflineSyncService] Fetched ${ids.length} sub-village IDs from static-data fallback');
      }

      // Extract SS worker IDs (shasthyaShebikas[].id) — cached for read-time
      // caseload views. Never used to filter what the sync stores.
      final ssWorkerIds = (ssRaw is List)
          ? ssRaw
              .whereType<Map>()
              .map((ss) {
                final id = ss['id'];
                if (id is int) return id;
                if (id is num) return id.toInt();
                if (id is String) return int.tryParse(id);
                return null;
              })
              .whereType<int>()
              .toList()
          : const <int>[];
      if (ssWorkerIds.isNotEmpty) {
        await _auth.saveSsWorkerIds(ssWorkerIds);
        debugPrint('[OfflineSyncService] Saved ${ssWorkerIds.length} SS worker IDs: $ssWorkerIds');
      }

      return ids;
    } catch (e) {
      debugPrint('[OfflineSyncService] static-data fallback failed: $e');
      return const [];
    }
  }

  /// Fetches the offline-sync member-assessment-history list.
  ///
  /// Wraps `POST /offline-service/offline-sync/member-assessment-history`.
  /// Mirrors the Android reference contract (`OfflineSyncRepository
  /// .fetchMemberAssessmentHistory`): the request scopes by [villageIds] for
  /// CHW users and falls back to the logged-in user's assigned villages so
  /// the call site does not have to remember to thread them through.
  ///
  /// Returns an empty list (rather than throwing) on transport failure so a
  /// flaky cell connection cannot blank the Service-History tab while the
  /// local SQLite cache still holds usable data. Sync needs to tell the two
  /// apart and uses [_requestAssessmentHistory].
  Future<List<AssessmentHistoryItem>> fetchAssessmentHistory({
    List<int>? villageIds,
    String? memberId,
    DateTime? since,
  }) async =>
      await _requestAssessmentHistory(villageIds: villageIds, since: since) ??
      const [];

  /// [fetchAssessmentHistory], but null when the request failed.
  Future<List<AssessmentHistoryItem>?> _requestAssessmentHistory({
    List<int>? villageIds,
    DateTime? since,
  }) async {
    var villages = villageIds;
    if (villages == null || villages.isEmpty) {
      villages = await _auth.villageIds();
    }
    if (villages.isEmpty) return const [];
    // Dedupe — `villageIds()` can return duplicates when sub-village + village
    // IDs collapse to the same numeric scope. Backend treats `[26, 26]` and
    // `[26]` the same but the duplicate is noise on the wire.
    final scope = villages.toSet().toList();

    final userId = await _auth.userId();
    final deviceId = await _auth.deviceId();

    // NOTE: `memberId` is intentionally omitted from the request body even when
    // the caller passes one. Spice-side member-history filter keys on the
    // numeric internal id, not the FHIR id we hold on the client, so a
    // memberId in the body silently excludes every row. The endpoint already
    // scopes by `villageIds`; we filter to the requested member client-side
    // via [_filterHistoryForMember] in the calling repository.
    if (userId == null) {
      debugPrint('[OfflineSyncService] WARNING: userId is null for assessment-history request');
    }
    final body = <String, dynamic>{
      'appType': AppConfig.appType,
      'villageIds': scope,
      if (since != null) 'lastSyncTime': _toOffsetDateTime(since),
      'userId': ?userId,
      'appVersionName': AppVersionInfo.current.versionName,
      'appVersionCode': AppVersionInfo.current.versionCode,
      if (deviceId.isNotEmpty) 'deviceId': deviceId,
      'memberIds': <int>[],
    };
    ConsoleLog.banner('[PayloadDebug] assessment-history\n${body.toString()}');

    try {
      final resp = await _api.dio.post(
        Endpoints.offlineSyncMemberAssessmentHistory,
        data: body,
      );
      final status = resp.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        debugPrint(
          '[OfflineSyncService] member-assessment-history HTTP $status',
        );
        return null;
      }
      final data = resp.data;
      debugPrint('[OfflineSyncService] member-assessment-history raw response keys=${data is Map ? data.keys.toList() : "list"} totalCount=${data is Map ? data["totalCount"] : "n/a"}');
      final raw = _extractHistoryList(data);
      final items = <AssessmentHistoryItem>[];
      for (final row in raw) {
        if (row is! Map) continue;
        final item =
            AssessmentHistoryItem.fromJson(Map<String, dynamic>.from(row));
        if (item != null) items.add(item);
      }
      items.sort((a, b) => b.visitDate.compareTo(a.visitDate));
      debugPrint(
        '[OfflineSyncService] member-assessment-history villages=$scope rawRows=${raw.length} parsed=${items.length}',
      );
      return items;
    } catch (e) {
      debugPrint('[OfflineSyncService] member-assessment-history failed: $e');
      return null;
    }
  }

  /// The endpoint sometimes returns a bare list, sometimes wraps it in
  /// `{ entity: [...] }` / `{ entityList: [...] }` / `{ data: [...] }` — the
  /// spice envelope conventions leak through. Tolerate all three.
  static List<dynamic> _extractHistoryList(Object? body) {
    if (body is List) return body;
    if (body is Map) {
      for (final key in const ['entity', 'entityList', 'data']) {
        final v = body[key];
        if (v is List) return v;
      }
    }
    return const [];
  }

  @override
  void dispose() {
    _progressController.close();
    super.dispose();
  }
}

class _SyncedEntityDownload {
  _SyncedEntityDownload({
    required this.bundle,
    this.householdsLastSynced,
    this.membersLastSynced,
    this.followUpsLastSynced,
  });

  final Map<String, dynamic> bundle;
  final String? householdsLastSynced;
  final String? membersLastSynced;
  final String? followUpsLastSynced;

  DateTime get cursorAt {
    DateTime? max;
    for (final wire in [
      householdsLastSynced,
      membersLastSynced,
      followUpsLastSynced,
    ]) {
      final parsed = OfflineSyncService._parseServerLastSyncTime(
        {'lastSyncTime': wire},
      );
      if (parsed != null && (max == null || parsed.isAfter(max))) {
        max = parsed;
      }
    }
    return max ?? DateTime.now().toUtc();
  }
}

class _PersistTotals {
  const _PersistTotals({
    this.patients = 0,
    this.followUps = 0,
    this.immunisations = 0,
    this.assessments = 0,
    this.households = 0,
    this.members = 0,
    this.referrals = 0,
  });

  final int patients;
  final int followUps;
  final int immunisations;
  final int assessments;
  final int households;
  final int members;
  final int referrals;

  _PersistTotals copyWith({
    int? patients,
    int? followUps,
    int? immunisations,
    int? assessments,
    int? households,
    int? members,
    int? referrals,
  }) =>
      _PersistTotals(
        patients: patients ?? this.patients,
        followUps: followUps ?? this.followUps,
        immunisations: immunisations ?? this.immunisations,
        assessments: assessments ?? this.assessments,
        households: households ?? this.households,
        members: members ?? this.members,
        referrals: referrals ?? this.referrals,
      );
}

