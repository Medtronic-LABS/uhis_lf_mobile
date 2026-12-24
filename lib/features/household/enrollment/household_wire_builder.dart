import 'package:flutter/foundation.dart';

import '../../../core/auth/user_hierarchy_service.dart';
import '../../../core/config/app_config.dart';
import '../../../core/db/follow_up_dao.dart' show toOfflineOffsetDateTime;
import '../../../core/db/household_dao.dart';
import '../../../core/db/member_dao.dart';
import '../../../core/models/provance_dto.dart';
import '../../../core/version/app_version_info.dart';
import 'enrollment_option_ids.dart';

/// Builds the `offline-sync/create` household / member wire maps **only from
/// local rows** — the single source of truth for every path that sends them:
///
/// * first push right after enrollment (`EnrollmentController`)
/// * Offline Sync retry / reconnect (`OfflinePushService`)
/// * add-member to an already-synced household
/// * pregnancy-outcome babies riding an assessment push
///
/// Previously the first push built from in-memory form state while the retry
/// rebuilt from the DB row, so a household enrolled without connectivity
/// reached the server with different (and missing) values. Spice has the same
/// single path: save to Room, then the sync worker builds from Room.
class HouseholdWireBuilder {
  HouseholdWireBuilder(this._ids, {this.names = VillageNames.none});

  /// Uses the option ids from the app-wide `FormConfig`.
  factory HouseholdWireBuilder.fromFormConfig({
    VillageNames names = VillageNames.none,
  }) =>
      HouseholdWireBuilder(EnrollmentOptionIds.fromFormConfig(), names: names);

  final EnrollmentOptionIds _ids;

  /// Village / sub-village names from the worker's hierarchy. The server never
  /// returns a household's village name (and only sometimes the sub-village),
  /// so a row that came back from a pull can hold none — Spice joins its
  /// VillageEntity / SubVillageEntity tables at push time for the same reason
  /// (HouseholdDAO.getAllUnSyncedHouseHolds, MemberDAO.kt:101).
  final VillageNames names;

  static const skRole = 'SHASTIYA_KORMI';

  /// The registrar stored on a household / member created on this phone by
  /// [skUserId]: its id (as stored, a string) and role. Both null when the
  /// SK is unknown. Every creation path uses this, so the rows agree.
  static ({String? id, String? role}) registrarFor(int? skUserId) =>
      (skUserId != null && skUserId > 0)
          ? (id: '$skUserId', role: skRole)
          : (id: null, role: null);

  /// `households[]` entry. [members] are already-built [member] maps nested
  /// under this household.
  ///
  /// [fallbackShasthyaShebikaId] covers rows enrolled before v62, which never
  /// stored the SS worker — the old retry path sent the SK user id there.
  Map<String, dynamic> household(
    HouseholdEntity hh, {
    required List<Map<String, dynamic>> members,
    required Map<String, dynamic> provenance,
    int? fallbackShasthyaShebikaId,
    int? skUserId,
  }) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final subVillageId = _distinctSubVillage(hh.villageId, hh.subVillageId);
    final ssId = _int(hh.shasthyaShebikaId) ?? fallbackShasthyaShebikaId;
    final occupation = _ids.occupation(hh.householdHeadOccupation);
    // Only a household created on this phone (no server id yet) is the SK's
    // by default; a pulled one keeps what the server said, or sends nothing.
    final creatorFallback = _notEmpty(hh.fhirId) ? null : skUserId;
    return {
      'referenceId': hh.referenceId ?? hh.id,
      // Existing household (edit / head-count bump): server identity, as
      // Spice's HouseHold sends id + version + lastUpdated.
      if (_notEmpty(hh.fhirId)) 'id': hh.fhirId,
      if (_notEmpty(hh.version)) 'version': hh.version,
      if (_notEmpty(hh.lastUpdated)) 'lastUpdated': hh.lastUpdated,
      // Idempotency key (Spice UHIS-2034): server drops a txnId it has seen.
      if (_notEmpty(hh.txnId)) 'txnId': hh.txnId,
      'name': hh.name ?? '',
      // Spice HouseHold.householdNo is a String ("HH12"), never a number.
      'householdNo': hh.householdNo ?? '',
      'householdType': ?_ids.householdType(hh.householdType),
      'villageId': _int(hh.villageId) ?? 0,
      'subVillageId': ?subVillageId,
      'village': names.village(hh.villageId) ?? hh.village ?? '',
      'shasthyaShebikaId': ?ssId,
      'noOfPeople': hh.memberCount ?? members.length,
      'householdHeadOccupation': ?occupation,
      if (occupation?.toLowerCase() == 'other' &&
          (hh.otherOccupation?.isNotEmpty ?? false))
        'otherOccupation': hh.otherOccupation,
      if (hh.monthlyIncomeRange?.isNotEmpty ?? false)
        'monthlyIncomeRange': hh.monthlyIncomeRange,
      // Only an exact income the server already holds (legacy households
      // pulled from fetch-synced-data); new registrations send the range.
      if (hh.monthlyIncome != null) 'monthlyIncome': hh.monthlyIncome,
      if (hh.disabilityPersonsCount != null)
        'disabilityPersonsCount': hh.disabilityPersonsCount,
      'latitude': hh.latitude ?? 0.0,
      'longitude': hh.longitude ?? 0.0,
      'provenance': provenance,
      // Spice BaseEntity.created_by: the original registrar from the server,
      // else the SK creating the row now.
      'createdBySpiceUserId':
          ?(_int(hh.createdBySpiceUserId) ?? creatorFallback),
      'householdMembers': members,
      'createdAt': hh.createdAt ?? nowMs,
      'updatedAt': hh.updatedAt ?? nowMs,
    };
  }

  /// `households[]` entry with [memberRows] nested — the one call both the
  /// first enrollment push and the Offline Sync retry make.
  ///
  /// Rows enrolled on this phone before v62 and never pushed never stored the
  /// SS worker; they fall back to [skUserId], which is what the old retry
  /// path sent. A household from the server never does: sending the SK's id
  /// would move it to another SS (Spice only sends the stored / chosen SS).
  /// Nor does one registered on this build: it stored the SS chosen, and
  /// none chosen means none sent, not the SK's caseload.
  Map<String, dynamic> householdWithMembers(
    HouseholdEntity hh,
    List<HouseholdMemberEntity> memberRows, {
    required Map<String, dynamic> provenance,
    required int skUserId,
  }) {
    final householdSsId = _int(hh.shasthyaShebikaId);
    return household(
      hh,
      members: [
        for (final m in memberRows)
          member(
            m,
            provenance: provenance,
            nestedUnderHousehold: true,
            skUserId: skUserId,
            fallbackShasthyaShebikaId: householdSsId,
          ),
      ],
      provenance: provenance,
      fallbackShasthyaShebikaId:
          (_notEmpty(hh.fhirId) || hh.registeredOnDevice) ? null : skUserId,
      skUserId: skUserId,
    );
  }

  /// Loads a just-saved enrollment and builds it with [householdWithMembers].
  /// [memberLocalIds] keep their order (head first).
  Future<Map<String, dynamic>> householdFromRows({
    required HouseholdDao householdDao,
    required MemberDao memberDao,
    required String hhLocalId,
    required List<String> memberLocalIds,
    required Map<String, dynamic> provenance,
    required int skUserId,
  }) async {
    final hh = await householdDao.getById(hhLocalId);
    if (hh == null) {
      throw StateError('household $hhLocalId not found after local save');
    }
    final rows = <HouseholdMemberEntity>[
      for (final id in memberLocalIds) ?await memberDao.getById(id),
    ];
    return householdWithMembers(hh, rows,
        provenance: provenance, skUserId: skUserId);
  }

  /// `householdMembers[]` entry (nested under a household, or top-level).
  ///
  /// [nestedUnderHousehold] omits the server `householdId`: the member is
  /// created under the parent household's `householdReferenceId` only.
  /// Otherwise [householdFhirId] (or the row's own) is sent — never a bare
  /// local PK.
  Map<String, dynamic> member(
    HouseholdMemberEntity m, {
    required Map<String, dynamic>? provenance,
    required bool nestedUnderHousehold,
    String? householdFhirId,
    int? skUserId,
    int? fallbackShasthyaShebikaId,
  }) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    // Pregnancy-outcome babies carry the mother's reference; Spice sends them
    // without identity / marital / disability answers.
    final isBaby = _notEmpty(m.motherReferenceId);
    final dob = wireDateOfBirth(m.dob ?? '');
    final subVillageId = _distinctSubVillage(m.villageId, m.subVillageId);
    final ssId = _int(m.shasthyaShebikaId) ?? fallbackShasthyaShebikaId;
    final subVillageName =
        names.subVillage(m.subVillageId) ?? m.subVillageName;
    final householdRef = m.householdReferenceId ?? m.householdId ?? '';
    final serverHouseholdId = nestedUnderHousehold
        ? null
        : (_notEmpty(householdFhirId) ? householdFhirId : m.householdFhirId);
    final maritalStatus = _ids.maritalStatus(m.maritalStatus);
    final disability = _ids.disability(m.disability);
    final phoneCategory = _ids.phoneNumberCategory(m.phoneNumberCategory);
    final qrCode = m.qrCode?.trim();
    // The server overwrites member-shasthya-kormi-id whenever it is sent
    // (RelatedPersonIdentifiers.applyShasthyaKormiIdIfAbsent → setOrAdd), so
    // defaulting to this SK is only safe for a member created on this phone.
    // A pulled member sends the server's value, or nothing.
    final registrarFallback = _notEmpty(m.fhirId) ? null : skUserId;

    return {
      'referenceId': m.referenceId ?? m.id,
      if (_notEmpty(serverHouseholdId)) 'householdId': serverHouseholdId,
      if (householdRef.isNotEmpty) 'householdReferenceId': householdRef,
      if (_notEmpty(m.fhirId)) 'id': m.fhirId,
      // Existing members (re-sent with a PNC/visit) carry their server
      // identity like Spice's HouseHoldMember: patientId + version.
      if (_notEmpty(m.patientId)) 'patientId': m.patientId,
      if (_notEmpty(m.version)) 'version': m.version,
      if (_notEmpty(m.lastUpdated)) 'lastUpdated': m.lastUpdated,
      if (_notEmpty(m.txnId)) 'txnId': m.txnId,
      'name': m.name ?? '',
      // Spice's Gson drops nulls, so an empty NID is omitted, not null.
      if (_notEmpty(m.nationalId)) 'nationalId': m.nationalId,
      'idType': isBaby ? '' : (_ids.idType(m.idType) ?? 'na'),
      'dateOfBirth': dob,
      'gender': _ids.gender(m.gender) ?? '',
      'isHouseholdHead': m.isHouseholdHead,
      'isActive': m.isActive,
      'isChild': isBaby || isChildDob(dob),
      if (_notEmpty(m.deceasedReason)) 'deceasedReason': m.deceasedReason,
      if (!isBaby && maritalStatus != null) 'maritalStatus': maritalStatus,
      if (!isBaby && disability != null) 'disability': disability,
      // Optional; the server keeps it as the patient-qr-code identifier.
      if (_notEmpty(qrCode)) 'qrCode': qrCode,
      'villageId': _int(m.villageId) ?? 0,
      'subVillageId': ?subVillageId,
      'village': names.village(m.villageId) ?? m.villageName ?? '',
      if (subVillageId != null && _notEmpty(subVillageName))
        'subVillage': subVillageName,
      'phoneNumber': m.phone ?? '',
      'phoneNumberCategory': phoneCategory ?? '',
      'shasthyaShebikaId': ?ssId,
      // Registrar fields come from the server row when the member was pulled
      // (an FO/PO-registered member stays theirs); a member created on this
      // device is the SK's — Spice HouseholdMemberRepository.kt:205/270.
      'shasthyaKormiId': ?(_int(m.shasthyaKormiId) ?? registrarFallback),
      'createdBySpiceUserId':
          ?(_int(m.createdBySpiceUserId) ?? registrarFallback),
      'createdByRoleName': ?(_notEmpty(m.createdByRoleName)
          ? m.createdByRoleName
          : (registrarFallback != null ? skRole : null)),
      if (_notEmpty(m.motherReferenceId))
        'motherReferenceId': m.motherReferenceId,
      if (_notEmpty(m.guardianId)) 'guardianId': m.guardianId,
      if (_notEmpty(m.guardianFhirId)) 'guardianFhirId': m.guardianFhirId,
      'latitude': m.latitude ?? 0.0,
      'longitude': m.longitude ?? 0.0,
      'provenance': ?provenance,
      'assessments': <dynamic>[],
      'rxBuddies': <dynamic>[],
      'createdAt': m.createdAt ?? nowMs,
      'updatedAt': m.updatedAt ?? nowMs,
    };
  }

  /// Household / member provenance — Android `ProvanceDto` with an
  /// `Instant.parse`-friendly offset datetime. `userId` is the SK's FHIR
  /// practitioner id, falling back to the Spice user id.
  ///
  /// No `spiceRole`: Spice never sends one, and the offline-service fills
  /// it from the signed-in user when it is missing.
  static Map<String, dynamic> provenance({
    required int userId,
    required String userFhirId,
    required String organizationId,
    DateTime? now,
  }) {
    return ProvanceDto.fromMap({
      'modifiedDate': toOfflineOffsetDateTime(now ?? DateTime.now()),
      'organizationId': organizationId,
      'spiceUserId': userId,
      'userId': userFhirId.isNotEmpty ? userFhirId : '$userId',
    }).toJson();
  }

  /// Top-level `offline-sync/create` body shared by the enrollment pushes.
  static Map<String, dynamic> envelope({
    required String requestId,
    required String deviceId,
    String syncMode = 'AutomaticSync',
    List<Map<String, dynamic>> households = const [],
    List<Map<String, dynamic>> householdMembers = const [],
  }) {
    return {
      'requestId': requestId,
      'appVersionName': AppVersionInfo.current.versionName,
      'appVersionCode': AppVersionInfo.current.versionCode,
      if (deviceId.isNotEmpty) 'deviceId': deviceId,
      'appType': AppConfig.appType,
      'syncMode': syncMode,
      'households': households,
      'householdMembers': householdMembers,
      'assessments': <dynamic>[],
      'followUps': <dynamic>[],
      'householdMemberLinks': <dynamic>[],
      'communityProfiles': <dynamic>[],
      'rxBuddies': <dynamic>[],
    };
  }

  /// Android `HouseHoldMember.dateOfBirth` is a non-null `String`; an empty
  /// value round-trips as JSON `null` and crashes Android
  /// `toHouseholdMemberEntity`. Always emit `yyyy-MM-ddT00:00:00+00:00`.
  @visibleForTesting
  static String wireDateOfBirth(String dob, {int age = 0}) {
    final normalised = _normaliseDob(dob);
    if (normalised.isNotEmpty) return normalised;
    if (age > 0) {
      final year = DateTime.now().toUtc().year - age;
      return '${year.toString().padLeft(4, '0')}-01-01T00:00:00+00:00';
    }
    // Last resort so the field is never empty/null on the wire.
    return '1970-01-01T00:00:00+00:00';
  }

  /// Under 18 on [wireDob] (already normalised by [wireDateOfBirth]).
  static bool isChildDob(String wireDob) {
    final parsed = DateTime.tryParse(wireDob);
    if (parsed == null) return false;
    return DateTime.now().difference(parsed).inDays < 18 * 365;
  }

  static String _normaliseDob(String dob) {
    final trimmed = dob.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.contains('T')) {
      final parsed = DateTime.tryParse(trimmed);
      return parsed == null ? trimmed : _midnightUtc(parsed);
    }
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(trimmed)) {
      return '${trimmed}T00:00:00+00:00';
    }
    // UI hint is DD/MM/YYYY or DD-MM-YYYY.
    final dmy = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$').firstMatch(trimmed);
    if (dmy != null) {
      final day = int.parse(dmy.group(1)!);
      final month = int.parse(dmy.group(2)!);
      final year = int.parse(dmy.group(3)!);
      if (month >= 1 && month <= 12 && day >= 1 && day <= 31) {
        return _midnightUtc(DateTime.utc(year, month, day));
      }
    }
    final dmonY =
        RegExp(r'^(\d{1,2})\s+([A-Za-z]{3,4})\s+(\d{4})$').firstMatch(trimmed);
    if (dmonY != null) {
      final month = _months[dmonY.group(2)!.toLowerCase()];
      if (month != null) {
        return _midnightUtc(DateTime.utc(
          int.parse(dmonY.group(3)!),
          month,
          int.parse(dmonY.group(1)!),
        ));
      }
    }
    return '';
  }

  static String _midnightUtc(DateTime d) {
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year.toString().padLeft(4, '0')}-$m-${day}T00:00:00+00:00';
  }

  static const _months = {
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
    'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
    // Bangla-keyboard transliterations seen in the field.
    'noy': 11, 'nob': 11, 'okt': 10, 'agt': 8, 'jao': 1, 'fob': 2, 'mao': 3,
  };

  /// Legacy rows whose hierarchy could not be resolved hold the same id for
  /// both levels; spice-service rejects a sub-village that is its own parent,
  /// so send the village only.
  static int? _distinctSubVillage(String? villageId, String? subVillageId) {
    final sub = _int(subVillageId);
    if (sub == null || sub <= 0 || sub == _int(villageId)) return null;
    return sub;
  }

  static int? _int(String? s) => s == null ? null : int.tryParse(s.trim());

  static bool _notEmpty(String? s) => s != null && s.isNotEmpty;
}

/// Village and sub-village names by id: a snapshot of the worker's hierarchy,
/// taken when the builder is made (once per save or push). Never touches the
/// network: an offline push uses whatever the hierarchy already holds, and
/// falls back to the name stored on the row.
class VillageNames {
  const VillageNames._(this._villages, this._subVillages);

  /// No hierarchy available — the builder uses the names on the rows.
  static const none = VillageNames._(null, null);

  factory VillageNames.fromHierarchy(UserHierarchyService hierarchy) =>
      VillageNames._(
        {for (final v in hierarchy.villages ?? const []) v.id: v.name},
        {
          for (final s in [
            ...?hierarchy.subVillages,
            for (final w in hierarchy.ssWorkers ?? const <SsWorker>[])
              ...w.subVillages,
          ])
            s.id: s.name,
        },
      );

  /// For tests: fixed id → name maps.
  factory VillageNames.of({
    Map<String, String> villages = const {},
    Map<String, String> subVillages = const {},
  }) =>
      VillageNames._(villages, subVillages);

  final Map<String, String>? _villages;
  final Map<String, String>? _subVillages;

  String? village(String? id) => _lookup(_villages, id);
  String? subVillage(String? id) => _lookup(_subVillages, id);

  static String? _lookup(Map<String, String>? names, String? id) {
    if (names == null || id == null || id.trim().isEmpty) return null;
    final name = names[id.trim()];
    return (name == null || name.trim().isEmpty) ? null : name;
  }
}
