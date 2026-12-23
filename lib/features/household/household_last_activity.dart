/// The household detail "Last Visit" date (LEAP-304).
///
/// Spice shows `last_activity_at`: the latest of household / member record
/// changes and any member's visit (`HouseholdDAO
/// .getHouseholdsWithLastActivity`), so a new household shows the day it was
/// registered instead of "Never visited". Here the record part is when the
/// household or a member was registered (`created_at`) — see
/// `HouseholdDao.lastRecordCreatedMs` for why not `updated_at`.
///
/// [lastVisit] is the newest member visit; [recordCreatedMs] the newest
/// household or member registration. Null only when neither is known — the
/// screen then says "Never visited".
DateTime? householdLastActivity({
  DateTime? lastVisit,
  int? recordCreatedMs,
}) {
  final record = recordCreatedMs == null || recordCreatedMs <= 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(recordCreatedMs);
  if (record == null) return lastVisit;
  if (lastVisit == null) return record;
  return record.isAfter(lastVisit) ? record : lastVisit;
}
