import 'package:flutter/foundation.dart';

import 'app_database.dart';
import 'member_edit.dart';
import 'merge_values.dart';

/// Entity representing a household member stored locally.
/// Matches Android HouseholdMemberEntity from spice-2.0-android uhis-dev branch.
class HouseholdMemberEntity {
  const HouseholdMemberEntity({
    required this.id,
    this.fhirId,
    this.householdId,
    this.householdFhirId,
    this.householdReferenceId,
    this.referenceId,
    this.name,
    this.gender,
    this.dob,
    this.phone,
    this.phoneNumberCategory,
    this.nationalId,
    this.patientId,
    this.villageId,
    this.villageName,
    this.subVillageId,
    this.subVillageName,
    this.shasthyaShebikaId,
    this.createdBySpiceUserId,
    this.txnId,
    this.createdByRoleName,
    this.shasthyaKormiId,
    this.isActive = true,
    this.deceasedReason,
    this.isHouseholdHead = false,
    this.isPregnant = false,
    this.relation,
    this.initial,
    this.signature,
    this.localSignatureFile,
    this.motherPatientId,
    this.motherReferenceId,
    this.maritalStatus,
    this.disability,
    this.qrCode,
    this.guardianId,
    this.guardianFhirId,
    this.latitude,
    this.longitude,
    this.idType,
    this.version,
    this.lastUpdated,
    this.createdAt,
    this.updatedAt,
    this.syncStatus = 'Success',
    this.rawJson,
  });

  /// Local autoincrement PK as string (Spice `Long id`).
  final String id;
  final String? fhirId;
  /// Local [HouseholdEntity.id] FK (Spice `household_id` Long).
  final String? householdId;
  /// Server household FHIR id (Spice `household_fhir_id`).
  final String? householdFhirId;
  final String? householdReferenceId;
  /// Wire correlation — equals [id] for rows we enrolled.
  final String? referenceId;
  final String? name;
  final String? gender;
  final String? dob;
  final String? phone;
  final String? phoneNumberCategory;
  final String? nationalId;
  final String? patientId;
  final String? villageId;
  final String? villageName;
  final String? subVillageId;
  final String? subVillageName;
  final String? shasthyaShebikaId;
  final String? createdBySpiceUserId;

  /// Offline-sync idempotency key. Owned by SQLite triggers
  /// (AppDatabase._createTxnIdTriggers): read here, never written by [toDb].
  final String? txnId;
  final String? createdByRoleName;
  final String? shasthyaKormiId;
  final bool isActive;
  final String? deceasedReason;
  final bool isHouseholdHead;
  final bool isPregnant;
  final String? relation;
  final String? initial;
  final String? signature;
  final String? localSignatureFile;
  final String? motherPatientId;
  final String? motherReferenceId;
  final String? maritalStatus;
  final String? disability;

  /// QR code the SK assigned (Spice `qr_code`). Optional.
  final String? qrCode;
  final String? guardianId;
  final String? guardianFhirId;
  final double? latitude;
  final double? longitude;
  final String? idType;
  final String? version;
  final String? lastUpdated;
  final int? createdAt;
  final int? updatedAt;
  final String syncStatus;
  final String? rawJson;

  Map<String, dynamic> toDb({bool includeId = true}) {
    final map = <String, dynamic>{
      'fhir_id': fhirId,
      'household_id':
          householdId == null ? null : (int.tryParse(householdId!) ?? householdId),
      'household_fhir_id': householdFhirId,
      'household_reference_id': householdReferenceId,
      'reference_id': referenceId,
      'name': name,
      'gender': gender,
      'dob': dob,
      'phone': phone,
      'phone_number_category': phoneNumberCategory,
      'national_id': nationalId,
      'patient_id': patientId,
      'village_id': villageId,
      'village_name': villageName,
      'sub_village_id': subVillageId,
      'sub_village_name': subVillageName,
      'shasthya_shebika_id': shasthyaShebikaId,
      'created_by_spice_user_id': createdBySpiceUserId,
      'created_by_role_name': createdByRoleName,
      'shasthya_kormi_id': shasthyaKormiId,
      'is_active': isActive ? 1 : 0,
      'deceased_reason': deceasedReason,
      'is_household_head': isHouseholdHead ? 1 : 0,
      'is_pregnant': isPregnant ? 1 : 0,
      'relation': relation,
      'initial': initial,
      'signature': signature,
      'local_signature_file': localSignatureFile,
      'mother_patient_id': motherPatientId,
      'mother_reference_id': motherReferenceId,
      'marital_status': maritalStatus,
      'disability': disability,
      'qr_code': qrCode,
      'guardian_id': guardianId,
      'guardian_fhir_id': guardianFhirId,
      'latitude': latitude,
      'longitude': longitude,
      'id_type': idType,
      'version': version,
      'last_updated': lastUpdated,
      'created_at': createdAt,
      'updated_at': updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      'sync_status': syncStatus,
      'raw_json': rawJson,
    };
    if (includeId && id.isNotEmpty && id != '0') {
      map['id'] = int.tryParse(id) ?? id;
    }
    return map;
  }

  HouseholdMemberEntity copyWith({
    String? id,
    String? fhirId,
    String? householdId,
    String? householdFhirId,
    String? householdReferenceId,
    String? referenceId,
    String? name,
    String? gender,
    String? dob,
    String? phone,
    String? phoneNumberCategory,
    String? nationalId,
    String? patientId,
    String? villageId,
    String? villageName,
    String? subVillageId,
    String? subVillageName,
    String? shasthyaShebikaId,
    String? createdBySpiceUserId,
    String? createdByRoleName,
    String? shasthyaKormiId,
    bool? isActive,
    String? deceasedReason,
    bool? isHouseholdHead,
    bool? isPregnant,
    String? relation,
    String? initial,
    String? signature,
    String? localSignatureFile,
    String? motherPatientId,
    String? motherReferenceId,
    String? maritalStatus,
    String? disability,
    String? qrCode,
    String? guardianId,
    String? guardianFhirId,
    double? latitude,
    double? longitude,
    String? idType,
    String? version,
    String? lastUpdated,
    int? createdAt,
    int? updatedAt,
    String? syncStatus,
    String? rawJson,
  }) {
    return HouseholdMemberEntity(
      id: id ?? this.id,
      fhirId: fhirId ?? this.fhirId,
      householdId: householdId ?? this.householdId,
      householdFhirId: householdFhirId ?? this.householdFhirId,
      householdReferenceId: householdReferenceId ?? this.householdReferenceId,
      referenceId: referenceId ?? this.referenceId,
      name: name ?? this.name,
      gender: gender ?? this.gender,
      dob: dob ?? this.dob,
      phone: phone ?? this.phone,
      phoneNumberCategory: phoneNumberCategory ?? this.phoneNumberCategory,
      nationalId: nationalId ?? this.nationalId,
      patientId: patientId ?? this.patientId,
      villageId: villageId ?? this.villageId,
      villageName: villageName ?? this.villageName,
      subVillageId: subVillageId ?? this.subVillageId,
      subVillageName: subVillageName ?? this.subVillageName,
      shasthyaShebikaId: shasthyaShebikaId ?? this.shasthyaShebikaId,
      createdBySpiceUserId: createdBySpiceUserId ?? this.createdBySpiceUserId,
      txnId: txnId,
      createdByRoleName: createdByRoleName ?? this.createdByRoleName,
      shasthyaKormiId: shasthyaKormiId ?? this.shasthyaKormiId,
      isActive: isActive ?? this.isActive,
      deceasedReason: deceasedReason ?? this.deceasedReason,
      isHouseholdHead: isHouseholdHead ?? this.isHouseholdHead,
      isPregnant: isPregnant ?? this.isPregnant,
      relation: relation ?? this.relation,
      initial: initial ?? this.initial,
      signature: signature ?? this.signature,
      localSignatureFile: localSignatureFile ?? this.localSignatureFile,
      motherPatientId: motherPatientId ?? this.motherPatientId,
      motherReferenceId: motherReferenceId ?? this.motherReferenceId,
      maritalStatus: maritalStatus ?? this.maritalStatus,
      disability: disability ?? this.disability,
      qrCode: qrCode ?? this.qrCode,
      guardianId: guardianId ?? this.guardianId,
      guardianFhirId: guardianFhirId ?? this.guardianFhirId,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      idType: idType ?? this.idType,
      version: version ?? this.version,
      lastUpdated: lastUpdated ?? this.lastUpdated,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      syncStatus: syncStatus ?? this.syncStatus,
      rawJson: rawJson ?? this.rawJson,
    );
  }

  /// Returns a copy with location fields overridden (null means keep existing).
  HouseholdMemberEntity copyWithVillage({
    String? villageId,
    String? subVillageId,
    String? shasthyaShebikaId,
  }) {
    return copyWith(
      villageId: villageId ?? this.villageId,
      subVillageId: subVillageId ?? this.subVillageId,
      shasthyaShebikaId: shasthyaShebikaId ?? this.shasthyaShebikaId,
    );
  }

  factory HouseholdMemberEntity.fromDb(Map<String, dynamic> row) {
    return HouseholdMemberEntity(
      id: row['id']?.toString() ?? '',
      fhirId: row['fhir_id'] as String?,
      householdId: row['household_id']?.toString(),
      householdFhirId: row['household_fhir_id'] as String?,
      householdReferenceId: row['household_reference_id'] as String?,
      referenceId: row['reference_id'] as String?,
      name: row['name'] as String?,
      gender: row['gender'] as String?,
      dob: row['dob'] as String?,
      phone: row['phone'] as String?,
      phoneNumberCategory: row['phone_number_category'] as String?,
      nationalId: row['national_id'] as String?,
      patientId: row['patient_id'] as String?,
      villageId: row['village_id'] as String?,
      villageName: row['village_name'] as String?,
      subVillageId: row['sub_village_id'] as String?,
      subVillageName: row['sub_village_name'] as String?,
      shasthyaShebikaId: row['shasthya_shebika_id'] as String?,
      createdBySpiceUserId: row['created_by_spice_user_id']?.toString(),
      txnId: row['txn_id'] as String?,
      createdByRoleName: row['created_by_role_name']?.toString(),
      shasthyaKormiId: row['shasthya_kormi_id']?.toString(),
      isActive: (row['is_active'] as int?) == 1,
      deceasedReason: row['deceased_reason'] as String?,
      isHouseholdHead: (row['is_household_head'] as int?) == 1,
      isPregnant: (row['is_pregnant'] as int?) == 1,
      relation: row['relation'] as String?,
      initial: row['initial'] as String?,
      signature: row['signature'] as String?,
      localSignatureFile: row['local_signature_file'] as String?,
      motherPatientId: row['mother_patient_id'] as String?,
      motherReferenceId: row['mother_reference_id'] as String?,
      maritalStatus: row['marital_status'] as String?,
      disability: row['disability'] as String?,
      qrCode: row['qr_code'] as String?,
      guardianId: row['guardian_id'] as String?,
      guardianFhirId: row['guardian_fhir_id'] as String?,
      latitude: (row['latitude'] as num?)?.toDouble(),
      longitude: (row['longitude'] as num?)?.toDouble(),
      idType: row['id_type'] as String?,
      version: row['version'] as String?,
      lastUpdated: row['last_updated'] as String?,
      createdAt: row['created_at'] as int?,
      updatedAt: row['updated_at'] as int?,
      syncStatus: row['sync_status'] as String? ?? 'Success',
      rawJson: row['raw_json'] as String?,
    );
  }

  /// Creates from API JSON (e.g., from /household/member/list or fetch-synced-data response).
  /// Matches Android HouseHoldMember.toHouseholdMemberEntity() conversion.
  factory HouseholdMemberEntity.fromApiJson(Map<String, dynamic> json) {
    String? str(String k) {
      final v = json[k];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    bool parseBool(dynamic v) {
      if (v is bool) return v;
      if (v is int) return v == 1;
      if (v is String) return v.toLowerCase() == 'true';
      return false;
    }

    // Parse timestamps - Android uses Long milliseconds
    int? createdAt;
    int? updatedAt;
    final createdAtVal = json['createdAt'] ?? json['created_at'];
    final updatedAtVal = json['updatedAt'] ?? json['updated_at'];
    if (createdAtVal is int) createdAt = createdAtVal;
    if (createdAtVal is num) createdAt = createdAtVal.toInt();
    if (updatedAtVal is int) updatedAt = updatedAtVal;
    if (updatedAtVal is num) updatedAt = updatedAtVal.toInt();

    // Parse householdHeadRelationship (API field name)
    final relation = str('householdHeadRelationship') ?? str('relation');
    final isHead = relation?.toLowerCase() == 'householdhead' ||
        relation?.toLowerCase() == 'self' ||
        parseBool(json['isHouseholdHead']);

    // Spice HouseHoldMember JSON mapping:
    // - JSON 'id' → fhir_id
    // - JSON 'referenceId' → local correlation (may equal local PK after status)
    // - JSON 'householdId' → household_fhir_id
    // Local PK is assigned by insertOrUpdateFromBE, not here.
    final fhirId = str('id');
    final referenceId = str('referenceId') ?? str('memberId');
    final householdFhirId = str('householdId') ?? str('household_id');

    return HouseholdMemberEntity(
      id: referenceId ?? '0',
      fhirId: fhirId,
      householdId: null, // resolved to local HH id during sync persist
      householdFhirId: householdFhirId,
      householdReferenceId:
          str('householdReferenceId') ?? str('household_reference_id'),
      referenceId: referenceId,
      name: str('name'),
      gender: str('gender'),
      dob: str('dateOfBirth') ?? str('dob'),
      phone: str('phoneNumber') ?? str('phone'),
      phoneNumberCategory:
          str('phoneNumberCategory') ?? str('phone_number_category'),
      nationalId: str('nationalId') ?? str('national_id'),
      patientId: str('patientId') ?? str('patient_id'),
      villageId: str('villageId') ?? str('village_id'),
      villageName: str('village') ?? str('villageName') ?? str('village_name'),
      subVillageId: str('subVillageId') ?? str('sub_village_id'),
      subVillageName:
          str('subVillage') ?? str('subVillageName') ?? str('sub_village_name'),
      shasthyaShebikaId:
          str('shasthyaShebikaId') ?? str('shasthya_shebika_id'),
      createdBySpiceUserId: str('createdBySpiceUserId'),
      createdByRoleName: str('createdByRoleName'),
      shasthyaKormiId: str('shasthyaKormiId'),
      isActive: json['isActive'] != false,
      deceasedReason: str('deceasedReason') ?? str('deceased_reason'),
      isHouseholdHead: isHead,
      isPregnant: parseBool(json['isPregnant']),
      relation: relation,
      initial: str('initial'),
      signature: str('signature'),
      localSignatureFile:
          str('localSignatureFile') ?? str('local_signature_file'),
      motherPatientId: str('motherPatientId') ??
          str('mother_patient_id') ??
          str('parentId'),
      motherReferenceId:
          str('motherReferenceId') ?? str('mother_reference_id'),
      maritalStatus: str('maritalStatus') ?? str('marital_status'),
      disability: str('disability'),
      qrCode: str('qrCode') ?? str('qr_code'),
      guardianId: str('guardianId') ?? str('guardian_id'),
      guardianFhirId: str('guardianFhirId') ?? str('guardian_fhir_id'),
      latitude: (json['latitude'] as num?)?.toDouble(),
      longitude: (json['longitude'] as num?)?.toDouble(),
      idType: str('idType') ?? str('id_type'),
      version: str('version'),
      lastUpdated: str('lastUpdated') ?? str('last_updated'),
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      syncStatus: str('syncStatus') ?? str('sync_status') ?? 'Success',
      rawJson: null,
    );
  }
}

/// Data-access for the `members` table — the local cache of household members.
/// Following spice-2.0-android pattern: all reads are from local SQLite,
/// network sync populates the local cache.
class MemberDao {
  MemberDao(this._db);

  final AppDatabase _db;

  /// Insert a new local member (autoincrement). Returns the local id string.
  Future<String> insertLocal(HouseholdMemberEntity member) async {
    final id = await _db.db.insert(
      AppDatabase.tableMembers,
      member.toDb(includeId: false),
    );
    return id.toString();
  }

  Future<HouseholdMemberEntity?> getByFhirId(String fhirId) async {
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: 'fhir_id = ?',
      whereArgs: [fhirId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return HouseholdMemberEntity.fromDb(rows.first);
  }

  /// Local row still awaiting its server id, matched on the reference we sent.
  ///
  /// Deliberately not a primary-key lookup: `referenceId` is only ours while
  /// the row is unstamped. Every device numbers its rows from 1, so treating an
  /// incoming referenceId as a local PK would let another device's member
  /// overwrite an unrelated row of ours that happens to share that number.
  Future<HouseholdMemberEntity?> getUnstampedByReferenceId(
      String referenceId) async {
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: "reference_id = ? AND (fhir_id IS NULL OR fhir_id = '')",
      whereArgs: [referenceId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return HouseholdMemberEntity.fromDb(rows.first);
  }

  /// Spice `MemberDAO.insertOrUpdateFromBE`: merge by [fhirId], keep local PK.
  /// Also matches [referenceId] → local id to avoid duplicates when pull races
  /// the status stamp.
  Future<String> insertOrUpdateFromBE(HouseholdMemberEntity entity) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    late String localId;
    await _db.db.transaction((tx) async {
      final index = await _loadMemberMergeIndex(tx);
      localId = await _mergeMemberInTransaction(
        tx,
        entity: entity,
        index: index,
        nowMs: nowMs,
      );
    });
    return localId;
  }

  /// The current txn_id of each row in [ids], by local id.
  Future<Map<String, String?>> txnIdsFor(List<String> ids) async {
    if (ids.isEmpty) return {};
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      columns: ['id', 'txn_id'],
      where: 'id IN (${List.filled(ids.length, '?').join(',')})',
      whereArgs: [for (final id in ids) int.tryParse(id) ?? id],
    );
    return {
      for (final r in rows) r['id'].toString(): r['txn_id'] as String?,
    };
  }

  /// Stamp FHIR id after offline-sync/status Success.
  ///
  /// Also mirrors the server id into [AppDatabase.tablePatients].patient_id
  /// (keyed by the same local member PK as [AppDatabase.tablePatients].id).
  /// Enrollment creates that row without patient_id; until this runs, only
  /// members.fhir_id is populated after the status poll.
  ///
  /// [sentTxnId] is the txn_id the push carried. When the row's txn_id has
  /// moved on since (it was edited while the push was in flight), the
  /// server's result is about the old data: the fhir_id is still stamped,
  /// but the row stays queued (InProgress goes back to NotSynced) so the
  /// edit goes out with the next push.
  Future<void> updateFhirId({
    required String localId,
    required String? fhirId,
    required String syncStatus,
    String? sentTxnId,
  }) async {
    final pk = int.tryParse(localId) ?? localId;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await _db.db.transaction((tx) async {
      await tx.rawUpdate(
        '''
        UPDATE ${AppDatabase.tableMembers}
        SET fhir_id = ?,
            sync_status = CASE
              WHEN sync_status IN ('InProgress', 'NetworkError', 'NotSynced', 'Pending')
                AND (? IS NULL OR txn_id IS ?)
              THEN ?
              -- Edited since it was sent and still marked as in flight: the
              -- edit has yet to go out.
              WHEN sync_status = 'InProgress' THEN 'NotSynced'
              ELSE sync_status
            END,
            updated_at = ?
        WHERE id = ?
        ''',
        [fhirId, sentTxnId, sentTxnId, syncStatus, nowMs, pk],
      );
      if (fhirId != null && fhirId.isNotEmpty) {
        await tx.rawUpdate(
          '''
          UPDATE ${AppDatabase.tablePatients}
          SET patient_id = ?, updated_at = ?
          WHERE id = ?
          ''',
          [fhirId, nowMs, pk],
        );
      }
    });
  }

  /// Points `reference_id` (what the push echoes) at the local PK after insert.
  ///
  /// Does **not** set `patient_id` — Spice leaves `HouseholdMember.patient_id`
  /// null for newly created members until the server assigns one on sync pull.
  /// Writing the local PK here made Flutter assessments send `"279"`-style ids.
  Future<void> setReferenceId(String localId) async {
    await _db.db.update(
      AppDatabase.tableMembers,
      {'reference_id': localId},
      where: 'id = ?',
      whereArgs: [int.tryParse(localId) ?? localId],
    );
  }

  /// Bulk merge from sync pull — one transaction, in-memory FHIR index.
  ///
  /// Avoids the N×SELECT pattern of calling [insertOrUpdateFromBE] in a loop
  /// (measured at ~90–120s for 3.5k members on device). [onProgress] receives
  /// the number written so far.
  ///
  /// Returns `fhirId → localId` for every merged row that had a FHIR id.
  Future<Map<String, String>> upsertManyFromBE(
    List<HouseholdMemberEntity> members, {
    void Function(int done)? onProgress,
  }) async {
    if (members.isEmpty) return const {};

    final fhirToLocal = <String, String>{};
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    await _db.db.transaction((tx) async {
      final index = await _loadMemberMergeIndex(tx);
      var done = 0;

      for (final entity in members) {
        final localId = await _mergeMemberInTransaction(
          tx,
          entity: entity,
          index: index,
          nowMs: nowMs,
        );
        final fhir = entity.fhirId;
        if (fhir != null && fhir.isNotEmpty) {
          fhirToLocal[fhir] = localId;
        }
        onProgress?.call(++done);
      }
    });

    return fhirToLocal;
  }

  /// Prefer [upsertManyFromBE] for sync; kept for call-site compatibility.
  Future<void> upsertMany(List<HouseholdMemberEntity> members) async {
    await upsertManyFromBE(members);
  }

  Future<_MemberMergeIndex> _loadMemberMergeIndex(dynamic tx) async {
    final rows = await tx.query(AppDatabase.tableMembers);
    final byFhir = <String, HouseholdMemberEntity>{};
    final unstampedByRef = <String, HouseholdMemberEntity>{};

    for (final row in rows) {
      final entity = HouseholdMemberEntity.fromDb(row);
      final fhir = entity.fhirId;
      if (fhir != null && fhir.isNotEmpty) {
        byFhir[fhir] = entity;
      }
      final ref = entity.referenceId;
      if (ref != null &&
          ref.isNotEmpty &&
          (entity.fhirId == null || entity.fhirId!.isEmpty)) {
        unstampedByRef[ref] = entity;
      }
    }

    return _MemberMergeIndex(byFhir: byFhir, unstampedByRef: unstampedByRef);
  }

  /// Spice merge logic shared by [insertOrUpdateFromBE] and [upsertManyFromBE].
  Future<String> _mergeMemberInTransaction(
    dynamic tx, {
    required HouseholdMemberEntity entity,
    required _MemberMergeIndex index,
    required int nowMs,
  }) async {
    final fhir = entity.fhirId;
    var existing = (fhir != null && fhir.isNotEmpty) ? index.byFhir[fhir] : null;

    if (existing == null &&
        entity.referenceId != null &&
        entity.referenceId!.isNotEmpty) {
      existing = index.unstampedByRef[entity.referenceId!];
    }

    final existingUnstamped = existing != null &&
        (existing.fhirId == null || existing.fhirId!.isEmpty);

    // A synced member edited on this phone (edit, deceased) and not pushed
    // yet: keep the local row as it is (Spice MemberDAO.insertOrUpdateFromBE
    // skips a NotSynced row). Marking it Success would drop the edit, and
    // taking the server's fields would undo it.
    if (existing != null &&
        !existingUnstamped &&
        _localEditStatuses.contains(existing.syncStatus)) {
      await _fillServerPatientId(tx, existing, entity, index);
      return existing.id;
    }

    if (existing != null && existingUnstamped) {
      if (fhir != null && fhir.isNotEmpty) {
        await tx.rawUpdate(
          '''
          UPDATE ${AppDatabase.tableMembers}
          SET fhir_id = ?,
              sync_status = CASE
                WHEN sync_status IN ('InProgress', 'NetworkError', 'NotSynced', 'Pending')
                THEN ?
                ELSE sync_status
              END,
              updated_at = ?
          WHERE id = ?
          ''',
          [
            fhir,
            'Success',
            nowMs,
            int.tryParse(existing.id) ?? existing.id,
          ],
        );
        final stamped = existing.copyWith(fhirId: fhir, syncStatus: 'Success');
        index.byFhir[fhir] = stamped;
        if (entity.referenceId != null && entity.referenceId!.isNotEmpty) {
          index.unstampedByRef.remove(entity.referenceId);
        }
      }
      await _fillServerPatientId(tx, existing, entity, index);
      return existing.id;
    }

    if (existing != null) {
      final merged = entity.copyWith(
        id: existing.id,
        syncStatus: entity.syncStatus.isNotEmpty ? entity.syncStatus : 'Success',
        fhirId: fhir ?? existing.fhirId,
        householdId: entity.householdId ?? existing.householdId,
        householdFhirId: entity.householdFhirId ?? existing.householdFhirId,
        referenceId: entity.referenceId ?? existing.referenceId,
        isHouseholdHead: entity.isHouseholdHead || existing.isHouseholdHead,
        // The server's member carries no village name (FhirMapper sets only
        // subVillage) — keep the names this phone already has.
        villageName:
            keepStoredIfMissing(entity.villageName, existing.villageName),
        subVillageName:
            keepStoredIfMissing(entity.subVillageName, existing.subVillageName),
        // LEAP-304: a member's created_at feeds the household "Last Visit";
        // a pull without createdAt must not blank it.
        createdAt: existing.createdAt ?? entity.createdAt,
        // A server row without the QR (an older server, or a pull that raced
        // the push) must not wipe the one the SK assigned on this phone.
        qrCode: keepStoredIfMissing(entity.qrCode, existing.qrCode),
      );
      await tx.update(
        AppDatabase.tableMembers,
        merged.toDb(includeId: false),
        where: 'id = ?',
        whereArgs: [int.tryParse(existing.id) ?? existing.id],
      );
      if (fhir != null && fhir.isNotEmpty) {
        index.byFhir[fhir] = merged;
      }
      return existing.id;
    }

    final id = await tx.insert(
      AppDatabase.tableMembers,
      entity.copyWith(syncStatus: 'Success').toDb(includeId: false),
    );
    final localId = id.toString();
    final inserted = entity.copyWith(id: localId, syncStatus: 'Success');
    if (fhir != null && fhir.isNotEmpty) {
      index.byFhir[fhir] = inserted;
    }
    return localId;
  }

  /// Saves the server's `patientId` on a member whose local edits the merge
  /// keeps. The server assigns it (after the member's first programme visit)
  /// and the phone never edits it, so this overwrites nothing the SK typed.
  /// Without it a delta pull, which does not resend an unchanged member,
  /// could leave every later assessment without `encounter.patientId`.
  /// Only fills a blank: a stored id is never replaced or cleared. Not a
  /// txnId column, so the member's pending upload keeps its txnId.
  Future<void> _fillServerPatientId(
    dynamic tx,
    HouseholdMemberEntity existing,
    HouseholdMemberEntity server,
    _MemberMergeIndex index,
  ) async {
    final patientId = server.patientId?.trim();
    if (patientId == null || patientId.isEmpty) return;
    if ((existing.patientId ?? '').isNotEmpty) return;
    await tx.rawUpdate(
      'UPDATE ${AppDatabase.tableMembers} SET patient_id = ? '
      "WHERE id = ? AND COALESCE(patient_id, '') = ''",
      [patientId, int.tryParse(existing.id) ?? existing.id],
    );
    // Keyed by the server id, which an unstamped row only just received.
    for (final fhir in {server.fhirId, existing.fhirId}) {
      final cached = fhir == null ? null : index.byFhir[fhir];
      if (cached != null) {
        index.byFhir[fhir!] = cached.copyWith(patientId: patientId);
      }
    }
  }

  /// No-op under Spice identity — merge keeps the local row.
  @Deprecated('Placeholders are no longer deleted; merge by fhir_id instead')
  Future<void> removeLocalPlaceholders(
      List<HouseholdMemberEntity> incoming) async {
    // Intentionally empty — Option A never deletes the local PK row.
  }

  /// Mark a member active/inactive (Android updateMemberDeceasedStatus).
  Future<void> updateActiveStatus(
    String id, {
    required bool isActive,
    String syncStatus = 'NotSynced',
  }) async {
    await _db.db.update(
      AppDatabase.tableMembers,
      {
        'is_active': isActive ? 1 : 0,
        'sync_status': syncStatus,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [int.tryParse(id) ?? id],
    );
  }

  /// Mark member deceased with reason — mirrors Android
  /// `updateMemberDeceasedReason` (isActive=false, NotSynced).
  Future<void> updateMemberDeceasedReason(
    String id, {
    required bool isActive,
    String? deceasedReason,
    String syncStatus = 'NotSynced',
  }) async {
    await _db.db.update(
      AppDatabase.tableMembers,
      {
        'is_active': isActive ? 1 : 0,
        'deceased_reason': deceasedReason,
        'sync_status': syncStatus,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [int.tryParse(id) ?? id],
    );
  }

  /// Saves an edit of a saved member ([MemberEdit.changesFrom] its current
  /// row) and queues it for sync. Returns false, writing nothing, when the
  /// member is gone or nothing changed.
  ///
  /// The txnId trigger gives the row a new txnId, so the server takes the
  /// edit as new (Spice registerMember sets a fresh txnId on update).
  Future<bool> updateFromEdit(String id, MemberEdit edit) async {
    final before = await getById(id);
    if (before == null) return false;
    final changes = edit.changesFrom(before);
    if (changes.isEmpty) return false;
    await _db.db.update(
      AppDatabase.tableMembers,
      {
        ...changes,
        'sync_status': 'NotSynced',
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [int.tryParse(id) ?? id],
    );
    return true;
  }

  /// Copies the household head's new [phone] to the active members whose
  /// phone category is "Household head", and queues each for sync (Spice
  /// `updatePhoneNumberForMembersByCategory`). The head's own row is left
  /// out. Returns how many members changed.
  Future<int> copyHeadPhoneToMembers({
    required String householdId,
    required String headMemberId,
    required String? phone,
  }) {
    const match = 'household_id = ? AND id != ? AND is_active = 1 '
        // 'Head of Household' covers rows saved before v62 stored option ids.
        "AND phone_number_category IN ('household_head', 'Head of Household') "
        'AND phone IS NOT ?';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final args = [
      int.tryParse(householdId) ?? householdId,
      int.tryParse(headMemberId) ?? headMemberId,
      phone,
    ];
    return _db.db.transaction((tx) async {
      // Patient rows share the member's local PK; update them first, while
      // the members still match, so the patient list shows the new phone.
      await tx.rawUpdate(
        'UPDATE ${AppDatabase.tablePatients} SET phone = ?, updated_at = ? '
        'WHERE id IN (SELECT id FROM ${AppDatabase.tableMembers} '
        'WHERE $match)',
        [phone, nowMs, ...args],
      );
      return tx.rawUpdate(
        'UPDATE ${AppDatabase.tableMembers} '
        "SET phone = ?, sync_status = 'NotSynced', updated_at = ? "
        'WHERE $match',
        [phone, nowMs, ...args],
      );
    });
  }

  /// Sync statuses of a row with a local change. A pull leaves these rows
  /// alone: their change hasn't reached the server yet, or is on its way
  /// (a stuck InProgress row is reopened by [resetStuckInProgress]).
  /// Failed is not here: the server rejected that
  /// change, so the pull brings back the server's copy, as in Spice.
  static const _localEditStatuses = {
    'NotSynced',
    'NetworkError',
    'Pending',
    'InProgress',
  };

  static const _pendingStatuses = ['NotSynced', 'NetworkError', 'Pending'];

  /// [includeFailed] mirrors `LocalAssessmentDao`'s Manual/Initial-sync
  /// retry: without it, a member the server rejected (`'Failed'`) has no way
  /// back into any of these queries and silently drops out of the pending
  /// count forever.
  static List<String> _statusesFor({required bool includeFailed}) =>
      includeFailed ? [..._pendingStatuses, 'Failed'] : _pendingStatuses;

  /// Members waiting to push via offline-sync/create (new babies, etc.).
  ///
  /// Only rows that were locally created for createHouseHoldMember — mothers
  /// marked inactive keep their prior sync_status and are excluded.
  Future<List<HouseholdMemberEntity>> getUnsynced({
    bool includeFailed = false,
  }) async {
    final statuses = ['NotSynced', 'Pending', if (includeFailed) 'Failed'];
    final ph = List.filled(statuses.length, '?').join(',');
    final rows = await _db.db.rawQuery(
      'SELECT * FROM ${AppDatabase.tableMembers} '
      'WHERE sync_status IN ($ph) '
      "AND mother_reference_id IS NOT NULL "
      "AND mother_reference_id != '' "
      'ORDER BY created_at ASC',
      statuses,
    );
    return rows.map(HouseholdMemberEntity.fromDb).toList();
  }

  /// Count of all members waiting for offline-sync/create (Spice parity).
  Future<int> getUnsyncedCount({bool includeFailed = false}) async {
    final statuses = _statusesFor(includeFailed: includeFailed);
    final ph = List.filled(statuses.length, '?').join(',');
    final rows = await _db.db.rawQuery(
      'SELECT COUNT(*) AS c FROM ${AppDatabase.tableMembers} '
      'WHERE sync_status IN ($ph)',
      statuses,
    );
    final c = rows.first['c'];
    return c is num ? c.toInt() : 0;
  }

  /// Count of members the server rejected on the last attempt — surfaced
  /// separately so a permanently-stuck member registration is visible, not
  /// silently dropped from the pending count.
  Future<int> getFailedCount() async {
    final rows = await _db.db.rawQuery(
      'SELECT COUNT(*) AS c FROM ${AppDatabase.tableMembers} '
      "WHERE sync_status = 'Failed'",
    );
    final c = rows.first['c'];
    return c is num ? c.toInt() : 0;
  }

  /// NotSynced members belonging to a NotSynced household (nested under
  /// `households[].householdMembers` — Spice `getAllUnSyncedHouseHoldMembers`).
  Future<List<HouseholdMemberEntity>> getUnsyncedForHousehold(
    String householdLocalId, {
    List<String> excludeIds = const [],
    bool includeFailed = false,
  }) async {
    final statuses = _statusesFor(includeFailed: includeFailed);
    final statusPh = List.filled(statuses.length, '?').join(',');
    final args = <Object?>[
      int.tryParse(householdLocalId) ?? householdLocalId,
      ...statuses,
    ];
    var excludeClause = '';
    if (excludeIds.isNotEmpty) {
      final ePh = List.filled(excludeIds.length, '?').join(',');
      excludeClause = ' AND id NOT IN ($ePh)';
      args.addAll(excludeIds.map((id) => int.tryParse(id) ?? id));
    }
    final rows = await _db.db.rawQuery(
      'SELECT * FROM ${AppDatabase.tableMembers} '
      'WHERE household_id = ? AND sync_status IN ($statusPh) '
      "AND (fhir_id IS NULL OR fhir_id = '')"
      '$excludeClause '
      'ORDER BY created_at ASC',
      args,
    );
    return rows.map(HouseholdMemberEntity.fromDb).toList();
  }

  /// Standalone NotSynced members whose household is already stamped (or has
  /// no household) — Spice `getOtherHouseholdMembers`. Excludes [excludeIds]
  /// already nested under a household payload in the same push.
  Future<List<HouseholdMemberEntity>> getOtherUnsyncedMembers({
    List<String> excludeIds = const [],
    bool includeFailed = false,
  }) async {
    final statuses = _statusesFor(includeFailed: includeFailed);
    final statusPh = List.filled(statuses.length, '?').join(',');
    final args = <Object?>[...statuses];
    var excludeClause = '';
    if (excludeIds.isNotEmpty) {
      final ePh = List.filled(excludeIds.length, '?').join(',');
      excludeClause = ' AND m.id NOT IN ($ePh)';
      args.addAll(excludeIds.map((id) => int.tryParse(id) ?? id));
    }
    final rows = await _db.db.rawQuery(
      'SELECT m.* FROM ${AppDatabase.tableMembers} m '
      'LEFT JOIN ${AppDatabase.tableHouseholds} h ON h.id = m.household_id '
      'WHERE m.sync_status IN ($statusPh) '
      'AND (m.household_id IS NULL OR (h.fhir_id IS NOT NULL AND h.fhir_id != \'\')) '
      '$excludeClause '
      'ORDER BY m.created_at ASC',
      args,
    );
    return rows.map(HouseholdMemberEntity.fromDb).toList();
  }

  /// Flip sync_status for a batch of local member PKs.
  Future<void> updateSyncStatus(List<String> ids, String syncStatus) async {
    if (ids.isEmpty) return;
    final ph = List.filled(ids.length, '?').join(',');
    await _db.db.rawUpdate(
      'UPDATE ${AppDatabase.tableMembers} '
      'SET sync_status = ?, updated_at = ? '
      'WHERE id IN ($ph)',
      [
        syncStatus,
        DateTime.now().millisecondsSinceEpoch,
        ...ids.map((id) => int.tryParse(id) ?? id),
      ],
    );
  }

  /// Mark rows InProgress once the server accepted the push that carried
  /// them, but only rows whose txn_id is still the one sent ([sent], local
  /// id → txn_id). A row edited while the push was being sent keeps its
  /// NotSynced, so the next push sends the edit. A row with no fhir_id is
  /// marked anyway: re-sending it early would be a second create, and the
  /// poll's updateFhirId still leaves it queued once its fhir_id lands.
  Future<void> markInProgressIfUnchanged(Map<String, String?> sent) async {
    if (sent.isEmpty) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await _db.db.transaction((tx) async {
      final batch = tx.batch();
      for (final MapEntry(key: id, value: txn) in sent.entries) {
        batch.rawUpdate(
          'UPDATE ${AppDatabase.tableMembers} '
          "SET sync_status = 'InProgress', updated_at = ? "
          'WHERE id = ? '
          "AND (txn_id IS ? OR fhir_id IS NULL OR fhir_id = '')",
          [nowMs, int.tryParse(id) ?? id, txn],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Reclaim rows left InProgress after a killed push (age-gated).
  Future<int> resetStuckInProgress({
    Duration olderThan = const Duration(minutes: 15),
  }) async {
    final cutoff =
        DateTime.now().subtract(olderThan).millisecondsSinceEpoch;
    return _db.db.rawUpdate(
      'UPDATE ${AppDatabase.tableMembers} '
      "SET sync_status = 'NotSynced', updated_at = ? "
      "WHERE sync_status = 'InProgress' AND updated_at < ?",
      [DateTime.now().millisecondsSinceEpoch, cutoff],
    );
  }

  /// Mark members as successfully synced.
  Future<void> markSynced(List<String> ids) async {
    if (ids.isEmpty) return;
    await updateSyncStatus(ids, 'Success');
  }

  /// Get all members for a household (LOCAL query, no network).
  /// [householdId] is the local households.id (numeric string).
  Future<List<HouseholdMemberEntity>> getByHouseholdId(String householdId) async {
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: 'household_id = ?',
      whereArgs: [int.tryParse(householdId) ?? householdId],
      orderBy: 'name ASC',
    );
    return rows.map(HouseholdMemberEntity.fromDb).toList();
  }

  /// Also resolve by household FHIR id (for screens that still pass server ids).
  Future<List<HouseholdMemberEntity>> getByHouseholdFhirId(
      String householdFhirId) async {
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: 'household_fhir_id = ?',
      whereArgs: [householdFhirId],
      orderBy: 'name ASC',
    );
    return rows.map(HouseholdMemberEntity.fromDb).toList();
  }

  /// Local member id → FHIR id (Spice [getMemberFhirIdsByLocalIds]).
  Future<Map<int, String?>> fhirIdsByLocalIds(List<int> localIds) async {
    if (localIds.isEmpty) return {};
    final ph = List.filled(localIds.length, '?').join(',');
    final rows = await _db.db.rawQuery(
      'SELECT id, fhir_id FROM ${AppDatabase.tableMembers} WHERE id IN ($ph)',
      localIds,
    );
    return {
      for (final r in rows) r['id'] as int: r['fhir_id'] as String?,
    };
  }

  /// Get member by local ID, falling back to fhir_id for legacy callers.
  Future<HouseholdMemberEntity?> getById(String id) async {
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: 'id = ?',
      whereArgs: [int.tryParse(id) ?? id],
      limit: 1,
    );
    if (rows.isNotEmpty) return HouseholdMemberEntity.fromDb(rows.first);
    return getByFhirId(id);
  }

  /// Whether another member on this phone already holds [qrCode].
  ///
  /// Spice `MemberDAO.getMemberByQRCode`: the check is local only, and
  /// [excludeMemberId] (the member being edited) is skipped so its own code
  /// is not reported as taken.
  Future<bool> isQrCodeTaken(String qrCode, {String? excludeMemberId}) async {
    final code = qrCode.trim();
    if (code.isEmpty) return false;
    final exclude = excludeMemberId == null || excludeMemberId.isEmpty
        ? null
        : (int.tryParse(excludeMemberId) ?? excludeMemberId);
    final rows = await _db.db.rawQuery(
      'SELECT 1 FROM ${AppDatabase.tableMembers} '
      'WHERE qr_code = ?${exclude == null ? '' : ' AND id != ?'} '
      'LIMIT 1',
      [code, ?exclude],
    );
    return rows.isNotEmpty;
  }

  /// Members saved with ID number [number] (LOCAL, no network), leaving out
  /// member [excludeMemberId] (the one being edited). NID and BRN share the
  /// `national_id` column, so the caller matches the type.
  Future<List<HouseholdMemberEntity>> findByIdNumber(
    String number, {
    String? excludeMemberId,
  }) async {
    final v = number.trim();
    if (v.isEmpty) return const [];
    final exclude = excludeMemberId == null || excludeMemberId.isEmpty
        ? null
        : (int.tryParse(excludeMemberId) ?? excludeMemberId);
    final rows = await _db.db.rawQuery(
      'SELECT * FROM ${AppDatabase.tableMembers} '
      'WHERE national_id = ?${exclude == null ? '' : ' AND id != ?'} '
      'ORDER BY is_active DESC, name ASC',
      [v, ?exclude],
    );
    return rows.map(HouseholdMemberEntity.fromDb).toList();
  }

  /// ID types saved with ID number [number]; see [findByIdNumber].
  Future<List<String?>> idTypesForNumber(
    String number, {
    String? excludeMemberId,
  }) async => [
        for (final m
            in await findByIdNumber(number, excludeMemberId: excludeMemberId))
          m.idType,
      ];

  /// Get member by patient ID (LOCAL query, no network).
  Future<HouseholdMemberEntity?> getByPatientId(String patientId) async {
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: 'patient_id = ?',
      whereArgs: [patientId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return HouseholdMemberEntity.fromDb(rows.first);
  }

  /// Bulk lookup of inactive (deceased) members keyed by member id and
  /// [patient_id] — mirrors [getByPatientId] / [getById] resolution used when
  /// starting a visit.
  Future<Map<String, String?>> deceasedLookupByIds(
    Iterable<String> lookupIds,
  ) async {
    final ids = lookupIds.where((id) => id.trim().isNotEmpty).toSet();
    if (ids.isEmpty) return const {};

    final placeholders = List.filled(ids.length, '?').join(',');
    final args = [...ids, ...ids];
    final rows = await _db.db.rawQuery(
      'SELECT id, patient_id, deceased_reason '
      'FROM ${AppDatabase.tableMembers} '
      'WHERE is_active = 0 '
      'AND (id IN ($placeholders) OR patient_id IN ($placeholders))',
      args,
    );

    final result = <String, String?>{};
    for (final row in rows) {
      final reason = row['deceased_reason'] as String?;
      final memberId = row['id']?.toString();
      final patientId = row['patient_id'] as String?;
      if (memberId != null && ids.contains(memberId)) {
        result[memberId] = reason;
      }
      if (patientId != null &&
          patientId.isNotEmpty &&
          ids.contains(patientId)) {
        result[patientId] = reason;
      }
    }
    return result;
  }

  /// Get member by national ID (LOCAL query, no network).
  Future<HouseholdMemberEntity?> getByNationalId(String nid) async {
    if (nid.trim().isEmpty) return null;
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: 'national_id = ?',
      whereArgs: [nid.trim()],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return HouseholdMemberEntity.fromDb(rows.first);
  }

  /// Members whose national ID is exactly [nid] (LOCAL, no network), active
  /// members first. Exact only: a 10-digit NID must not match a 17-digit one
  /// or a phone number that contains it.
  Future<List<HouseholdMemberEntity>> findByNationalId(String nid) =>
      _findExact('national_id', nid);

  /// Members linked to the QR card [code] (LOCAL, no network), active members
  /// first.
  Future<List<HouseholdMemberEntity>> findByQrCode(String code) =>
      _findExact('qr_code', code);

  Future<List<HouseholdMemberEntity>> _findExact(
    String column,
    String value,
  ) async {
    final v = value.trim();
    if (v.isEmpty) return const [];
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: '$column = ?',
      whereArgs: [v],
      orderBy: 'is_active DESC, name ASC',
      limit: 20,
    );
    return rows.map(HouseholdMemberEntity.fromDb).toList();
  }

  /// Search members by name (LOCAL query, no network).
  Future<List<HouseholdMemberEntity>> searchByName(String query, {int limit = 50}) async {
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: 'name LIKE ?',
      whereArgs: ['%$query%'],
      orderBy: 'name ASC',
      limit: limit,
    );
    debugPrint('[MemberDao] searchByName q="$query" hits=${rows.length}');
    return rows.map(HouseholdMemberEntity.fromDb).toList();
  }

  /// Get all members for villages (LOCAL query).
  Future<List<HouseholdMemberEntity>> getByVillageIds(List<String> villageIds) async {
    if (villageIds.isEmpty) {
      final rows = await _db.db.query(AppDatabase.tableMembers, orderBy: 'name ASC');
      return rows.map(HouseholdMemberEntity.fromDb).toList();
    }
    final placeholders = List.filled(villageIds.length, '?').join(',');
    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: 'village_id IN ($placeholders)',
      whereArgs: villageIds,
      orderBy: 'name ASC',
    );
    return rows.map(HouseholdMemberEntity.fromDb).toList();
  }

  /// Count members in local DB.
  Future<int> count() async {
    final rows = await _db.db.rawQuery(
        'SELECT COUNT(*) AS c FROM ${AppDatabase.tableMembers}');
    final c = rows.first['c'];
    if (c is int) return c;
    if (c is num) return c.toInt();
    return 0;
  }

  /// Get all members grouped by household ID with optional SS/village/sub-village filters.
  /// Returns members grouped by household_id, with optional location filters.
  ///
  /// village_id / sub_village_id / shasthya_shebika_id are populated by the
  /// sync enrichment step (offline_sync_service propagates them from household
  /// referenceId → villageId maps). Filters work correctly after the first sync
  /// that ran with the enrichment code in place.
  Future<Map<String, List<HouseholdMemberEntity>>> getAllGroupedByHousehold({
    String? villageId,
    String? subVillageId,
    String? shasthyaShebikaId,
    List<String>? subVillageIds, // IN clause — used for SS filter
  }) async {
    final whereClauses = <String>[];
    final whereArgs = <dynamic>[];

    if (villageId != null) {
      whereClauses.add('village_id = ?');
      whereArgs.add(villageId);
    }
    if (subVillageId != null) {
      whereClauses.add('sub_village_id = ?');
      whereArgs.add(subVillageId);
    }
    final effectiveSvIds =
        subVillageIds?.isNotEmpty == true ? subVillageIds : null;
    if (effectiveSvIds != null) {
      final ph = List.filled(effectiveSvIds.length, '?').join(',');
      whereClauses.add('sub_village_id IN ($ph)');
      whereArgs.addAll(effectiveSvIds);
    } else if (shasthyaShebikaId != null) {
      whereClauses.add('shasthya_shebika_id = ?');
      whereArgs.add(shasthyaShebikaId);
    }

    if (whereClauses.isNotEmpty) {
      final sample = await _db.db.rawQuery('''
        SELECT DISTINCT village_id, sub_village_id, shasthya_shebika_id
        FROM ${AppDatabase.tableMembers}
        WHERE village_id IS NOT NULL OR sub_village_id IS NOT NULL OR shasthya_shebika_id IS NOT NULL
        LIMIT 5
      ''');
      debugPrint('[MemberDao] Filter args: villageId=$villageId subVillageId=$subVillageId '
          'shebikaId=$shasthyaShebikaId subVillageIds=$subVillageIds');
      debugPrint('[MemberDao] DB sample (village/subVillage/shebika): $sample');
    }

    final rows = await _db.db.query(
      AppDatabase.tableMembers,
      where: whereClauses.isEmpty ? null : whereClauses.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'household_id, name ASC',
    );

    // Group by stable local household_id (Spice FK). No UUID/FHIR dual-key
    // normalization needed under Option A.
    final grouped = <String, List<HouseholdMemberEntity>>{};
    for (final row in rows) {
      final member = HouseholdMemberEntity.fromDb(row);
      final key = member.householdId ?? '';
      grouped.putIfAbsent(key, () => []).add(member);
    }
    return grouped;
  }

  /// Back-propagates village/sub-village to member rows that still have NULL
  /// village_id after a previous sync that ran without the enrichment step.
  /// [hhRefToVillage] maps household.referenceId → villageId.
  /// [hhRefToSubVillage] maps household.referenceId → subVillageId (optional).
  Future<void> propagateVillageFromHouseholds(
    Map<String, String> hhRefToVillage, {
    Map<String, String> hhRefToSubVillage = const {},
  }) async {
    if (hhRefToVillage.isEmpty) return;
    final rows = await _db.db.rawQuery(
      'SELECT id, household_id FROM ${AppDatabase.tableMembers} '
      'WHERE village_id IS NULL AND household_id IS NOT NULL',
    );
    if (rows.isEmpty) return;
    final batch = _db.db.batch();
    int count = 0;
    for (final row in rows) {
      final memberId = row['id']?.toString();
      final householdId = row['household_id']?.toString();
      if (memberId == null || householdId == null) continue;
      final villageId = hhRefToVillage[householdId];
      if (villageId == null) continue;
      final updates = <String, dynamic>{'village_id': villageId};
      final svId = hhRefToSubVillage[householdId];
      if (svId != null) updates['sub_village_id'] = svId;
      batch.update(
        AppDatabase.tableMembers,
        updates,
        where: 'id = ?',
        whereArgs: [memberId],
      );
      count++;
    }
    if (count > 0) {
      await batch.commit(noResult: true);
      debugPrint('[MemberDao] Propagated village_id to $count member records');
    }
  }

  /// SQL JOIN-based village propagation — derives village/sub-village directly
  /// from the households table instead of an in-memory map.
  /// Requires households to have village_id populated first (e.g. after
  /// _syncHouseholdsAndMembers upserts them from the household-list API).
  /// Works correctly because members.household_id = households.id (1152/1155
  /// members link via this join in practice).
  Future<void> propagateVillageFromHouseholdTable() async {
    final db = _db.db;
    // No village_id IS NULL guard — bundle sets API-internal IDs (e.g. 5);
    // household table has static-data IDs (e.g. 26) after _syncHouseholdsAndMembers.
    // Unconditional overwrite ensures filter-correct IDs win.
    final villageResult = await db.rawUpdate('''
      UPDATE ${AppDatabase.tableMembers}
      SET village_id = (
        SELECT village_id FROM ${AppDatabase.tableHouseholds}
        WHERE id = ${AppDatabase.tableMembers}.household_id
        AND village_id IS NOT NULL
      )
      WHERE household_id IS NOT NULL
      AND EXISTS (
        SELECT 1 FROM ${AppDatabase.tableHouseholds}
        WHERE id = ${AppDatabase.tableMembers}.household_id
        AND village_id IS NOT NULL
      )
    ''');
    if (villageResult > 0) {
      debugPrint('[MemberDao] JOIN propagation: village_id→$villageResult rows');
    }
  }

  /// Propagates static-data sub_village_id to ALL member rows in each
  /// household (including bundle-synced rows whose IDs differ from the
  /// household/member list rows). Call after upsertMany in _syncHouseholdsAndMembers.
  Future<void> propagateSubVillageFromMap(Map<String, String> hhIdToSvId) async {
    if (hhIdToSvId.isEmpty) return;
    final batch = _db.db.batch();
    for (final entry in hhIdToSvId.entries) {
      batch.rawUpdate(
        'UPDATE ${AppDatabase.tableMembers} SET sub_village_id = ? WHERE household_id = ?',
        [entry.value, entry.key],
      );
    }
    await batch.commit(noResult: true);
    debugPrint('[MemberDao] propagateSubVillageFromMap: ${hhIdToSvId.length} household groups updated');
  }

  /// Returns distinct (villageId, villageName) pairs for filter UI.
  ///
  /// Grouped by village_id (not `DISTINCT village_id, village_name`) so a
  /// village_id that was synced with more than one village_name spelling
  /// still yields exactly one row. Two rows sharing a `value` would make the
  /// filter-tab UI mark both tabs active for a single selection, since tab
  /// selection is compared by that value alone.
  Future<List<({String id, String name})>> getDistinctVillages() async {
    final rows = await _db.db.rawQuery('''
      SELECT village_id, MIN(NULLIF(TRIM(village_name), '')) AS village_name
      FROM ${AppDatabase.tableMembers}
      WHERE village_id IS NOT NULL AND village_id != ''
      GROUP BY village_id
      ORDER BY COALESCE(MIN(NULLIF(TRIM(village_name), '')), village_id) ASC
    ''');
    return rows.map((r) {
      final id = r['village_id'].toString();
      final name = (r['village_name'] as String?)?.trim();
      return (id: id, name: (name != null && name.isNotEmpty) ? name : id);
    }).toList();
  }

  /// Returns distinct (subVillageId, subVillageName) pairs for filter UI.
  ///
  /// Grouped by sub_village_id (not `DISTINCT sub_village_id,
  /// sub_village_name`) for the same reason as [getDistinctVillages]: a
  /// sub_village_id synced with more than one name spelling must still
  /// yield exactly one row, or filter-tab selection (compared by value)
  /// would mark two tabs active for a single tap.
  Future<List<({String id, String name})>> getDistinctSubVillages({
    String? villageId,
  }) async {
    final where = villageId != null
        ? 'sub_village_id IS NOT NULL AND sub_village_id != \'\' AND village_id = ?'
        : 'sub_village_id IS NOT NULL AND sub_village_id != \'\'';
    final rows = await _db.db.rawQuery(
      '''
      SELECT sub_village_id, MIN(NULLIF(TRIM(sub_village_name), '')) AS sub_village_name
      FROM ${AppDatabase.tableMembers}
      WHERE $where
      GROUP BY sub_village_id
      ORDER BY COALESCE(MIN(NULLIF(TRIM(sub_village_name), '')), sub_village_id) ASC
      ''',
      villageId != null ? [villageId] : null,
    );
    return rows.map((r) {
      final id = r['sub_village_id'].toString();
      final name = (r['sub_village_name'] as String?)?.trim();
      return (id: id, name: (name != null && name.isNotEmpty) ? name : id);
    }).toList();
  }

  /// Returns distinct shasthyaShebikaId values (with label) for filter UI.
  Future<List<({String id, String name})>> getDistinctShebikas({
    String? villageId,
    String? subVillageId,
  }) async {
    final whereClauses = [
      'shasthya_shebika_id IS NOT NULL',
      "shasthya_shebika_id != ''",
    ];
    final args = <dynamic>[];
    if (villageId != null) {
      whereClauses.add('village_id = ?');
      args.add(villageId);
    }
    if (subVillageId != null) {
      whereClauses.add('sub_village_id = ?');
      args.add(subVillageId);
    }
    final rows = await _db.db.rawQuery(
      '''
      SELECT DISTINCT shasthya_shebika_id
      FROM ${AppDatabase.tableMembers}
      WHERE ${whereClauses.join(' AND ')}
      ORDER BY shasthya_shebika_id ASC
      ''',
      args.isEmpty ? null : args,
    );
    return rows.map((r) {
      final id = r['shasthya_shebika_id'].toString();
      return (id: id, name: 'SS $id');
    }).toList();
  }

  /// Get member counts per household (single query - for list view).
  Future<Map<String, int>> getMemberCountsByHousehold() async {
    final rows = await _db.db.rawQuery('''
      SELECT household_id, COUNT(*) as count 
      FROM ${AppDatabase.tableMembers} 
      GROUP BY household_id
    ''');
    final counts = <String, int>{};
    for (final row in rows) {
      final hhId = row['household_id']?.toString();
      final count = row['count'] as int? ?? 0;
      if (hhId != null) {
        counts[hhId] = count;
      }
    }
    return counts;
  }

  /// Bulk-lookup: any known member identifier → the local patient key.
  ///
  /// Servers refer to a member by whichever id they hold: the backend PK
  /// (`fhir_id` under the Spice identity model — this is what assessment
  /// history's `householdMemberId` carries), the `reference_id` we echoed on
  /// push, or a separate `patient_id`. All of them resolve to `members.id`,
  /// because that is the value `_memberToPatient` writes as `patients.id` and
  /// therefore the key every side table (programmes, follow-ups, assessments,
  /// encounters, referrals) must use for the worklist join to find them.
  Future<Map<String, String>> patientIdsByMemberIds(List<String> memberIds) async {
    if (memberIds.isEmpty) return const {};
    final ph = List.filled(memberIds.length, '?').join(',');
    final rows = await _db.db.rawQuery(
      'SELECT id, fhir_id, reference_id, patient_id '
      'FROM ${AppDatabase.tableMembers} '
      'WHERE id IN ($ph) OR fhir_id IN ($ph) OR reference_id IN ($ph) '
      'OR patient_id IN ($ph)',
      [...memberIds, ...memberIds, ...memberIds, ...memberIds],
    );
    final result = <String, String>{};
    for (final row in rows) {
      final localId = row['id']?.toString();
      if (localId == null || localId.isEmpty) continue;
      for (final alias in [
        localId,
        row['fhir_id'],
        row['reference_id'],
        row['patient_id'],
      ]) {
        final key = alias?.toString();
        if (key != null && key.isNotEmpty) result[key] = localId;
      }
    }
    return result;
  }

  /// No-op — kept for call-site compatibility.
  ///
  /// Previously filled blank `patient_id` with the local member PK. That diverged
  /// from Spice (`HouseholdMember.patient_id` stays null until the server
  /// assigns it) and caused assessment sync to emit local ids like `"279"`.
  /// Household / patient joins already fall back to `members.id` when
  /// `patient_id` is empty.
  Future<int> backfillPatientIds() async => 0;

  /// Returns all member/patient IDs whose sub_village_id is in [subVillageIds].
  Future<Set<String>> getPatientIdsBySubVillages(List<String> subVillageIds) async {
    if (subVillageIds.isEmpty) return const {};
    final ph = List.filled(subVillageIds.length, '?').join(',');
    final rows = await _db.db.rawQuery(
      'SELECT id, patient_id FROM ${AppDatabase.tableMembers} WHERE sub_village_id IN ($ph)',
      subVillageIds,
    );
    final ids = <String>{};
    for (final row in rows) {
      final id = row['id'];
      final patientId = row['patient_id'];
      if (id != null) ids.add(id.toString());
      if (patientId != null) ids.add(patientId.toString());
    }
    return ids;
  }

  /// IDs assigned to this SK — from the patients table, plus member entity IDs
  /// only when that member is linked to an assigned patient (id or patient_id match).
  Future<Set<String>> getMyPatientIds() async {
    final ids = <String>{};

    final patientRows = await _db.db.rawQuery(
        'SELECT id, patient_id FROM ${AppDatabase.tablePatients}');
    for (final row in patientRows) {
      final id = row['id'];
      final patientId = row['patient_id'];
      if (id != null) ids.add(id.toString());
      if (patientId != null) ids.add(patientId.toString());
    }

    if (ids.isEmpty) return ids;

    // Bridge member IDs only for rows tied to an assigned patient — not every member.
    final placeholders = List.filled(ids.length, '?').join(',');
    final memberRows = await _db.db.rawQuery(
      'SELECT id, patient_id FROM ${AppDatabase.tableMembers} '
      'WHERE id IN ($placeholders) OR patient_id IN ($placeholders)',
      [...ids, ...ids],
    );
    for (final row in memberRows) {
      final memberId = row['id'];
      final memberPatientId = row['patient_id'];
      if (memberId != null) ids.add(memberId.toString());
      if (memberPatientId != null) ids.add(memberPatientId.toString());
    }

    return ids;
  }

  /// Count members for a specific household.
  Future<int> countByHousehold(String householdId) async {
    final rows = await _db.db.rawQuery(
        'SELECT COUNT(*) AS c FROM ${AppDatabase.tableMembers} WHERE household_id = ?',
        [householdId]);
    final c = rows.first['c'];
    if (c is int) return c;
    if (c is num) return c.toInt();
    return 0;
  }

  /// Sets village_id on ALL member rows. Called after bundle persist when the
  /// bundle returns API-internal village IDs (e.g. 5) but the sync was
  /// triggered with the static-data village ID (e.g. 26). Single-village syncs
  /// guarantee every member row belongs to that village.
  Future<void> setVillageIdForAll(String villageId) async {
    final count = await _db.db.rawUpdate(
      'UPDATE ${AppDatabase.tableMembers} SET village_id = ?',
      [villageId],
    );
    debugPrint('[MemberDao] setVillageIdForAll: $count rows → village_id=$villageId');
  }

  /// Delete all members (used before full sync).
  Future<void> deleteAll() async {
    await _db.db.delete(AppDatabase.tableMembers);
  }
}

class _MemberMergeIndex {
  _MemberMergeIndex({
    required this.byFhir,
    required this.unstampedByRef,
  });

  final Map<String, HouseholdMemberEntity> byFhir;
  final Map<String, HouseholdMemberEntity> unstampedByRef;
}
