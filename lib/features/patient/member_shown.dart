import '../../core/db/member_dao.dart' show HouseholdMemberEntity;

/// Whether [member], a row saved on this phone, is the patient a details
/// page opened with [routeId] shows, so the page may offer Edit for it.
///
/// Local and server ids are both plain integers, and search opens a member
/// that isn't on this phone by its server id, which can equal some other
/// member's local id. So a local-id match alone is not enough:
/// - [routeId] is the member's server patient id or FHIR id; or
/// - [routeId] is its local id and the member has no patient id yet (lists
///   open a member by its local id while it has none); or
/// - [routeId] is its local id and the caller's [callerPatientId] is the
///   member's own patient id. The Members list opens every member by its
///   local id and passes its patient id too (LEAP-325); a colliding server
///   id from search names a different patient id.
bool isMemberShown(
  HouseholdMemberEntity member,
  String routeId, {
  String? callerPatientId,
}) {
  final patientId = (member.patientId ?? '').trim();
  if (patientId.isNotEmpty && patientId == routeId) return true;
  if (member.fhirId != null && member.fhirId == routeId) return true;
  if (member.id != routeId) return false;
  return patientId.isEmpty || patientId == (callerPatientId ?? '').trim();
}
