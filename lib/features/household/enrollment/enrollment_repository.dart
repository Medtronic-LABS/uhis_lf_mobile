import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../../core/api/api_repository.dart';
import '../../../core/api/endpoints.dart';
import '../../../core/version/app_version_info.dart';
import '../../../core/db/household_dao.dart';
import '../../../core/db/member_dao.dart';
import 'household_wire_builder.dart';

/// IDs generated during enrollment — local autoincrement PKs used as
/// create `referenceId`s (Spice parity).
class EnrollmentResult {
  const EnrollmentResult({
    required this.hhReferenceId,
    required this.memberReferenceIds,
  });

  /// Local households.id used as create referenceId.
  final String hhReferenceId;

  /// Local members.id values (head first, then additional members).
  final List<String> memberReferenceIds;
}

/// Result from [EnrollmentRepository.submitStandaloneMember].
class StandaloneMemberResult {
  const StandaloneMemberResult({
    required this.memberReferenceId,
    required this.requestId,
  });

  /// Local member PK sent as the create `referenceId`.
  final String memberReferenceId;

  /// Id of the create request — needed to poll `offline-sync/status` and stamp
  /// the returned `fhir_id` back onto the local row.
  final String requestId;
}

/// Submits a completed household enrollment to
/// `POST /offline-service/offline-sync/create`.
///
/// Postman-verified payload shape. All field mappings follow the canonical
/// `create-record` example in the Leapfrog postman collection.
/// Matches Android's HouseHoldRepository.submitHousehold pattern.
class EnrollmentRepository extends ApiRepository {
  EnrollmentRepository(super.api);

  static const _uuid = Uuid();

  /// Build the offline-sync/create body for a just-saved enrollment **from
  /// its local rows** (Spice: save to Room, sync worker builds from Room).
  ///
  /// Uses [HouseholdWireBuilder] — the same builder Offline Sync retries
  /// with — so the first send and any retry carry identical values.
  /// [hhLocalId] / [memberLocalIds] are the autoincrement PKs (= referenceId).
  Future<({Map<String, dynamic> body, String requestId})>
      buildEnrollmentPayload({
    required HouseholdDao householdDao,
    required MemberDao memberDao,
    required String hhLocalId,
    required List<String> memberLocalIds,
    required int userId,
    required String userFhirId,
    required String organizationId,
    required String deviceId,
    HouseholdWireBuilder? builder,
  }) async {
    final wire = builder ?? HouseholdWireBuilder.fromFormConfig();
    final provenance = HouseholdWireBuilder.provenance(
      userId: userId,
      userFhirId: userFhirId,
      organizationId: organizationId,
    );
    final household = await wire.householdFromRows(
      householdDao: householdDao,
      memberDao: memberDao,
      hhLocalId: hhLocalId,
      memberLocalIds: memberLocalIds,
      provenance: provenance,
      skUserId: userId,
    );
    final requestId = _uuid.v4();
    final body = HouseholdWireBuilder.envelope(
      requestId: requestId,
      deviceId: deviceId,
      households: [household],
    );
    return (body: body, requestId: requestId);
  }

  /// POST a pre-built payload to offline-sync/create.
  Future<void> postEnrollment(Map<String, dynamic> body) async {
    if (kDebugMode) {
      debugPrint('[EnrollmentRepository] offline-sync/create payload:\n'
          '${const JsonEncoder.withIndent('  ').convert(body)}');
    }
    await postOk(Endpoints.offlineSyncCreate, data: body, action: 'Enrollment');
  }

  /// Poll `/offline-sync/status` and stamp `fhir_id` onto local rows.
  ///
  /// Mirrors Spice `OfflineSyncRepository.getSyncStatusForOffline` +
  /// `RoomHelper.updateFhirId`. Same row keeps its local PK.
  Future<void> pollAndApplyFhirIds({
    required String requestId,
    required String deviceId,
    required int userId,
    HouseholdDao? householdDao,
    MemberDao? memberDao,
    // The rows this request carried — reopened for retry when the server
    // has no record of it.
    List<String> householdIds = const [],
    List<String> memberIds = const [],
    int maxAttempts = 4,
    Duration delayBetween = const Duration(seconds: 10),
  }) async {
    // The rows' txn_ids as this request carried them (polling starts as soon
    // as the create is accepted), so a row edited during the poll keeps its
    // status (MemberDao.updateFhirId).
    final hhTxn = await householdDao?.txnIdsFor(householdIds) ?? {};
    final memberTxn = await memberDao?.txnIdsFor(memberIds) ?? {};
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (attempt > 1) await Future<void>.delayed(delayBetween);

      final body = <String, dynamic>{
        'requestId': requestId,
        'dataRequired': false,
        'userId': userId,
        'appVersionName': AppVersionInfo.current.versionName,
        'appVersionCode': AppVersionInfo.current.versionCode,
        if (deviceId.isNotEmpty) 'deviceId': deviceId,
      };

      try {
        final data = await postOk(
          Endpoints.offlineSyncStatus,
          data: body,
          action: 'Enrollment status',
        );
        final entities = data is Map ? data['entityList'] : null;
        debugPrint('[EnrollmentRepository] status poll $attempt/$maxAttempts '
            'entities=${entities is List ? entities.length : 0}');

        if (entities is! List || entities.isEmpty) {
          // An empty list means the server has no record of this batch (the
          // create endpoint stores every item it ingests as InProgress before
          // replying) — e.g. it dropped every item as an already-ingested
          // txnId. Waiting cannot change that, so reopen the rows for retry
          // as Spice does (OfflineSyncRepository.getSyncStatusForOffline);
          // a resend is harmless because the server dedupes it by txnId and
          // the next pull stamps the rows.
          debugPrint('[EnrollmentRepository] requestId=$requestId unknown to '
              'the server — reopening for retry');
          await householdDao?.updateSyncStatus(householdIds, 'NetworkError');
          await memberDao?.updateSyncStatus(memberIds, 'NetworkError');
          return;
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
          if (refId == null || refId.isEmpty) continue;
          if (status != 'Success' && status != 'Failed') continue;

          final typeLower = type.toLowerCase();
          if (typeLower.contains('household') &&
              !typeLower.contains('member') &&
              householdDao != null) {
            await householdDao.updateFhirId(
              localId: refId,
              fhirId: status == 'Success' ? fhirId : null,
              syncStatus: status,
              sentTxnId: hhTxn[refId],
            );
          } else if (typeLower.contains('member') && memberDao != null) {
            await memberDao.updateFhirId(
              localId: refId,
              fhirId: status == 'Success' ? fhirId : null,
              syncStatus: status,
              sentTxnId: memberTxn[refId],
            );
          }
        }

        if (!anyInProgress) {
          debugPrint('[EnrollmentRepository] status terminal — fhir ids stamped');
          return;
        }
      } catch (e) {
        debugPrint('[EnrollmentRepository] status poll error: $e');
      }
    }
    debugPrint('[EnrollmentRepository] status poll exhausted — warm sync '
        'will merge by fhir_id');
  }

  /// Submit a **single member** to an **already-synced household**.
  ///
  /// Matches Android's OfflineSyncRepository path:
  ///   request["households"]       = []
  ///   request["householdMembers"] = [HouseHoldMember(householdId=fhirId, ...)]
  ///
  /// The member must already be saved locally ([memberLocalId] = referenceId);
  /// the wire map is built from that row by [HouseholdWireBuilder], exactly as
  /// an Offline Sync retry of the same member would be.
  /// [householdFhirId] is the household's server id (HouseholdEntity.fhirId).
  Future<StandaloneMemberResult> submitStandaloneMember({
    required MemberDao memberDao,
    required String memberLocalId,
    required String householdFhirId,
    required int userId,
    required String userFhirId,
    required String organizationId,
    required String deviceId,
    HouseholdWireBuilder? builder,
  }) async {
    final wire = builder ?? HouseholdWireBuilder.fromFormConfig();
    final member = await memberDao.getById(memberLocalId);
    if (member == null) {
      throw StateError('member $memberLocalId not found after local save');
    }
    final provenance = HouseholdWireBuilder.provenance(
      userId: userId,
      userFhirId: userFhirId,
      organizationId: organizationId,
    );
    final requestId = _uuid.v4();
    final body = HouseholdWireBuilder.envelope(
      requestId: requestId,
      deviceId: deviceId,
      householdMembers: [
        wire.member(
          member,
          provenance: provenance,
          nestedUnderHousehold: false,
          householdFhirId: householdFhirId,
          skUserId: userId,
        ),
      ],
    );

    if (kDebugMode) {
      debugPrint('[EnrollmentRepository] standalone member payload:\n'
          '${const JsonEncoder.withIndent('  ').convert(body)}');
    }
    await postOk(Endpoints.offlineSyncCreate,
        data: body, action: 'LinkMemberToHousehold');

    return StandaloneMemberResult(
      memberReferenceId: memberLocalId,
      requestId: requestId,
    );
  }
}
