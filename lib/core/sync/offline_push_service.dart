import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../api/endpoints.dart';
import '../auth/auth_repository.dart';
import '../config/app_config.dart';
import '../version/app_version_info.dart';
import '../constants/app_strings.dart';
import '../db/household_dao.dart';
import '../db/local_assessment_dao.dart';
import '../db/member_dao.dart';
import '../debug/console_log.dart';
import '../models/provance_dto.dart';
import 'shukhee_encounter_attach_service.dart';
import 'sync_activity.dart';
import '../../features/patient/followup_call_service.dart';
import '../../features/household/enrollment/household_wire_builder.dart';
import '../auth/user_hierarchy_service.dart';

/// Pending-row counts shown on the Offline Sync screen (Spice parity).
///
/// [followUps] is distinct follow-ups that still have unsynced call logs
/// (`follow_up_calls.is_synced = 0`), not ticket `sync_status` alone.
class OfflinePushCounts {
  const OfflinePushCounts({
    this.households = 0,
    this.members = 0,
    this.assessments = 0,
    this.followUps = 0,
    this.failed = 0,
  });

  final int households;
  final int members;
  final int assessments;
  final int followUps;

  /// Households + members + assessments the server rejected on a prior
  /// attempt (`sync_status == 'Failed'`) — excluded from [total] since a
  /// Manual/Initial sync is the only thing that will retry them (see
  /// `includeFailed` on the various DAOs' unsynced queries), and the SK
  /// should see this as a distinct "stuck, needs a manual retry" signal
  /// rather than it silently vanishing from the ordinary pending count.
  final int failed;

  int get total => households + members + assessments + followUps;

  bool get isEmpty => total == 0 && failed == 0;
}

/// Outcome of [OfflinePushService.pushAll].
class OfflinePushResult {
  const OfflinePushResult({
    required this.success,
    this.message,
    this.requestId,
    this.hadWork = false,
  });

  final bool success;
  final String? message;
  final String? requestId;

  /// False when there was nothing to post (caller may still warm-pull).
  final bool hadWork;
}

enum _PushPollResult {
  success,
  failed,
  inProgress,

  /// The status reply named nothing: the server holds no record of the batch.
  unknownToServer,
}

/// Batch verdict plus the per-assessment breakdown, keyed by the numeric
/// `referenceId` the server echoes for each entity.
class _PushPollOutcome {
  const _PushPollOutcome({
    required this.overall,
    required this.assessmentStatus,
    this.assessmentFhirId = const {},
    this.followUpFailed = false,
  });

  final _PushPollResult overall;
  final Map<int, String> assessmentStatus;

  /// Resolved FHIR id per `referenceId`, only present for entries that
  /// reported `status == 'Success'` with a real `fhirId` -- fed to
  /// `ShukheeEncounterAttachService.attachForVisit` at the call site so a
  /// Shukhee call/prescription made from this visit gets its durable
  /// server-side attach within one poll round-trip, not the next full sync.
  final Map<int, String> assessmentFhirId;

  /// True when any `FollowUp` entity in this request finished as Failed.
  final bool followUpFailed;
}

/// Spice-style Manual Offline Sync: one `offline-sync/create` for all pending
/// households, standalone members, assessments and follow-ups, then status
/// poll to stamp `fhir_id` / Success without duplicating local rows.
class OfflinePushService extends ChangeNotifier {
  OfflinePushService({
    required ApiClient api,
    required AuthRepository auth,
    required HouseholdDao households,
    required MemberDao members,
    required LocalAssessmentDao assessments,
    FollowUpCallService? followUpCalls,
    // Durably attaches a visit's FHIR Encounter id onto its local Shukhee
    // Call Logs row the moment this push's poll resolves it -- see
    // ShukheeEncounterAttachService.attachForVisit.
    ShukheeEncounterAttachService? encounterAttach,
    HouseholdWireBuilder? wireBuilder,
    // Village / sub-village names for the payload (rows pulled from the
    // server can hold none) — see HouseholdWireBuilder.names.
    UserHierarchyService? hierarchy,
  })  : _api = api,
        _auth = auth,
        _households = households,
        _members = members,
        _assessments = assessments,
        _followUpCalls = followUpCalls,
        _encounterAttach = encounterAttach,
        _wireBuilderOverride = wireBuilder,
        _hierarchy = hierarchy;

  final ApiClient _api;
  final AuthRepository _auth;
  final HouseholdDao _households;
  final MemberDao _members;
  final LocalAssessmentDao _assessments;
  final FollowUpCallService? _followUpCalls;
  final ShukheeEncounterAttachService? _encounterAttach;
  final HouseholdWireBuilder? _wireBuilderOverride;
  final UserHierarchyService? _hierarchy;

  /// Same builder the first enrollment push uses — one source of truth.
  /// Made once per push, so village names are a snapshot of that moment.
  HouseholdWireBuilder _newWire() =>
      _wireBuilderOverride ??
      HouseholdWireBuilder.fromFormConfig(
        names: _hierarchy == null
            ? VillageNames.none
            : VillageNames.fromHierarchy(_hierarchy),
      );

  /// Cross-caller lock so assessment auto-sync and enrollment do not race.
  static bool isPushInFlight = false;

  bool _running = false;
  bool get isRunning => _running;

  double _progress = 0;
  double get progress => _progress;

  OfflinePushCounts _counts = const OfflinePushCounts();
  OfflinePushCounts get counts => _counts;

  Future<OfflinePushCounts> refreshCounts() async {
    final hh = await _households.getUnsyncedCount();
    final mem = await _members.getUnsyncedCount();
    final assess = await _assessments.getUnsyncedCount();
    var follow = 0;
    try {
      follow = await _followUpCalls?.pendingPushCount() ?? 0;
    } catch (_) {}
    final failedHh = await _households.getFailedCount();
    final failedMem = await _members.getFailedCount();
    final failedAssess = await _assessments.getFailedCount();
    _counts = OfflinePushCounts(
      households: hh,
      members: mem,
      assessments: assess,
      followUps: follow,
      failed: failedHh + failedMem + failedAssess,
    );
    notifyListeners();
    return _counts;
  }

  /// Push every pending entity in one create request (Spice ManualSync).
  Future<OfflinePushResult> pushAll({
    String syncMode = 'ManualSync',
  }) async {
    if (!_auth.hasSessionCredentials) {
      debugPrint('[OfflinePush] blocked — no auth token/session credentials');
      return OfflinePushResult(
        success: false,
        message: OfflineSyncStrings.notAuthenticated,
      );
    }
    if (_running ||
        isPushInFlight ||
        SyncActivity.householdMemberPushInFlight ||
        SyncActivity.assessmentPushInFlight ||
        SyncActivity.pullInFlight) {
      return OfflinePushResult(
        success: false,
        message: OfflineSyncStrings.syncAlreadyInProgress,
      );
    }

    _running = true;
    isPushInFlight = true;
    SyncActivity.householdMemberPushInFlight = true;
    _progress = 0;
    notifyListeners();

    try {
      await _households.resetStuckInProgress();
      await _members.resetStuckInProgress();
      await _assessments.resetStuckInProgress();

      // Manual / Initial sync also retries prior HTTP failures (a household
      // or member the server rejected doesn't otherwise have any way back
      // into these queries — see LocalAssessmentDao's identical convention).
      final includeFailed =
          syncMode == 'ManualSync' || syncMode == 'InitialSync';

      // After an offline cold start the hierarchy is only on disk; without it
      // pulled households (which carry no names) would go out with village ''.
      // Also refreshes a profile saved before supervisorId (peerSupervisorId).
      await _hierarchy?.loadForPush();
      final wire = _newWire();
      final unsyncedHouseholds =
          await _households.getUnsynced(includeFailed: includeFailed);
      final nestedMemberIds = <String>[];
      final householdPayloads = <Map<String, dynamic>>[];
      // The txn_id each row went out with, so the status poll can tell a row
      // edited while this push was in flight (see MemberDao.updateFhirId).
      final sentTxnIds = _SentTxnIds();

      final userId = await _auth.userId() ?? 0;
      final userFhirId = await _auth.userFhirId() ?? '';
      final orgId = await _auth.organizationFhirId() ?? '';
      final deviceId = await _auth.deviceId();
      final profile = await _auth.userProfileSummary();
      final callerFullName = [
        profile.firstName?.trim() ?? '',
        profile.lastName?.trim() ?? '',
      ].where((s) => s.isNotEmpty).join(' ');

      final provenanceJson = HouseholdWireBuilder.provenance(
        userId: userId,
        userFhirId: userFhirId,
        organizationId: orgId,
      );
      final provenance = ProvanceDto.fromMap(provenanceJson);

      for (final hh in unsyncedHouseholds) {
        sentTxnIds.households[hh.id] = hh.txnId;
        final nested = await _members.getUnsyncedForHousehold(
          hh.id,
          excludeIds: nestedMemberIds,
          includeFailed: includeFailed,
        );
        for (final m in nested) {
          nestedMemberIds.add(m.id);
          sentTxnIds.members[m.id] = m.txnId;
        }
        householdPayloads.add(
          wire.householdWithMembers(
            hh,
            nested,
            provenance: provenanceJson,
            skUserId: userId,
          ),
        );
      }

      final otherMembers = await _members.getOtherUnsyncedMembers(
        excludeIds: nestedMemberIds,
        includeFailed: includeFailed,
      );
      final standaloneMemberIds = otherMembers.map((m) => m.id).toList();
      for (final m in otherMembers) {
        sentTxnIds.members[m.id] = m.txnId;
      }

      // Resolve household FHIR for wire `householdId` when missing on the row.
      final standalonePayloads = <Map<String, dynamic>>[];
      for (final m in otherMembers) {
        var hhFhir = m.householdFhirId;
        if ((hhFhir == null || hhFhir.isEmpty) &&
            m.householdId != null &&
            m.householdId!.isNotEmpty) {
          final hh = await _households.getById(m.householdId!);
          hhFhir = hh?.fhirId;
        }
        standalonePayloads.add(
          wire.member(
            m,
            provenance: provenanceJson,
            nestedUnderHousehold: false,
            householdFhirId: hhFhir,
            skUserId: userId,
          ),
        );
      }

      // Spice formatMemberForPnc: a member's unsynced assessments go inside
      // that member, so the server stamps them with the patientId it
      // generates when it saves the member.
      final assessmentQueue = await _assessments.getUnsyncedForPush(
        includeFailed: includeFailed,
        nestUnderMembers: {...nestedMemberIds, ...standaloneMemberIds},
      );
      if (assessmentQueue.blocked.isNotEmpty) {
        debugPrint(
          '[OfflinePush] holding ${assessmentQueue.blocked.length} '
          'assessment(s) — member or household not registered server-side yet',
        );
      }
      final pendingAssessments = assessmentQueue.ready;
      // Session provenance is shared for households/members/follow-ups.
      // toApiRequest restamps each assessment's modifiedDate from createdAt
      // (Android convertEntityToRequest).
      Map<String, dynamic> toWire(LocalAssessmentEntity e) => e.toApiRequest(
            provenance: provenance,
            peerSupervisorId: _hierarchy?.skProfile?.supervisorId,
          );
      final assessmentPayloads = pendingAssessments.map(toWire).toList();
      final nestedIds = nestAssessments(
        [
          for (final hh in householdPayloads)
            ...(hh['householdMembers'] as List? ?? const [])
                .whereType<Map<String, dynamic>>(),
          ...standalonePayloads,
        ],
        assessmentQueue.nested,
        toWire,
      );
      // Only ids actually placed in a member go InProgress: one left out
      // stays pending for the next push instead of waiting on no reply.
      final assessmentIds = [
        ...pendingAssessments.map((e) => e.id),
        ...nestedIds,
      ];
      if (nestedIds.isNotEmpty) {
        debugPrint('[OfflinePush] nested ${nestedIds.length} assessment(s) '
            'under their members');
      }

      var followUpPayloads = <Map<String, dynamic>>[];
      var pushedFollowUpIds = <String>[];
      if (_followUpCalls != null) {
        try {
          final result = await _followUpCalls.serializePendingForPush(
            provenance: provenanceJson,
            calledByUserId: '$userId',
            calledByUserFullName:
                callerFullName.isNotEmpty ? callerFullName : 'SK $userId',
            calledByUserRole: 'SHASTIYA_KORMI',
          );
          followUpPayloads = result.wire;
          pushedFollowUpIds = result.ids;
        } catch (e) {
          debugPrint('[OfflinePush] follow-up serialize skipped: $e');
        }
      }

      if (householdPayloads.isEmpty &&
          standalonePayloads.isEmpty &&
          assessmentPayloads.isEmpty &&
          followUpPayloads.isEmpty) {
        _progress = 1;
        notifyListeners();
        return OfflinePushResult(
          success: true,
          hadWork: false,
          message: OfflineSyncStrings.nothingPendingToSync,
        );
      }

      final requestId = const Uuid().v4();
      final request = {
        'requestId': requestId,
        'appVersionName': AppVersionInfo.current.versionName,
        'appVersionCode': AppVersionInfo.current.versionCode,
        'appType': AppConfig.appType,
        'syncMode': syncMode,
        if (deviceId.isNotEmpty) 'deviceId': deviceId,
        'households': householdPayloads,
        'householdMembers': standalonePayloads,
        'assessments': assessmentPayloads,
        'followUps': followUpPayloads,
        'householdMemberLinks': <Map<String, dynamic>>[],
        'communityProfiles': <Map<String, dynamic>>[],
        'rxBuddies': <Map<String, dynamic>>[],
      };

      _progress = 0.15;
      notifyListeners();

      debugPrint(
        '[OfflinePush] create requestId=$requestId '
        'hh=${householdPayloads.length} members=${standalonePayloads.length} '
        'assessments=${assessmentPayloads.length} '
        'followUps=${followUpPayloads.length}',
      );
      ConsoleLog.json(
        '[OfflinePush] offline-sync/create payload '
        '(requestId=$requestId)',
        request,
      );

      try {
        final response = await _api.dio.post<Map<String, dynamic>>(
          Endpoints.offlineSyncCreate,
          data: request,
        );
        final status = response.statusCode ?? 0;
        if (status < 200 || status >= 300) {
          // The server's validation detail lives in the body; without this the
          // failure surfaces as a bare status code and the cause is invisible.
          // Chunked via ConsoleLog.json because logcat drops very long lines.
          ConsoleLog.json(
            '[OfflinePush] create REJECTED status=$status '
            '(requestId=$requestId) body',
            response.data,
          );
          await _markNetworkOrFailed(
            householdIds: unsyncedHouseholds.map((e) => e.id).toList(),
            memberIds: [...nestedMemberIds, ...standaloneMemberIds],
            assessmentIds: assessmentIds,
            followUpIds: pushedFollowUpIds,
            network: false,
          );
          return OfflinePushResult(
            success: false,
            hadWork: true,
            requestId: requestId,
            message: OfflineSyncStrings.syncFailedHttp('$status'),
          );
        }
      } on DioException catch (e) {
        ConsoleLog.json(
          '[OfflinePush] create DioException type=${e.type} '
          'status=${e.response?.statusCode} (requestId=$requestId) body',
          e.response?.data ?? e.message,
        );
        final isNetwork = e.response == null ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.sendTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionError;
        await _markNetworkOrFailed(
          householdIds: unsyncedHouseholds.map((e) => e.id).toList(),
          memberIds: [...nestedMemberIds, ...standaloneMemberIds],
          assessmentIds: assessmentIds,
          followUpIds: pushedFollowUpIds,
          network: isNetwork,
        );
        return OfflinePushResult(
          success: false,
          hadWork: true,
          requestId: requestId,
          message: isNetwork
              ? OfflineSyncStrings.noNetworkChangesKept
              : OfflineSyncStrings.syncFailedHttp('${e.response?.statusCode}'),
        );
      }

      // Accepted — mark InProgress so a concurrent Start cannot re-POST.
      // A row edited while the request was being sent has a new txn_id and
      // stays NotSynced, so its edit goes out with the next push.
      final hhIds = unsyncedHouseholds.map((e) => e.id).toList();
      final allMemberIds = [...nestedMemberIds, ...standaloneMemberIds];
      await _households.markInProgressIfUnchanged(sentTxnIds.households);
      await _members.markInProgressIfUnchanged(sentTxnIds.members);
      if (assessmentIds.isNotEmpty) {
        await _assessments.updateSyncStatus(
          assessmentIds,
          AssessmentSyncStatus.inProgress,
        );
      }
      if (pushedFollowUpIds.isNotEmpty && _followUpCalls != null) {
        try {
          await _followUpCalls.markPushed(pushedFollowUpIds);
        } catch (e) {
          debugPrint('[OfflinePush] follow-up markPushed skipped: $e');
        }
      }

      _progress = 0.4;
      notifyListeners();

      final outcome = await _pollAndApply(
        requestId: requestId,
        deviceId: deviceId,
        userId: userId,
        sentTxnIds: sentTxnIds,
      );
      final poll = outcome.overall;

      if (poll == _PushPollResult.unknownToServer) {
        debugPrint('[OfflinePush] requestId=$requestId unknown to the server '
            '— reopening the batch for retry');
        await _markNetworkOrFailed(
          householdIds: hhIds,
          memberIds: allMemberIds,
          assessmentIds: assessmentIds,
          followUpIds: pushedFollowUpIds,
          network: true,
        );
        _progress = 1;
        await refreshCounts();
        return OfflinePushResult(
          success: false,
          hadWork: true,
          requestId: requestId,
          message: OfflineSyncStrings.notReceivedChangesKept,
        );
      }

      // Every assessment this push sent: top-level and nested in a member.
      final polled = polledAssessments(
        ready: pendingAssessments,
        nested: assessmentQueue.nested,
        nestedIds: nestedIds,
      );

      // inProgress → leave every row InProgress (no duplicate re-POST).
      if (polled.isNotEmpty && poll != _PushPollResult.inProgress) {
        final verdict = assessmentVerdicts(
          polled,
          statusByReference: outcome.assessmentStatus,
          batchSucceeded: poll == _PushPollResult.success,
        );
        final succeeded = verdict.succeeded;
        final failed = verdict.failed;
        for (final entity in polled) {
          final reference = entity.referenceId;
          final fhirId =
              reference == null ? null : outcome.assessmentFhirId[reference];
          if (fhirId != null) {
            _encounterAttach?.attachFromOtherDetails(entity.otherDetails, fhirId);
          }
        }
        if (failed.isNotEmpty) {
          await _assessments.updateSyncStatus(
              failed, AssessmentSyncStatus.failed);
        }
        if (succeeded.isNotEmpty) {
          await _assessments.updateSyncStatus(
              succeeded, AssessmentSyncStatus.success);
        }
      }

      // FollowUp Failed leaves referenceId null — reopen the batch we marked
      // InProgress on create-accept so Manual Sync can retry.
      if (outcome.followUpFailed &&
          pushedFollowUpIds.isNotEmpty &&
          _followUpCalls != null) {
        try {
          await _followUpCalls.markPushFailed(pushedFollowUpIds);
        } catch (e) {
          debugPrint('[OfflinePush] follow-up markPushFailed skipped: $e');
        }
      } else if (poll == _PushPollResult.success &&
          pushedFollowUpIds.isNotEmpty &&
          _followUpCalls != null) {
        // Status poll never stamps FollowUp → Success in entityList handling;
        // promote locally so tickets do not stick at InProgress after calls
        // were already marked synced on create-accept.
        try {
          await _followUpCalls.markPushSucceeded(pushedFollowUpIds);
        } catch (e) {
          debugPrint('[OfflinePush] follow-up markPushSucceeded skipped: $e');
        }
      }

      _progress = 1;
      await refreshCounts();

      if (poll == _PushPollResult.failed) {
        return OfflinePushResult(
          success: false,
          hadWork: true,
          requestId: requestId,
          message: outcome.followUpFailed
              ? OfflineSyncStrings.followUpSyncFailedRetry
              : OfflineSyncStrings.reportedFailedForSomeRecords,
        );
      }
      if (poll == _PushPollResult.inProgress) {
        return OfflinePushResult(
          success: true,
          hadWork: true,
          requestId: requestId,
          message: OfflineSyncStrings.acceptedStillProcessing,
        );
      }
      return OfflinePushResult(
        success: true,
        hadWork: true,
        requestId: requestId,
        message: OfflineSyncStrings.offlineSyncCompleted,
      );
    } catch (e, st) {
      debugPrint('[OfflinePush] ✗ $e\n$st');
      return OfflinePushResult(
        success: false,
        hadWork: true,
        message: 'Sync failed: $e',
      );
    } finally {
      _running = false;
      isPushInFlight = false;
      SyncActivity.householdMemberPushInFlight = false;
      notifyListeners();
    }
  }

  Future<_PushPollOutcome> _pollAndApply({
    required String requestId,
    required String deviceId,
    required int userId,
    required _SentTxnIds sentTxnIds,
    int maxAttempts = 4,
    Duration delayBetween = const Duration(seconds: 8),
  }) async {
    var sawFailed = false;
    var followUpFailed = false;
    final assessmentStatus = <int, String>{};
    final assessmentFhirId = <int, String>{};
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (attempt > 1) await Future<void>.delayed(delayBetween);
      _progress = 0.4 + (0.5 * attempt / maxAttempts);
      notifyListeners();

      try {
        final res = await _api.dio.post<Map<String, dynamic>>(
          Endpoints.offlineSyncStatus,
          data: {
            'requestId': requestId,
            'dataRequired': false,
            'userId': userId,
            'appVersionName': AppVersionInfo.current.versionName,
            'appVersionCode': AppVersionInfo.current.versionCode,
            if (deviceId.isNotEmpty) 'deviceId': deviceId,
          },
        );
        // The client admits any status below 500, so a 4xx (auth, missing
        // route) arrives here with an error body and no entityList. That is
        // no evidence about the batch — Spice only reopens on a successful
        // reply (response.isSuccessful) — so keep polling instead of
        // reopening every row for a resend.
        final code = res.statusCode ?? 0;
        if (code < 200 || code >= 300) {
          debugPrint('[OfflinePush] status poll $attempt/$maxAttempts '
              'HTTP $code — no verdict');
          continue;
        }
        final entities = res.data?['entityList'];
        debugPrint(
          '[OfflinePush] status poll $attempt/$maxAttempts '
          'entities=${entities is List ? entities.length : 0}',
        );
        if (entities is! List || entities.isEmpty) {
          // An empty list means the server has no record of this batch (the
          // create endpoint stores every item it ingests as InProgress before
          // replying) — e.g. it dropped every item as an already-ingested
          // txnId. Waiting cannot change that, so reopen the rows for retry
          // as Spice does (OfflineSyncRepository.getSyncStatusForOffline);
          // a resend is harmless because the server dedupes it by txnId and
          // the next pull stamps the rows.
          return const _PushPollOutcome(
            overall: _PushPollResult.unknownToServer,
            assessmentStatus: {},
          );
        }

        var anyInProgress = false;
        for (final raw in entities) {
          if (raw is! Map) continue;
          final type = raw['type']?.toString() ?? '';
          final status = raw['status']?.toString() ?? '';
          final refId = raw['referenceId']?.toString();
          final fhirId = raw['fhirId']?.toString();

          if (status == 'InProgress') {
            anyInProgress = true;
            continue;
          }
          if (status == 'Failed') {
            sawFailed = true;
            // FollowUp rows often have referenceId:null on failure — still
            // need to reopen them for retry (create already marked InProgress).
            if (type == 'FollowUp') followUpFailed = true;
          }
          if (refId == null || refId.isEmpty) continue;
          if (status != 'Success' && status != 'Failed') continue;

          // Match the entity type exactly. Substring matching folded
          // "MemberAssessmentFollowUpMap" — a server-side join whose
          // referenceId is the member id — into the member branch, which then
          // stamped an unrelated status onto that member row.
          switch (type) {
            case 'Household':
              await _households.updateFhirId(
                localId: refId,
                fhirId: status == 'Success' ? fhirId : null,
                syncStatus: status,
                sentTxnId: sentTxnIds.households[refId],
              );
            case 'HouseholdMember':
              await _members.updateFhirId(
                localId: refId,
                fhirId: status == 'Success' ? fhirId : null,
                syncStatus: status,
                sentTxnId: sentTxnIds.members[refId],
              );
            case 'Assessment':
              final reference = int.tryParse(refId);
              if (reference == null) break;
              assessmentStatus[reference] = status;
              if (status == 'Success' &&
                  fhirId != null &&
                  fhirId.isNotEmpty &&
                  fhirId != 'null') {
                await _assessments.applyFhirIdByReferenceId(reference, fhirId);
                assessmentFhirId[reference] = fhirId;
              }
          }
        }

        if (!anyInProgress) {
          return _PushPollOutcome(
            overall:
                sawFailed ? _PushPollResult.failed : _PushPollResult.success,
            assessmentStatus: assessmentStatus,
            assessmentFhirId: assessmentFhirId,
            followUpFailed: followUpFailed,
          );
        }
      } on DioException catch (e) {
        debugPrint('[OfflinePush] status poll error: ${e.type}');
      }
    }
    return _PushPollOutcome(
      overall: sawFailed ? _PushPollResult.failed : _PushPollResult.inProgress,
      assessmentStatus: assessmentStatus,
      assessmentFhirId: assessmentFhirId,
      followUpFailed: followUpFailed,
    );
  }

  /// The assessments one push sent: the top-level [ready] ones plus those
  /// nested in a member payload ([nestedIds], from [nestAssessments]).
  @visibleForTesting
  static List<LocalAssessmentEntity> polledAssessments({
    required List<LocalAssessmentEntity> ready,
    required Map<String, List<LocalAssessmentEntity>> nested,
    required List<String> nestedIds,
  }) {
    final placed = nestedIds.toSet();
    return [
      ...ready,
      for (final list in nested.values)
        ...list.where((e) => placed.contains(e.id)),
    ];
  }

  /// Splits [polled] by the status the server reported for each (keyed by
  /// referenceId). One the server did not name takes the batch verdict.
  @visibleForTesting
  static ({List<String> succeeded, List<String> failed}) assessmentVerdicts(
    List<LocalAssessmentEntity> polled, {
    required Map<int, String> statusByReference,
    required bool batchSucceeded,
  }) {
    final succeeded = <String>[];
    final failed = <String>[];
    for (final entity in polled) {
      final reference = entity.referenceId;
      final reported =
          reference == null ? null : statusByReference[reference];
      final ok = reported == null ? batchSucceeded : reported == 'Success';
      (ok ? succeeded : failed).add(entity.id);
    }
    return (succeeded: succeeded, failed: failed);
  }

  /// Puts each member's assessments in its `assessments` list, matched on the
  /// member's `referenceId` (its local id). Returns the ids it nested.
  @visibleForTesting
  static List<String> nestAssessments(
    List<Map<String, dynamic>> memberPayloads,
    Map<String, List<LocalAssessmentEntity>> byMember,
    Map<String, dynamic> Function(LocalAssessmentEntity) toWire,
  ) {
    final ids = <String>[];
    for (final member in memberPayloads) {
      final list = byMember[member['referenceId']?.toString()];
      if (list == null || list.isEmpty) continue;
      member['assessments'] = list.map(toWire).toList();
      ids.addAll(list.map((e) => e.id));
    }
    return ids;
  }

  Future<void> _markNetworkOrFailed({
    required List<String> householdIds,
    required List<String> memberIds,
    required List<String> assessmentIds,
    required List<String> followUpIds,
    required bool network,
  }) async {
    final hhStatus = network ? 'NetworkError' : 'NotSynced';
    final memStatus = network ? 'NetworkError' : 'NotSynced';
    await _households.updateSyncStatus(householdIds, hhStatus);
    await _members.updateSyncStatus(memberIds, memStatus);
    if (assessmentIds.isNotEmpty) {
      await _assessments.updateSyncStatus(
        assessmentIds,
        network
            ? AssessmentSyncStatus.networkError
            : AssessmentSyncStatus.failed,
      );
    }
    if (followUpIds.isNotEmpty && _followUpCalls != null) {
      try {
        await _followUpCalls.markPushFailed(followUpIds);
      } catch (_) {}
    }
  }
}

/// The txn_id each household and member row carried in one push, by local
/// id.
class _SentTxnIds {
  final households = <String, String?>{};
  final members = <String, String?>{};
}
