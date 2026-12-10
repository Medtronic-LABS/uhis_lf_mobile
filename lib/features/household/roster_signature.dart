import 'package:sqflite/sqflite.dart';

import '../../core/db/app_database.dart';

/// A cheap fingerprint of the local data the Members list is built from.
///
/// The Members list used to rebuild its whole roster (every household and
/// member, plus their badge queries) each time the SK came back from a
/// patient. On a roster of ~4,200 members that held the database for
/// seconds, and the next patient opened waited behind it. Comparing this
/// fingerprint before and after lets the list skip the rebuild when nothing
/// it shows has changed.
///
/// It changes when a row is added, removed or replaced in any table the list
/// reads (count and max rowid), and when a member, household or local
/// assessment is edited (max `updated_at`; the edits made from the patient
/// screen, such as active/deceased status, stamp it).
Future<String> rosterSignature(DatabaseExecutor db) async {
  const withUpdatedAt = [
    AppDatabase.tableMembers,
    AppDatabase.tableHouseholds,
    AppDatabase.tableLocalAssessments,
  ];
  const rowOnly = [
    AppDatabase.tablePatientProgrammes,
    AppDatabase.tableAssessments,
  ];
  final parts = [
    for (final t in withUpdatedAt)
      "(SELECT COUNT(*) || '/' || IFNULL(MAX(rowid), 0) || '/' || "
          "IFNULL(MAX(updated_at), 0) FROM $t)",
    for (final t in rowOnly)
      "(SELECT COUNT(*) || '/' || IFNULL(MAX(rowid), 0) FROM $t)",
  ];
  final rows = await db.rawQuery("SELECT ${parts.join(" || '|' || ")} AS sig");
  return rows.first['sig']?.toString() ?? '';
}
