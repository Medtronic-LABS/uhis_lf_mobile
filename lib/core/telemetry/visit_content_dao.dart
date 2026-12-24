import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import '../db/app_database.dart';
import 'visit_content_entry.dart';

/// Queue for visit-scoped AI content (transcript + Step 3 summary text).
///
/// One row per [visit_uuid], merged across capture points. Wiped on SK handover
/// like [ValueAuditDao].
class VisitContentDao {
  VisitContentDao(this._db);

  final AppDatabase _db;

  String get _table => AppDatabase.tableVisitContentTelemetry;

  Future<VisitContentEntry?> byVisitUuid(String visitUuid) async {
    final rows = await _db.db.query(
      _table,
      where: 'visit_uuid = ?',
      whereArgs: [visitUuid],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return VisitContentEntry.fromDb(rows.first);
  }

  Future<void> upsert(VisitContentEntry entry) async {
    await _db.db.insert(
      _table,
      entry.toDb(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<VisitContentEntry>> pending({int limit = 100}) async {
    final rows = await _db.db.query(
      _table,
      where: 'upload_status = ?',
      whereArgs: [VisitContentUploadStatus.pending],
      orderBy: 'occurred_at ASC',
      limit: limit,
    );
    return rows.map(VisitContentEntry.fromDb).toList();
  }

  /// Marks each of [sent] uploaded unless a rating, reasons, transcript or summary was
  /// written after it was read; such a row stays pending. Returns the number
  /// marked.
  Future<int> markUploaded(List<VisitContentEntry> sent, {DateTime? at}) async {
    if (sent.isEmpty) return 0;
    final uploadedAt = (at ?? DateTime.now()).millisecondsSinceEpoch;
    final batch = _db.db.batch();
    for (final entry in sent) {
      // Raw SQL: `update` rejects the null arguments that `IS` compares.
      batch.rawUpdate(
        'UPDATE $_table SET upload_status = ?, uploaded_at = ? '
        'WHERE id = ? AND helpfulness_vote IS ? '
        'AND helpfulness_reasons IS ? '
        'AND transcript_captured_at IS ? '
        'AND summary_started_at IS ? AND summary_end_at IS ?',
        [
          VisitContentUploadStatus.uploaded,
          uploadedAt,
          entry.id,
          entry.helpfulnessVote,
          VisitContentHelpfulnessReason.encode(entry.helpfulnessReasons),
          entry.transcriptCapturedAt,
          entry.summaryStartedAt,
          entry.summaryEndAt,
        ],
      );
    }
    final changed = await batch.commit();
    return changed.fold<int>(0, (sum, count) => sum + (count as int));
  }

  Future<({int total, int pending})> counts() async {
    final total = await _db.db.rawQuery('SELECT COUNT(*) AS c FROM $_table');
    final pend = await _db.db.rawQuery(
      'SELECT COUNT(*) AS c FROM $_table WHERE upload_status = ?',
      [VisitContentUploadStatus.pending],
    );
    return (
      total: (total.first['c'] as int?) ?? 0,
      pending: (pend.first['c'] as int?) ?? 0,
    );
  }
}
