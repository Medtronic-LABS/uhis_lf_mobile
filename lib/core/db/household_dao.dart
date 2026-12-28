import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'merge_values.dart';

/// Entity representing a household stored locally.
///
/// Spice-parity identity:
/// * [id] — local autoincrement PK (stable forever; Dart string form of Long)
/// * [fhirId] — server id, stamped by status API / pull merge
/// * [referenceId] — wire correlation (equals [id] for rows we enrolled)
class HouseholdEntity {
  const HouseholdEntity({
    required this.id,
    this.fhirId,
    this.referenceId,
    this.householdNo,
    this.name,
    this.village,
    this.villageId,
    this.subVillageId,
    this.subVillageName,
    this.memberCount,
    this.landmark,
    this.headPhoneNumber,
    this.headPhoneNumberCategory,
    this.latitude,
    this.longitude,
    this.isOwnedAnImprovedLatrine = false,
    this.isOwnedHandWashingFacilityWithSoap = false,
    this.isOwnedATreatedBedNet = false,
    this.bedNetCount,
    this.householdType,
    this.householdHeadOccupation,
    this.otherOccupation,
    this.monthlyIncome,
    this.monthlyIncomeRange,
    this.disabilityPersonsCount,
    this.shasthyaShebikaId,
    this.createdBySpiceUserId,
    this.registeredOnDevice = false,
    this.txnId,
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
  final String? referenceId;
  final String? householdNo;
  final String? name;

  /// Parent village name / id — never the sub-village (see [subVillageId]).
  final String? village;
  final String? villageId;
  final String? subVillageId;
  final String? subVillageName;
  final int? memberCount;
  final String? landmark;
  final String? headPhoneNumber;
  final String? headPhoneNumberCategory;
  final double? latitude;
  final double? longitude;
  final bool isOwnedAnImprovedLatrine;
  final bool isOwnedHandWashingFacilityWithSoap;
  final bool isOwnedATreatedBedNet;
  final int? bedNetCount;

  // Spice HouseHold registration fields. Stored so every create payload —
  // first send and Offline Sync retry alike — is built from this row
  // (see HouseholdWireBuilder) instead of from in-memory form state.

  /// Option id from field_library `household_type`: `BRACVO` / `BRACNVO`.
  final String? householdType;
  final String? householdHeadOccupation;
  final String? otherOccupation;
  final double? monthlyIncome;
  final String? monthlyIncomeRange;
  final int? disabilityPersonsCount;

  /// Shasthya Shebika (SS) assigned to the household — not the SK user.
  final String? shasthyaShebikaId;
  final String? createdBySpiceUserId;

  /// Registered on this phone by this build (v63+), so the row holds every
  /// field the household was created with. Only such a household may be
  /// re-sent as an update: the server's household update blanks every field
  /// it is not sent, and a pulled or older row lacks some of them.
  final bool registeredOnDevice;

  /// Offline-sync idempotency key. Owned by SQLite triggers
  /// (AppDatabase._createTxnIdTriggers): read here, never written by [toDb].
  final String? txnId;
  final String? version;
  final String? lastUpdated;
  final int? createdAt;
  final int? updatedAt;
  final String syncStatus;
  final String? rawJson;

  /// Row map for insert/update. Omits [id] when empty/`0` so SQLite can
  /// autoincrement (mirrors Room `@PrimaryKey(autoGenerate = true)`).
  Map<String, dynamic> toDb({bool includeId = true}) {
    final map = <String, dynamic>{
      'fhir_id': fhirId,
      'reference_id': referenceId,
      'household_no': householdNo,
      'name': name,
      'village': village,
      'village_id': villageId,
      'sub_village_id': subVillageId,
      'sub_village_name': subVillageName,
      'member_count': memberCount,
      'landmark': landmark,
      'head_phone_number': headPhoneNumber,
      'head_phone_number_category': headPhoneNumberCategory,
      'latitude': latitude,
      'longitude': longitude,
      'is_owned_an_improved_latrine': isOwnedAnImprovedLatrine ? 1 : 0,
      'is_owned_hand_washing_facility': isOwnedHandWashingFacilityWithSoap ? 1 : 0,
      'is_owned_a_treated_bed_net': isOwnedATreatedBedNet ? 1 : 0,
      'bed_net_count': bedNetCount,
      'household_type': householdType,
      'household_head_occupation': householdHeadOccupation,
      'other_occupation': otherOccupation,
      'monthly_income': monthlyIncome,
      'monthly_income_range': monthlyIncomeRange,
      'disability_persons_count': disabilityPersonsCount,
      'shasthya_shebika_id': shasthyaShebikaId,
      'created_by_spice_user_id': createdBySpiceUserId,
      'registered_on_device': registeredOnDevice ? 1 : 0,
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

  HouseholdEntity copyWith({
    String? id,
    String? fhirId,
    String? referenceId,
    String? householdNo,
    String? name,
    String? village,
    String? villageId,
    String? subVillageId,
    String? subVillageName,
    int? memberCount,
    String? landmark,
    String? headPhoneNumber,
    String? headPhoneNumberCategory,
    double? latitude,
    double? longitude,
    bool? isOwnedAnImprovedLatrine,
    bool? isOwnedHandWashingFacilityWithSoap,
    bool? isOwnedATreatedBedNet,
    int? bedNetCount,
    String? householdType,
    String? householdHeadOccupation,
    String? otherOccupation,
    double? monthlyIncome,
    String? monthlyIncomeRange,
    int? disabilityPersonsCount,
    String? shasthyaShebikaId,
    String? createdBySpiceUserId,
    bool? registeredOnDevice,
    String? version,
    String? lastUpdated,
    int? createdAt,
    int? updatedAt,
    String? syncStatus,
    String? rawJson,
  }) {
    return HouseholdEntity(
      id: id ?? this.id,
      fhirId: fhirId ?? this.fhirId,
      referenceId: referenceId ?? this.referenceId,
      householdNo: householdNo ?? this.householdNo,
      name: name ?? this.name,
      village: village ?? this.village,
      villageId: villageId ?? this.villageId,
      subVillageId: subVillageId ?? this.subVillageId,
      subVillageName: subVillageName ?? this.subVillageName,
      memberCount: memberCount ?? this.memberCount,
      landmark: landmark ?? this.landmark,
      headPhoneNumber: headPhoneNumber ?? this.headPhoneNumber,
      headPhoneNumberCategory:
          headPhoneNumberCategory ?? this.headPhoneNumberCategory,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      isOwnedAnImprovedLatrine:
          isOwnedAnImprovedLatrine ?? this.isOwnedAnImprovedLatrine,
      isOwnedHandWashingFacilityWithSoap: isOwnedHandWashingFacilityWithSoap ??
          this.isOwnedHandWashingFacilityWithSoap,
      isOwnedATreatedBedNet:
          isOwnedATreatedBedNet ?? this.isOwnedATreatedBedNet,
      bedNetCount: bedNetCount ?? this.bedNetCount,
      householdType: householdType ?? this.householdType,
      householdHeadOccupation:
          householdHeadOccupation ?? this.householdHeadOccupation,
      otherOccupation: otherOccupation ?? this.otherOccupation,
      monthlyIncome: monthlyIncome ?? this.monthlyIncome,
      monthlyIncomeRange: monthlyIncomeRange ?? this.monthlyIncomeRange,
      disabilityPersonsCount:
          disabilityPersonsCount ?? this.disabilityPersonsCount,
      shasthyaShebikaId: shasthyaShebikaId ?? this.shasthyaShebikaId,
      createdBySpiceUserId: createdBySpiceUserId ?? this.createdBySpiceUserId,
      registeredOnDevice: registeredOnDevice ?? this.registeredOnDevice,
      txnId: txnId,
      version: version ?? this.version,
      lastUpdated: lastUpdated ?? this.lastUpdated,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      syncStatus: syncStatus ?? this.syncStatus,
      rawJson: rawJson ?? this.rawJson,
    );
  }

  factory HouseholdEntity.fromDb(Map<String, dynamic> row) {
    return HouseholdEntity(
      id: row['id']?.toString() ?? '',
      fhirId: row['fhir_id'] as String?,
      referenceId: row['reference_id'] as String?,
      householdNo: row['household_no'] as String?,
      name: row['name'] as String?,
      village: row['village'] as String?,
      villageId: row['village_id'] as String?,
      subVillageId: row['sub_village_id'] as String?,
      subVillageName: row['sub_village_name'] as String?,
      memberCount: row['member_count'] as int?,
      landmark: row['landmark'] as String?,
      headPhoneNumber: row['head_phone_number'] as String?,
      headPhoneNumberCategory: row['head_phone_number_category'] as String?,
      latitude: (row['latitude'] as num?)?.toDouble(),
      longitude: (row['longitude'] as num?)?.toDouble(),
      isOwnedAnImprovedLatrine:
          (row['is_owned_an_improved_latrine'] as int?) == 1,
      isOwnedHandWashingFacilityWithSoap:
          (row['is_owned_hand_washing_facility'] as int?) == 1,
      isOwnedATreatedBedNet: (row['is_owned_a_treated_bed_net'] as int?) == 1,
      bedNetCount: row['bed_net_count'] as int?,
      householdType: row['household_type'] as String?,
      householdHeadOccupation: row['household_head_occupation'] as String?,
      otherOccupation: row['other_occupation'] as String?,
      monthlyIncome: (row['monthly_income'] as num?)?.toDouble(),
      monthlyIncomeRange: row['monthly_income_range'] as String?,
      disabilityPersonsCount: row['disability_persons_count'] as int?,
      shasthyaShebikaId: row['shasthya_shebika_id']?.toString(),
      createdBySpiceUserId: row['created_by_spice_user_id']?.toString(),
      registeredOnDevice: (row['registered_on_device'] as int?) == 1,
      txnId: row['txn_id'] as String?,
      version: row['version'] as String?,
      lastUpdated: row['last_updated'] as String?,
      createdAt: row['created_at'] as int?,
      updatedAt: row['updated_at'] as int?,
      syncStatus: row['sync_status'] as String? ?? 'Success',
      rawJson: row['raw_json'] as String?,
    );
  }

  /// Parse a fetch-synced-data / create-status household JSON.
  ///
  /// Spice mapping: JSON `id` → [fhirId], JSON `referenceId` → correlation.
  /// Local [id] is assigned by [HouseholdDao.insertOrUpdateFromBE], not here.
  factory HouseholdEntity.fromApiJson(Map<String, dynamic> json) {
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

    int? parseInt(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v.trim());
      return null;
    }

    double? parseDouble(dynamic v) {
      if (v is double) return v;
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v.trim());
      return null;
    }

    int? createdAt;
    int? updatedAt;
    final createdAtVal = json['createdAt'] ?? json['created_at'];
    final updatedAtVal = json['updatedAt'] ?? json['updated_at'];
    if (createdAtVal is int) createdAt = createdAtVal;
    if (createdAtVal is num) createdAt = createdAtVal.toInt();
    if (updatedAtVal is int) updatedAt = updatedAtVal;
    if (updatedAtVal is num) updatedAt = updatedAtVal.toInt();

    final memberCount = parseInt(json['noOfPeople'] ??
        json['memberCount'] ??
        json['member_count'] ??
        json['numberOfMembers']);

    final fhirId = str('id');
    final referenceId = str('referenceId');

    return HouseholdEntity(
      // Placeholder — insertOrUpdateFromBE assigns/keeps the local PK.
      id: referenceId ?? '0',
      fhirId: fhirId,
      referenceId: referenceId,
      householdNo: str('householdNo') ?? str('household_no'),
      name: str('name') ?? str('householdName'),
      village: str('villageName') ?? str('village'),
      villageId: str('villageId') ?? str('village_id'),
      subVillageId: str('subVillageId') ?? str('sub_village_id'),
      // offline-service HouseholdDTO sends the name as `subVillage`.
      subVillageName: str('subVillageName') ??
          str('subVillage') ??
          str('sub_village_name'),
      memberCount: memberCount,
      landmark: str('landmark'),
      headPhoneNumber: str('headPhoneNumber') ?? str('head_phone_number'),
      headPhoneNumberCategory:
          str('headPhoneNumberCategory') ?? str('head_phone_number_category'),
      latitude: parseDouble(json['latitude']),
      longitude: parseDouble(json['longitude']),
      isOwnedAnImprovedLatrine: parseBool(json['ownedAnImprovedLatrine'] ??
          json['isOwnedAnImprovedLatrine'] ??
          json['is_owned_an_improved_latrine']),
      isOwnedHandWashingFacilityWithSoap: parseBool(
          json['ownedHandWashingFacilityWithSoap'] ??
              json['isOwnedHandWashingFacilityWithSoap'] ??
              json['is_owned_hand_washing_facility_with_soap']),
      isOwnedATreatedBedNet: parseBool(json['ownedTreatedBedNet'] ??
          json['isOwnedATreatedBedNet'] ??
          json['is_owned_a_treated_bed_net']),
      bedNetCount: parseInt(json['bedNetCount'] ?? json['bed_net_count']),
      householdType: str('householdType'),
      householdHeadOccupation: str('householdHeadOccupation'),
      otherOccupation: str('otherOccupation'),
      monthlyIncome: parseDouble(json['monthlyIncome']),
      monthlyIncomeRange: str('monthlyIncomeRange'),
      disabilityPersonsCount: parseInt(json['disabilityPersonsCount']),
      shasthyaShebikaId: str('shasthyaShebikaId'),
      createdBySpiceUserId: str('createdBySpiceUserId'),
      version: str('version'),
      lastUpdated: str('lastUpdated') ?? str('last_updated'),
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      syncStatus: str('syncStatus') ?? str('sync_status') ?? 'Success',
      rawJson: null,
    );
  }
}

/// Data-access for the `households` table — Spice-parity local cache.
class HouseholdDao {
  HouseholdDao(this._db);

  final AppDatabase _db;

  /// Insert a new local household (autoincrement). Returns the local id string.
  Future<String> insertLocal(HouseholdEntity household) async {
    final id = await _db.db.insert(
      AppDatabase.tableHouseholds,
      household.toDb(includeId: false),
    );
    return id.toString();
  }

  /// Lookup by server FHIR id (unique index).
  Future<HouseholdEntity?> getByFhirId(String fhirId) async {
    final rows = await _db.db.query(
      AppDatabase.tableHouseholds,
      where: 'fhir_id = ?',
      whereArgs: [fhirId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return HouseholdEntity.fromDb(rows.first);
  }

  /// Local row still awaiting its server id, matched on the reference we sent.
  ///
  /// Deliberately not a primary-key lookup: `referenceId` is only ours while
  /// the row is unstamped. Every device numbers its rows from 1, so treating an
  /// incoming referenceId as a local PK would let another device's household
  /// overwrite an unrelated row of ours that happens to share that number.
  Future<HouseholdEntity?> getUnstampedByReferenceId(String referenceId) async {
    final rows = await _db.db.query(
      AppDatabase.tableHouseholds,
      where: "reference_id = ? AND (fhir_id IS NULL OR fhir_id = '')",
      whereArgs: [referenceId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return HouseholdEntity.fromDb(rows.first);
  }

  /// When the household or its newest member was registered, in ms
  /// (LEAP-304) — the record part of the household "Last Visit" date.
  ///
  /// Spice uses `updated_at` here (`HouseholdDAO
  /// .getHouseholdsWithLastActivity`), but in this app every sync-status
  /// change also stamps `updated_at`, and stuck-push recovery relies on that.
  /// `created_at` is never touched by sync. When household editing lands,
  /// its save time belongs here too.
  ///
  /// [householdId] is the local PK, or a server id from screens that still
  /// pass one; the local PK wins, as in the member lookup. Null when no row
  /// has a timestamp.
  Future<int?> lastRecordCreatedMs(String householdId) async {
    final hh = AppDatabase.tableHouseholds;
    final members = AppDatabase.tableMembers;
    Future<int?> maxOf(String sql, List<Object?> args) async {
      final rows = await _db.db.rawQuery(sql, args);
      return (rows.firstOrNull?['at'] as num?)?.toInt();
    }

    final localId = int.tryParse(householdId);
    if (localId != null) {
      final hhAt = await maxOf(
        'SELECT MAX(created_at) AS at FROM $hh WHERE id = ?',
        [localId],
      );
      final memberAt = await maxOf(
        'SELECT MAX(created_at) AS at FROM $members WHERE household_id = ?',
        [localId],
      );
      if (hhAt != null || memberAt != null) {
        return _laterOf(hhAt, memberAt);
      }
    }
    final hhAt = await maxOf(
      'SELECT MAX(created_at) AS at FROM $hh WHERE fhir_id = ?',
      [householdId],
    );
    final memberAt = await maxOf(
      'SELECT MAX(created_at) AS at FROM $members '
      'WHERE household_fhir_id = ?',
      [householdId],
    );
    return _laterOf(hhAt, memberAt);
  }

  static int? _laterOf(int? a, int? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a > b ? a : b;
  }

  /// Spice `HouseholdDAO.insertOrUpdateFromBE`: merge by [fhirId], keep local PK.
  /// Also matches [referenceId] → local id so a pull that races status stamp
  /// cannot insert a second row for the same enrollment.
  Future<String> insertOrUpdateFromBE(HouseholdEntity entity) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    late String localId;
    await _db.db.transaction((tx) async {
      final index = await _loadHouseholdMergeIndex(tx);
      localId = await _mergeHouseholdInTransaction(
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
      AppDatabase.tableHouseholds,
      columns: ['id', 'txn_id'],
      where: 'id IN (${List.filled(ids.length, '?').join(',')})',
      whereArgs: [for (final id in ids) int.tryParse(id) ?? id],
    );
    return {
      for (final r in rows) r['id'].toString(): r['txn_id'] as String?,
    };
  }

  /// Stamp FHIR id after offline-sync/status Success (Spice `updateFhirId`).
  ///
  /// With [sentTxnId], a row edited since the push (its txn_id moved on)
  /// stays queued, as in [MemberDao.updateFhirId].
  Future<void> updateFhirId({
    required String localId,
    required String? fhirId,
    required String syncStatus,
    String? sentTxnId,
  }) async {
    await _db.db.rawUpdate(
      '''
      UPDATE ${AppDatabase.tableHouseholds}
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
      [
        fhirId,
        sentTxnId,
        sentTxnId,
        syncStatus,
        DateTime.now().millisecondsSinceEpoch,
        int.tryParse(localId) ?? localId,
      ],
    );
  }

  /// Set wire [reference_id] to equal the local PK after insert.
  Future<void> setReferenceId(String localId) async {
    await _db.db.update(
      AppDatabase.tableHouseholds,
      {'reference_id': localId},
      where: 'id = ?',
      whereArgs: [int.tryParse(localId) ?? localId],
    );
  }

  /// Spice `updateHeadCountIfUnderCounted` + `updateDisabilityPersonsCount
  /// IfUnderCounted` (HouseholdDAO.kt): when a household now has more members
  /// — or more members with a disability — than it records, raise the count
  /// and queue the household so the server learns the new number.
  ///
  /// Counts only ever go up (an under-count is the only thing corrected), so
  /// a household whose count already covers its members is left untouched.
  /// [householdId] limits it to one household (member added); omit it to
  /// sweep all of them (after a pull, like Spice's
  /// `updateUndercountedHouseholds`). A household mid-push (InProgress) keeps
  /// its status. The txnId trigger gives every changed household a new id.
  ///
  /// Returns the number of count corrections made (0 = nothing to send).
  Future<int> queueUndercountedHouseholds({String? householdId}) async {
    final members = AppDatabase.tableMembers;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final only = householdId == null ? '' : 'AND id = ?';
    final args = [
      nowMs,
      if (householdId != null) int.tryParse(householdId) ?? householdId,
    ];
    // Only a household the server will take as a create (never pushed) or
    // one this phone registered (holds every field) may be re-sent. The
    // server's household update blanks any field it is not sent, so pulled
    // rows and rows from older builds get the corrected count locally but
    // keep their status, as before this PR (setMemberCount); their new
    // members still go out on their own.
    const queueable =
        "(fhir_id IS NULL OR fhir_id = '' OR registered_on_device = 1)";
    const status = "CASE WHEN sync_status = 'InProgress' THEN sync_status "
        "WHEN $queueable THEN 'NotSynced' ELSE sync_status END";
    final people =
        '(SELECT COUNT(*) FROM $members m WHERE m.household_id = '
        '${AppDatabase.tableHouseholds}.id)';
    // 'yes' covers member rows saved before v62 stored option ids.
    final disabled = '(SELECT COUNT(*) FROM $members m WHERE m.household_id = '
        "${AppDatabase.tableHouseholds}.id AND LOWER(m.disability) IN "
        "('present', 'yes'))";

    return _db.db.transaction((tx) async {
      final a = await tx.rawUpdate(
        'UPDATE ${AppDatabase.tableHouseholds} '
        'SET member_count = $people, sync_status = $status, updated_at = ? '
        'WHERE COALESCE(member_count, 0) < $people $only',
        args,
      );
      final b = await tx.rawUpdate(
        'UPDATE ${AppDatabase.tableHouseholds} '
        'SET disability_persons_count = $disabled, sync_status = $status, '
        'updated_at = ? '
        // Spice: `disability_persons_count < count` — a household that never
        // recorded the count (NULL, e.g. every row before v62) is not an
        // under-count, so it is left alone rather than queued en masse.
        'WHERE disability_persons_count < $disabled $only',
        args,
      );
      return a + b;
    });
  }

  /// Resolve many server FHIR ids → local PKs in one query (member sync link).
  Future<Map<String, String>> fhirToLocalIds(Iterable<String> fhirIds) async {
    final ids = fhirIds.where((id) => id.isNotEmpty).toSet().toList();
    if (ids.isEmpty) return const {};
    final out = <String, String>{};
    const chunkSize = 500;
    for (var i = 0; i < ids.length; i += chunkSize) {
      final chunk = ids.sublist(
        i,
        i + chunkSize > ids.length ? ids.length : i + chunkSize,
      );
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await _db.db.rawQuery(
        'SELECT id, fhir_id FROM ${AppDatabase.tableHouseholds} '
        'WHERE fhir_id IN ($placeholders)',
        chunk,
      );
      for (final row in rows) {
        final fhir = row['fhir_id']?.toString();
        final localId = row['id']?.toString();
        if (fhir != null && fhir.isNotEmpty && localId != null) {
          out[fhir] = localId;
        }
      }
    }
    return out;
  }

  /// Bulk merge from sync pull — one transaction, in-memory FHIR index.
  ///
  /// Returns map of fhirId → localId for member FK resolution.
  Future<Map<String, String>> upsertManyFromBE(
    List<HouseholdEntity> households, {
    void Function(int done)? onProgress,
  }) async {
    if (households.isEmpty) return const {};

    final fhirToLocal = <String, String>{};
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    await _db.db.transaction((tx) async {
      final index = await _loadHouseholdMergeIndex(tx);
      var done = 0;
      for (final entity in households) {
        final localId = await _mergeHouseholdInTransaction(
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

  Future<_HouseholdMergeIndex> _loadHouseholdMergeIndex(dynamic tx) async {
    final rows = await tx.query(AppDatabase.tableHouseholds);
    final byFhir = <String, HouseholdEntity>{};
    final unstampedByRef = <String, HouseholdEntity>{};

    for (final row in rows) {
      final entity = HouseholdEntity.fromDb(row);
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

    return _HouseholdMergeIndex(byFhir: byFhir, unstampedByRef: unstampedByRef);
  }

  Future<String> _mergeHouseholdInTransaction(
    dynamic tx, {
    required HouseholdEntity entity,
    required _HouseholdMergeIndex index,
    required int nowMs,
  }) async {
    final fhir = entity.fhirId;
    var existing =
        (fhir != null && fhir.isNotEmpty) ? index.byFhir[fhir] : null;

    if (existing == null &&
        entity.referenceId != null &&
        entity.referenceId!.isNotEmpty) {
      existing = index.unstampedByRef[entity.referenceId!];
    }

    final existingUnstamped = existing != null &&
        (existing.fhirId == null || existing.fhirId!.isEmpty);

    if (existing != null &&
        (existing.syncStatus == 'NotSynced' || existingUnstamped)) {
      if (fhir != null && fhir.isNotEmpty) {
        await tx.rawUpdate(
          '''
          UPDATE ${AppDatabase.tableHouseholds}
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
      return existing.id;
    }

    if (existing != null) {
      final merged = entity.copyWith(
        id: existing.id,
        syncStatus: entity.syncStatus.isNotEmpty ? entity.syncStatus : 'Success',
        fhirId: fhir ?? existing.fhirId,
        referenceId: entity.referenceId ?? existing.referenceId,
        // The server's household never carries the village name, often not
        // the sub-village name, and not the registrar — keep what this phone
        // knows rather than blanking it on every pull.
        village: keepStoredIfMissing(entity.village, existing.village),
        subVillageName:
            keepStoredIfMissing(entity.subVillageName, existing.subVillageName),
        createdBySpiceUserId: keepStoredIfMissing(
            entity.createdBySpiceUserId, existing.createdBySpiceUserId),
        // A pull without the SS must not blank it: the next push would then
        // send no SS, or (for an old local row) the SK's id.
        shasthyaShebikaId: keepStoredIfMissing(
            entity.shasthyaShebikaId, existing.shasthyaShebikaId),
        // Registration fields this phone holds stay when a pull omits them,
        // so a later update of a household registered here still sends them.
        householdType:
            keepStoredIfMissing(entity.householdType, existing.householdType),
        householdHeadOccupation: keepStoredIfMissing(
            entity.householdHeadOccupation, existing.householdHeadOccupation),
        otherOccupation: keepStoredIfMissing(
            entity.otherOccupation, existing.otherOccupation),
        monthlyIncomeRange: keepStoredIfMissing(
            entity.monthlyIncomeRange, existing.monthlyIncomeRange),
        monthlyIncome: entity.monthlyIncome ?? existing.monthlyIncome,
        disabilityPersonsCount:
            entity.disabilityPersonsCount ?? existing.disabilityPersonsCount,
        // Where the row came from never changes with a pull.
        registeredOnDevice: existing.registeredOnDevice,
        // LEAP-304: created_at is the household's "Last Visit" when it has
        // no visit. A pulled row usually has no createdAt, and toDb() always
        // writes the column, so keep the time this phone stored.
        createdAt: existing.createdAt ?? entity.createdAt,
      );
      await tx.update(
        AppDatabase.tableHouseholds,
        merged.toDb(includeId: false),
        where: 'id = ?',
        whereArgs: [int.tryParse(existing.id) ?? existing.id],
      );
      if (fhir != null && fhir.isNotEmpty) {
        index.byFhir[fhir] = merged;
      }
      return existing.id;
    }

    // A row first seen in a pull was not registered on this phone.
    final fresh =
        entity.copyWith(syncStatus: 'Success', registeredOnDevice: false);
    final id = await tx.insert(
      AppDatabase.tableHouseholds,
      fresh.toDb(includeId: false),
    );
    final localId = id.toString();
    final inserted = fresh.copyWith(id: localId);
    if (fhir != null && fhir.isNotEmpty) {
      index.byFhir[fhir] = inserted;
    }
    return localId;
  }

  /// Applies an edit of the household head to the household: its name
  /// follows the head's name (Spice HouseholdMemberRepository.registerMember)
  /// and the stored head phone follows the head's phone.
  ///
  /// Queued for sync only when the server takes the household as a create
  /// or this phone registered it, the same rule as
  /// [queueUndercountedHouseholds]: the server's household update blanks any
  /// field it is not sent, and a pulled row does not hold them all. A pulled
  /// household is renamed on this phone only, so a later pull can bring back
  /// the server's name. A household whose push is in flight is queued too:
  /// the rename gives it a new txn_id, so that push's result leaves it
  /// queued (see [updateFhirId]). Returns false when nothing changed.
  Future<bool> applyHeadEdit({
    required String householdId,
    required String? headName,
    required String? headPhone,
  }) async {
    final name = headName?.trim() ?? '';
    final phone = headPhone?.trim() ?? '';
    final sets = [
      if (name.isNotEmpty) 'name = ?',
      if (phone.isNotEmpty) 'head_phone_number = ?',
    ];
    if (sets.isEmpty) return false;
    final changed = [
      if (name.isNotEmpty) 'name IS NOT ?',
      if (phone.isNotEmpty) 'head_phone_number IS NOT ?',
    ];
    const queueable =
        "(fhir_id IS NULL OR fhir_id = '' OR registered_on_device = 1)";
    final values = [
      if (name.isNotEmpty) name,
      if (phone.isNotEmpty) phone,
    ];
    final rows = await _db.db.rawUpdate(
      'UPDATE ${AppDatabase.tableHouseholds} SET ${sets.join(', ')}, '
      "sync_status = CASE WHEN $queueable THEN 'NotSynced' "
      'ELSE sync_status END, '
      'updated_at = ? '
      'WHERE id = ? AND (${changed.join(' OR ')})',
      [
        ...values,
        DateTime.now().millisecondsSinceEpoch,
        int.tryParse(householdId) ?? householdId,
        ...values,
      ],
    );
    return rows > 0;
  }

  /// Legacy bulk upsert — prefer [upsertManyFromBE] for sync.
  Future<void> upsertMany(List<HouseholdEntity> households) async {
    await upsertManyFromBE(households);
  }

  Future<HouseholdEntity?> getById(String id) async {
    final rows = await _db.db.query(
      AppDatabase.tableHouseholds,
      where: 'id = ?',
      whereArgs: [int.tryParse(id) ?? id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return HouseholdEntity.fromDb(rows.first);
  }

  Future<List<HouseholdEntity>> getByVillageIds(
    List<String> villageIds, {
    int limit = 100,
    int offset = 0,
    String? searchTerm,
  }) async {
    String where = '';
    List<Object?> args = [];

    if (villageIds.isNotEmpty) {
      final placeholders = List.filled(villageIds.length, '?').join(',');
      where = 'village_id IN ($placeholders)';
      args = [...villageIds];
    }

    if (searchTerm != null && searchTerm.isNotEmpty) {
      if (where.isNotEmpty) where += ' AND ';
      where += '(name LIKE ? OR household_no LIKE ?)';
      args.addAll(['%$searchTerm%', '%$searchTerm%']);
    }

    final rows = await _db.db.query(
      AppDatabase.tableHouseholds,
      where: where.isEmpty ? null : where,
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'name ASC',
      limit: limit,
      offset: offset,
    );
    return rows.map(HouseholdEntity.fromDb).toList();
  }

  Future<List<HouseholdEntity>> getAll(
      {int limit = 100, int offset = 0}) async {
    final rows = await _db.db.query(
      AppDatabase.tableHouseholds,
      orderBy: 'name ASC',
      limit: limit,
      offset: offset,
    );
    return rows.map(HouseholdEntity.fromDb).toList();
  }

  Future<List<HouseholdEntity>> search(String query, {int limit = 50}) async {
    final rows = await _db.db.query(
      AppDatabase.tableHouseholds,
      where: 'name LIKE ? OR household_no LIKE ?',
      whereArgs: ['%$query%', '%$query%'],
      orderBy: 'name ASC',
      limit: limit,
    );
    return rows.map(HouseholdEntity.fromDb).toList();
  }

  Future<int> count() async {
    final result = await _db.db
        .rawQuery('SELECT COUNT(*) AS c FROM ${AppDatabase.tableHouseholds}');
    return Sqflite.firstIntValue(result) ?? 0;
  }

  static const _pendingStatuses = ['NotSynced', 'NetworkError', 'Pending'];

  /// [includeFailed] mirrors `LocalAssessmentDao`'s Manual/Initial-sync
  /// retry: without it, a household the server rejected (`'Failed'`) has no
  /// way back into `getUnsynced`/`getUnsyncedCount` at all and silently
  /// drops out of the pending count forever.
  static List<String> _statusesFor({required bool includeFailed}) =>
      includeFailed ? [..._pendingStatuses, 'Failed'] : _pendingStatuses;

  /// Count of households waiting for offline-sync/create (Spice parity).
  Future<int> getUnsyncedCount({bool includeFailed = false}) async {
    final statuses = _statusesFor(includeFailed: includeFailed);
    final ph = List.filled(statuses.length, '?').join(',');
    final rows = await _db.db.rawQuery(
      'SELECT COUNT(*) AS c FROM ${AppDatabase.tableHouseholds} '
      'WHERE sync_status IN ($ph)',
      statuses,
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  /// Count of households the server rejected on the last attempt — surfaced
  /// separately so a permanently-stuck enrollment is visible, not silently
  /// dropped from the pending count.
  Future<int> getFailedCount() async {
    final rows = await _db.db.rawQuery(
      'SELECT COUNT(*) AS c FROM ${AppDatabase.tableHouseholds} '
      "WHERE sync_status = 'Failed'",
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  /// Households eligible for Manual Offline Sync push.
  Future<List<HouseholdEntity>> getUnsynced({bool includeFailed = false}) async {
    final statuses = _statusesFor(includeFailed: includeFailed);
    final ph = List.filled(statuses.length, '?').join(',');
    final rows = await _db.db.query(
      AppDatabase.tableHouseholds,
      where: 'sync_status IN ($ph)',
      whereArgs: statuses,
      orderBy: 'created_at ASC',
    );
    return rows.map(HouseholdEntity.fromDb).toList();
  }

  /// Flip sync_status for a batch of local household PKs.
  Future<void> updateSyncStatus(List<String> ids, String syncStatus) async {
    if (ids.isEmpty) return;
    final ph = List.filled(ids.length, '?').join(',');
    await _db.db.rawUpdate(
      'UPDATE ${AppDatabase.tableHouseholds} '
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
          'UPDATE ${AppDatabase.tableHouseholds} '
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
      'UPDATE ${AppDatabase.tableHouseholds} '
      "SET sync_status = 'NotSynced', updated_at = ? "
      "WHERE sync_status = 'InProgress' AND updated_at < ?",
      [DateTime.now().millisecondsSinceEpoch, cutoff],
    );
  }
}

class _HouseholdMergeIndex {
  _HouseholdMergeIndex({
    required this.byFhir,
    required this.unstampedByRef,
  });

  final Map<String, HouseholdEntity> byFhir;
  final Map<String, HouseholdEntity> unstampedByRef;
}
