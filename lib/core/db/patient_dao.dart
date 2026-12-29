import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../models/patient.dart';
import '../models/programme.dart';
import 'app_database.dart';

/// Risk + scheduling columns written by the worklist recompute pass.
class PatientRiskUpdate {
  const PatientRiskUpdate({
    required this.patientId,
    required this.sortRank,
    required this.bandWireTag,
    required this.modifierWireTag,
    required this.reasonsJson,
    this.nextDueAt,
    this.lastVisitAt,
    this.missedVisitCount,
    this.redFlag,
    this.clearNextDueAt = false,
  });

  final String patientId;
  final int sortRank;
  final String bandWireTag;
  final String modifierWireTag;
  final String reasonsJson;
  final int? nextDueAt;
  final int? lastVisitAt;
  final int? missedVisitCount;
  final bool? redFlag;
  final bool clearNextDueAt;
}

/// Visit timing patch for assessment-history seeding.
class PatientVisitTimingPatch {
  const PatientVisitTimingPatch({
    required this.patientId,
    this.lastVisitAt,
    this.nextDueAt,
    this.clearNextDueAt = false,
  });

  final String patientId;
  final int? lastVisitAt;
  final int? nextDueAt;
  final bool clearNextDueAt;
}

/// How [PatientDao.byAnyId] matched an id; [column] is the `members` column.
enum _IdMatch {
  patientKey(''),
  patientServerId(''),
  memberKey('id'),
  memberPatientId('patient_id'),
  memberFhirId('fhir_id'),
  memberReferenceId('reference_id');

  const _IdMatch(this.column);

  final String column;
}

/// Data-access for the `patients` table and the joined
/// `patient_programmes` row. The single home for worklist SQL — callers
/// never compose raw queries against patient storage.
class PatientDao {
  PatientDao(this._db);

  final AppDatabase _db;

  /// Bulk upsert. Caller is responsible for being inside a transaction when
  /// upserting alongside other entities.
  Future<void> upsertMany(List<Patient> patients) async {
    if (patients.isEmpty) return;
    final batch = _db.db.batch();
    for (final p in patients) {
      batch.insert(
        AppDatabase.tablePatients,
        p.toDb(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  /// Mirrors a member edit onto the member's patient row (keyed by the local
  /// member PK, see [byAnyId]), so the worklist and patient screens show the
  /// new name, phone and ID number before the next sync. A member with no
  /// patient row yet is skipped; [byAnyId] builds one from the member later.
  Future<void> updateFromMemberEdit(
    String memberLocalId, {
    required String? name,
    required String? phone,
    required String? nationalId,
    String? villageId,
    String? villageName,
  }) async {
    await _db.db.update(
      AppDatabase.tablePatients,
      {
        'name': name,
        'phone': phone,
        'national_id': nationalId,
        'village_id': ?villageId,
        'village_name': ?villageName,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [memberLocalId],
    );
  }

  /// Copies [members.fhir_id] into [patients.patient_id] when the patient row
  /// was created locally before the server id was known (enrollment path).
  Future<int> syncServerPatientIdsFromMembers() async {
    return _db.db.rawUpdate('''
      UPDATE ${AppDatabase.tablePatients}
      SET patient_id = (
        SELECT m.fhir_id FROM ${AppDatabase.tableMembers} m
        WHERE m.id = ${AppDatabase.tablePatients}.id
          AND m.fhir_id IS NOT NULL AND m.fhir_id != ''
      ),
      updated_at = ?
      WHERE (patient_id IS NULL OR patient_id = '')
        AND EXISTS (
          SELECT 1 FROM ${AppDatabase.tableMembers} m
          WHERE m.id = ${AppDatabase.tablePatients}.id
            AND m.fhir_id IS NOT NULL AND m.fhir_id != ''
        )
      ''', [DateTime.now().millisecondsSinceEpoch]);
  }

  /// Update only the risk + scheduling fields on an existing patient row.
  /// Used by the worklist recompute pass — leaves the demographic columns
  /// untouched so they aren't accidentally wiped if a stale Patient instance
  /// is passed in.
  ///
  /// `sortRank` is the numeric `sortRankFor(band, modifier)` value persisted
  /// into the legacy `risk_score` column. SQL ORDER BY DESC on `risk_score`
  /// yields the spec §2.8 sequence 1a → 1b → 1 → 2a → 2b → 2 → 3a → 3b → 3 → 4.
  Future<void> updateRisk({
    required String patientId,
    required int sortRank,
    required String bandWireTag,
    required String modifierWireTag,
    required String reasonsJson,
    int? nextDueAt,
    int? lastVisitAt,
    int? missedVisitCount,
    bool? redFlag,
    bool clearNextDueAt = false,
  }) async {
    await updateRiskMany([
      PatientRiskUpdate(
        patientId: patientId,
        sortRank: sortRank,
        bandWireTag: bandWireTag,
        modifierWireTag: modifierWireTag,
        reasonsJson: reasonsJson,
        nextDueAt: nextDueAt,
        lastVisitAt: lastVisitAt,
        missedVisitCount: missedVisitCount,
        redFlag: redFlag,
        clearNextDueAt: clearNextDueAt,
      ),
    ]);
  }

  /// Batch version of [updateRisk] — one transaction for the whole recompute pass.
  Future<void> updateRiskMany(List<PatientRiskUpdate> updates) async {
    if (updates.isEmpty) return;
    await _db.db.transaction((tx) async {
      final batch = tx.batch();
      for (final u in updates) {
        batch.update(
          AppDatabase.tablePatients,
          {
            'risk_score': u.sortRank,
            'risk_band': u.bandWireTag,
            'risk_modifier': u.modifierWireTag,
            'risk_reasons': u.reasonsJson,
            if (u.clearNextDueAt) 'next_due_at': null,
            if (!u.clearNextDueAt) 'next_due_at': u.nextDueAt,
            'last_visit_at': u.lastVisitAt,
            'missed_visit_count': u.missedVisitCount,
            if (u.redFlag != null) 'red_flag': u.redFlag! ? 1 : 0,
          },
          where: 'id = ?',
          whereArgs: [u.patientId],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Update only visit scheduling fields after an assessment is completed.
  /// This is lighter than [updateRisk] — only touches the scheduling columns.
  Future<void> updateVisitSchedule({
    required String patientId,
    required int lastVisitAt,
    required int nextDueAt,
    int? missedVisitCount,
  }) async {
    await _db.db.update(
      AppDatabase.tablePatients,
      {
        'last_visit_at': lastVisitAt,
        'next_due_at': nextDueAt,
        'missed_visit_count': ?missedVisitCount,
      },
      where: 'id = ?',
      whereArgs: [patientId],
    );
  }

  Future<Patient?> byId(String id) async {
    final rows = await _db.db.query(
      AppDatabase.tablePatients,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Patient.fromDb(rows.first);
  }

  /// Resolves a patient row from any identifier a screen might carry.
  ///
  /// [upsertMany] keys rows by the local member PK, but the household screens
  /// route with `members.patient_id`, which holds the server-assigned id
  /// whenever the sync bundle supplies one. The two id spaces therefore
  /// diverge for exactly those members, and a plain [byId] misses them. Tries
  /// `patients.id`, then the server id in `patients.patient_id`, then bridges
  /// through `members` to recover the local PK.
  ///
  /// Neonates registered at pregnancy outcome often exist in `members` before
  /// (or without) a `patients` row after a partial sync — when a member is
  /// found but the patient row is missing, this self-heals by bridging.
  Future<Patient?> byAnyId(String id) async {
    final match = await _matchAnyId(id);
    if (match == null) return null;

    final (:localId, :patient, :via, :memberRow) = match;
    switch (via) {
      case _IdMatch.patientKey:
        return patient;
      case _IdMatch.patientServerId:
        debugPrint(
          '[PatientDao] byAnyId: "$id" resolved via patients.patient_id',
        );
        return patient;
      case _IdMatch.memberKey:
        final healed = await _ensurePatientFromMemberRow(memberRow!);
        debugPrint('[PatientDao] byAnyId: "$id" resolved via members.id');
        return healed;
      case _IdMatch.memberPatientId:
      case _IdMatch.memberFhirId:
      case _IdMatch.memberReferenceId:
        if (patient != null) {
          debugPrint(
            '[PatientDao] byAnyId: "$id" resolved via '
            'members.${via.column} → $localId',
          );
          return patient;
        }
        final healed = await _ensurePatientFromMemberRow(memberRow!);
        debugPrint(
          '[PatientDao] byAnyId: "$id" healed patients row via '
          'members.${via.column} → $localId',
        );
        return healed;
    }
  }

  /// The local member PK [id] stands for, resolved as [byAnyId] does, but
  /// without writing or logging anything. Null when [id] matches nothing, or
  /// only matches more than one member.
  Future<String?> localIdByAnyId(String id) async =>
      (await _matchAnyId(id))?.localId;

  /// The read-only lookup behind [byAnyId]. [patient] is the stored row, or
  /// null when only the `members` row exists.
  Future<
    ({
      String localId,
      Patient? patient,
      _IdMatch via,
      Map<String, Object?>? memberRow,
    })?
  >
  _matchAnyId(String id) async {
    if (id.isEmpty) return null;

    final direct = await byId(id);
    if (direct != null) {
      return (
        localId: direct.id,
        patient: direct,
        via: _IdMatch.patientKey,
        memberRow: null,
      );
    }

    final byServerId = await _db.db.query(
      AppDatabase.tablePatients,
      where: 'patient_id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (byServerId.isNotEmpty) {
      final patient = Patient.fromDb(byServerId.first);
      return (
        localId: patient.id,
        patient: patient,
        via: _IdMatch.patientServerId,
        memberRow: null,
      );
    }

    // Probed one column at a time, most-specific first: a single OR query
    // could match a different member on a lower-priority column and silently
    // open the wrong patient's visit. `members.id` comes first: household
    // chips / Start Visit often pass it.
    for (final via in const [
      _IdMatch.memberKey,
      _IdMatch.memberPatientId,
      _IdMatch.memberFhirId,
      _IdMatch.memberReferenceId,
    ]) {
      final memberRows = await _db.db.query(
        AppDatabase.tableMembers,
        where: '${via.column} = ?',
        whereArgs: [id],
        limit: 2,
      );
      // An id that matches two members is not a safe bridge either way.
      if (memberRows.length != 1) continue;

      final localId = memberRows.first['id']?.toString();
      if (localId == null || localId.isEmpty) continue;

      return (
        localId: localId,
        patient: await byId(localId),
        via: via,
        memberRow: memberRows.first,
      );
    }
    return null;
  }

  /// Upserts a minimal [Patient] from a `members` row when the bridge is missing.
  /// [row] comes from [_matchAnyId], so its `id` is set.
  Future<Patient> _ensurePatientFromMemberRow(Map<String, dynamic> row) async {
    final localId = row['id'].toString();

    final existing = await byId(localId);
    if (existing != null) return existing;

    int? ageYears;
    final dob = row['dob'] as String?;
    if (dob != null && dob.isNotEmpty) {
      final parsed = DateTime.tryParse(dob);
      if (parsed != null) {
        final now = DateTime.now();
        ageYears = now.year - parsed.year;
        if (now.month < parsed.month ||
            (now.month == parsed.month && now.day < parsed.day)) {
          ageYears--;
        }
        if (ageYears < 0) ageYears = 0;
      }
    }

    final patient = Patient(
      id: localId,
      patientId: (row['fhir_id'] as String?) ?? (row['patient_id'] as String?),
      name: row['name'] as String?,
      gender: row['gender'] as String?,
      dob: dob,
      phone: row['phone'] as String?,
      nationalId: row['national_id'] as String?,
      householdId: row['household_id']?.toString(),
      villageId: (row['sub_village_id'] as String?) ??
          (row['village_id'] as String?),
      villageName: (row['sub_village_name'] as String?) ??
          (row['village_name'] as String?),
      isActive: (row['is_active'] as int?) != 0,
      updatedAt: row['updated_at'] as int?,
      rawJson: (row['raw_json'] as String?) ?? '{}',
      age: ageYears,
    );
    await upsertMany([patient]);
    return patient;
  }

  Future<List<Patient>> allForVillages(List<String> villageIds) async {
    if (villageIds.isEmpty) {
      final rows = await _db.db.query(AppDatabase.tablePatients);
      return rows.map(Patient.fromDb).toList(growable: false);
    }
    final placeholders = List.filled(villageIds.length, '?').join(',');
    final rows = await _db.db.query(
      AppDatabase.tablePatients,
      where: 'village_id IN ($placeholders)',
      whereArgs: villageIds,
    );
    return rows.map(Patient.fromDb).toList(growable: false);
  }

  /// Worklist query — ordered by `risk_score DESC, next_due_at ASC` and
  /// optionally chip-filtered by an indexed join on `patient_programmes`.
  ///
  /// Returns the raw joined rows; the worklist repository maps them to
  /// [WorklistEntry] (with [Programme] sets resolved separately to avoid
  /// row explosion from the JOIN).
  Future<List<Map<String, Object?>>> queryWorklist({
    Set<Programme> programmeFilter = const <Programme>{},
    int limit = 500,
    int offset = 0,
  }) async {
    if (programmeFilter.isEmpty) {
      return _db.db.query(
        AppDatabase.tablePatients,
        orderBy:
            'risk_score DESC NULLS LAST, next_due_at ASC NULLS LAST, name ASC',
        limit: limit,
        offset: offset,
      );
    }
    final placeholders =
        List.filled(programmeFilter.length, '?').join(',');
    final wireTags = programmeFilter.map((p) => p.wireTag).toList();
    return _db.db.rawQuery(
      'SELECT DISTINCT p.* FROM ${AppDatabase.tablePatients} p '
      'INNER JOIN ${AppDatabase.tablePatientProgrammes} pp '
      '  ON pp.patient_id = p.id '
      'WHERE pp.programme IN ($placeholders) '
      'ORDER BY p.risk_score DESC, p.next_due_at ASC, p.name ASC '
      'LIMIT ? OFFSET ?',
      [...wireTags, limit, offset],
    );
  }

  Future<int> count() async {
    final rows = await _db.db
        .rawQuery('SELECT COUNT(*) AS c FROM ${AppDatabase.tablePatients}');
    final c = rows.first['c'];
    if (c is int) return c;
    if (c is num) return c.toInt();
    return 0;
  }

  /// Copies sub_village_name from the members table into patients.village_name
  /// for every patient whose current village_name is null or looks like a raw
  /// numeric ID (i.e., no alphabetic chars). Called after _syncHouseholdsAndMembers
  /// so that the granular-sync sub-village text wins over the bundle's API-internal
  /// numeric village_id that may have landed in village_name.
  Future<int> propagateVillageNamesFromMembers() async {
    final updated = await _db.db.rawUpdate('''
      UPDATE ${AppDatabase.tablePatients}
      SET village_name = (
        SELECT m.sub_village_name
        FROM ${AppDatabase.tableMembers} m
        WHERE m.patient_id = ${AppDatabase.tablePatients}.id
          AND m.sub_village_name IS NOT NULL
          AND m.sub_village_name != ''
        LIMIT 1
      )
      WHERE EXISTS (
        SELECT 1 FROM ${AppDatabase.tableMembers} m2
        WHERE m2.patient_id = ${AppDatabase.tablePatients}.id
          AND m2.sub_village_name IS NOT NULL
          AND m2.sub_village_name != ''
      )
      AND (
        village_name IS NULL
        OR village_name = ''
        OR village_name GLOB '[0-9]*'
      )
    ''');
    if (updated > 0) {
      debugPrint('[PatientDao] propagateVillageNamesFromMembers: $updated patients updated');
    }
    return updated;
  }

  /// Update visit timing columns without touching risk or demographic columns.
  ///
  /// By default only non-null [lastVisitAt] / [nextDueAt] are written; null
  /// arguments leave the column unchanged. Pass [clearNextDueAt] to force
  /// `next_due_at` to NULL (e.g. latest assessment-history visit has no
  /// follow-up date). Used after assessment-history sync to seed
  /// last_visit_at / next_due_at before the worklist recompute pass.
  Future<void> patchVisitTiming({
    required String patientId,
    int? lastVisitAt,
    int? nextDueAt,
    bool clearNextDueAt = false,
  }) async {
    await patchVisitTimingMany([
      PatientVisitTimingPatch(
        patientId: patientId,
        lastVisitAt: lastVisitAt,
        nextDueAt: nextDueAt,
        clearNextDueAt: clearNextDueAt,
      ),
    ]);
  }

  /// Batch version of [patchVisitTiming] for assessment-history seeding.
  Future<void> patchVisitTimingMany(List<PatientVisitTimingPatch> patches) async {
    if (patches.isEmpty) return;
    await _db.db.transaction((tx) async {
      final batch = tx.batch();
      for (final p in patches) {
        final values = <String, dynamic>{
          'last_visit_at': p.lastVisitAt,
          if (p.clearNextDueAt) 'next_due_at': null,
          if (!p.clearNextDueAt) 'next_due_at': p.nextDueAt,
        };
        batch.update(
          AppDatabase.tablePatients,
          values,
          where: 'id = ?',
          whereArgs: [p.patientId],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Clear all patients from the local database.
  /// Used before a fresh sync to remove stale data.
  Future<void> clearAll() async {
    await _db.db.delete(AppDatabase.tablePatients);
  }

  /// Query patients by household ID from local database.
  Future<List<Map<String, dynamic>>> getByHouseholdId(String householdId) async {
    return _db.db.query(
      AppDatabase.tablePatients,
      where: 'household_id = ?',
      whereArgs: [householdId],
      orderBy: 'name ASC',
    );
  }

  /// Returns a map of patientId → last_visit_at (ms) for the given IDs.
  Future<Map<String, int>> lastVisitAtForPatients(
      List<String> patientIds) async {
    if (patientIds.isEmpty) return const {};
    final ph = List.filled(patientIds.length, '?').join(',');
    final rows = await _db.db.rawQuery(
      'SELECT id, last_visit_at FROM ${AppDatabase.tablePatients} '
      'WHERE id IN ($ph) AND last_visit_at IS NOT NULL',
      patientIds,
    );
    return {
      for (final r in rows)
        if (r['id'] != null && r['last_visit_at'] != null)
          r['id'] as String: (r['last_visit_at'] as num).toInt(),
    };
  }
}
