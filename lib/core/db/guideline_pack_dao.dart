import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import 'app_database.dart';

/// One downloaded guideline pack as stored on the device.
///
/// [payloadJson] is the pack's wire entry exactly as served; this layer does
/// not interpret it.
class GuidelinePackRow {
  const GuidelinePackRow({
    required this.programme,
    required this.packVersion,
    required this.packHash,
    required this.schemaVersion,
    required this.pointerCount,
    required this.payloadJson,
    required this.fetchedAt,
  });

  factory GuidelinePackRow.fromMap(Map<String, Object?> row) =>
      GuidelinePackRow(
        programme: row['programme'] as String,
        packVersion: row['pack_version'] as String,
        packHash: row['pack_hash'] as String,
        schemaVersion: row['schema_version'] as int,
        pointerCount: row['pointer_count'] as int,
        payloadJson: row['payload_json'] as String,
        fetchedAt: DateTime.fromMillisecondsSinceEpoch(
          row['fetched_at'] as int,
        ),
      );

  final String programme;
  final String packVersion;
  final String packHash;
  final int schemaVersion;
  final int pointerCount;
  final String payloadJson;
  final DateTime fetchedAt;

  Map<String, Object?> toMap() => {
    'programme': programme,
    'pack_version': packVersion,
    'pack_hash': packHash,
    'schema_version': schemaVersion,
    'pointer_count': pointerCount,
    'payload_json': payloadJson,
    'fetched_at': fetchedAt.millisecondsSinceEpoch,
  };
}

/// Data-access for [AppDatabase.tableGuidelinePacks].
///
/// Deliberately has no delete: a pack missing from a later download response
/// is kept, so a partial or odd response cannot strip offline guidance. The
/// table is cleared only by [AppDatabase.wipeAllData].
class GuidelinePackDao {
  GuidelinePackDao(this._db);

  final AppDatabase _db;

  /// Stored hash per programme, for asking the server only for changes.
  Future<Map<String, String>> knownHashes() async {
    final rows = await _db.db.query(
      AppDatabase.tableGuidelinePacks,
      columns: ['programme', 'pack_hash'],
    );
    return {
      for (final r in rows) r['programme'] as String: r['pack_hash'] as String,
    };
  }

  Future<GuidelinePackRow?> get(String programme) async {
    final rows = await _db.db.query(
      AppDatabase.tableGuidelinePacks,
      where: 'programme = ?',
      whereArgs: [programme],
      limit: 1,
    );
    return rows.isEmpty ? null : GuidelinePackRow.fromMap(rows.first);
  }

  Future<List<GuidelinePackRow>> getAll() async {
    final rows = await _db.db.query(
      AppDatabase.tableGuidelinePacks,
      orderBy: 'programme',
    );
    return rows.map(GuidelinePackRow.fromMap).toList();
  }

  /// How many packs are stored (a cheap check; nothing is parsed).
  Future<int> count() async {
    final rows = await _db.db.rawQuery(
      'SELECT COUNT(*) AS n FROM ${AppDatabase.tableGuidelinePacks}',
    );
    return rows.first['n'] as int;
  }

  /// Inserts or replaces every row in one transaction: either all land or the
  /// previous rows are untouched.
  Future<void> upsertAll(List<GuidelinePackRow> rows) async {
    await _db.db.transaction((txn) async {
      final batch = txn.batch();
      for (final row in rows) {
        batch.insert(
          AppDatabase.tableGuidelinePacks,
          row.toMap(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// When the newest pack was fetched; null when none is stored.
  Future<DateTime?> lastFetchedAt() async {
    final rows = await _db.db.rawQuery(
      'SELECT MAX(fetched_at) AS latest FROM ${AppDatabase.tableGuidelinePacks}',
    );
    final latest = rows.first['latest'] as int?;
    return latest == null ? null : DateTime.fromMillisecondsSinceEpoch(latest);
  }
}
