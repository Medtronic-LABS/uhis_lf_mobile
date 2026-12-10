/// The id the Members list opens a patient with.
///
/// Prefers the member's local row id: the patient screen resolves it with a
/// primary-key lookup, the same way the dashboard opens a patient. The national
/// patient id (e.g. "06401932853901") is only the fallback; resolving it takes
/// several extra lookups, and the screen's vitals query, which is keyed on
/// the local id, came back empty for it.
String? memberRouteId({String? localId, String? patientId}) {
  final local = localId?.trim();
  if (local != null && local.isNotEmpty) return local;
  final national = patientId?.trim();
  if (national != null && national.isNotEmpty) return national;
  return null;
}
