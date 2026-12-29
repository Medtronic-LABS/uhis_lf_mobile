import 'nid_ocr_service.dart';

/// Builds GoRouter `extra` for [/household/enrollment/link-member] from data
/// already on the household roster — no SQLite round-trip before [push].
Map<String, dynamic> buildLinkMemberRouteExtra({
  required String localHouseholdId,
  String? householdFhirId,
  required String householdName,
  required String householdNo,
  required String villageName,
  required String villageId,
  required String subVillageId,
  required String subVillageName,
  required List<String> memberNames,
  required String headName,
  required String headPhoneNumber,
  required NidScanResult scanResult,
}) {
  final trimmedFhir = householdFhirId?.trim();
  final serverHouseholdId = trimmedFhir != null && trimmedFhir.isNotEmpty
      ? trimmedFhir
      : localHouseholdId;

  final extra = <String, dynamic>{
    'householdId': serverHouseholdId,
    'householdReferenceId': localHouseholdId,
    'householdName': householdName,
    'householdNo': householdNo,
    'headName': headName,
    'headPhoneNumber': headPhoneNumber,
    'villageId': villageId,
    'villageName': villageName,
    'subVillageId': subVillageId,
    'subVillageName': subVillageName,
    'memberNames': memberNames,
  };

  return extra..addAll(scanRouteExtra(scanResult));
}

/// The scanned card's fields for a member form's route `extra`: empty
/// unless the scan read a card ("Register manually" opens a blank form).
Map<String, dynamic> scanRouteExtra(NidScanResult scanResult) {
  final data = scanResult.data;
  if (scanResult.status != NidScanStatus.success || data == null) {
    return {};
  }
  final genderLabel = data.gender?.label;
  return {
    'fromNidScan': true,
    'nidNumber': data.nidNumber,
    'name': data.name,
    'dateOfBirth': data.dateOfBirth,
    if (genderLabel != null && genderLabel.isNotEmpty) 'gender': genderLabel,
  };
}
