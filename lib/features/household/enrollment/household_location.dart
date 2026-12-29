import '../../../core/auth/user_hierarchy_service.dart';
import '../../../core/db/member_dao.dart';

/// An external member (LEAP-307): no household reference of any kind. A
/// member with an empty `household_id` but a household reference or FHIR
/// id still belongs to that household.
bool isExternalMember(HouseholdMemberEntity m) =>
    [m.householdId, m.householdReferenceId, m.householdFhirId]
        .every((v) => (v?.trim() ?? '').isEmpty);

// Location pickers shared by Create Household and the external member form
// (LEAP-303, LEAP-307): SS, then Village; the Union is the village's parent.

/// Village choices for the selected SS (LEAP-303), as Spice's
/// getSubVillagesByShasthyaShebikaId: the SS's own villages, or every
/// village when the SS carries none. Empty until an SS is chosen.
List<SubVillageRef> householdVillageOptions(
  SsWorker? ss,
  List<SubVillageRef> allVillages,
) {
  if (ss == null) return const [];
  return ss.subVillages.isNotEmpty ? ss.subVillages : allVillages;
}

/// The Union is not shown (Spice keeps village_id hidden): it is the chosen
/// village's parent, as Spice's applyVillageIdFromSubVillageSelection.
///
/// Synced villages always carry their parent: Spice stores it as a non-null
/// `SubVillageEntity.villageId`. Null here only for bad data, which submit
/// then rejects as a missing Village.
VillageRef? householdUnionFor(
  SubVillageRef? village,
  List<VillageRef> unions,
) {
  final id = village?.villageId;
  if (id == null || id.isEmpty) return null;
  return unions.where((u) => u.id == id).firstOrNull;
}

/// The location fields submit hands the controller (LEAP-303): the chosen
/// Village and, as `villageId`, its parent Union — the village's own parent
/// id first, as Spice's applyVillageIdFromSubVillageSelection.
({
  String? villageId,
  String? villageName,
  String subVillageId,
  String subVillageName,
}) householdLocationFields(SubVillageRef? village, VillageRef? union) {
  final parentId = village?.villageId;
  return (
    villageId: parentId != null && parentId.isNotEmpty ? parentId : union?.id,
    villageName: union?.name,
    subVillageId: village?.id ?? '',
    subVillageName: village?.name ?? '',
  );
}
