import 'member_dao.dart';

/// The fields the SK can change when editing a saved member, as stored
/// values (option ids, not form labels).
///
/// Every field is written as given, so `null` clears it. That is why this is
/// not a [HouseholdMemberEntity.copyWith], where `null` means "keep".
/// Gender and date of birth are not here: Spice locks both on edit.
class MemberEdit {
  const MemberEdit({
    required this.name,
    required this.phone,
    required this.phoneNumberCategory,
    required this.idType,
    required this.nationalId,
    required this.maritalStatus,
    required this.disability,
    required this.guardianId,
    required this.guardianFhirId,
    required this.qrCode,
    this.shasthyaShebikaId,
    this.villageId,
    this.villageName,
    this.subVillageId,
    this.subVillageName,
  });

  final String? name;
  final String? phone;
  final String? phoneNumberCategory;
  final String? idType;
  final String? nationalId;
  final String? maritalStatus;
  final String? disability;
  final String? guardianId;
  final String? guardianFhirId;
  final String? qrCode;

  /// An external member's location (LEAP-307), set only when the edit
  /// fills one that was empty; null leaves the saved value alone.
  final String? shasthyaShebikaId;
  final String? villageId;
  final String? villageName;
  final String? subVillageId;
  final String? subVillageName;

  /// The `members` columns this edit changes on [before], with their new
  /// values. Empty means nothing changed (Spice
  /// `hasMeaningfulMemberChanges`), so there is nothing to save or sync.
  /// Blank and null count as the same value.
  Map<String, Object?> changesFrom(HouseholdMemberEntity before) {
    final pairs = <String, (String?, String?)>{
      'name': (before.name, name),
      'phone': (before.phone, phone),
      'phone_number_category':
          (before.phoneNumberCategory, phoneNumberCategory),
      'id_type': (before.idType, idType),
      'national_id': (before.nationalId, nationalId),
      'marital_status': (before.maritalStatus, maritalStatus),
      'disability': (before.disability, disability),
      'guardian_id': (before.guardianId, guardianId),
      'qr_code': (before.qrCode, qrCode),
      if (shasthyaShebikaId != null)
        'shasthya_shebika_id': (before.shasthyaShebikaId, shasthyaShebikaId),
      if (villageId != null) 'village_id': (before.villageId, villageId),
      if (villageName != null)
        'village_name': (before.villageName, villageName),
      if (subVillageId != null)
        'sub_village_id': (before.subVillageId, subVillageId),
      if (subVillageName != null)
        'sub_village_name': (before.subVillageName, subVillageName),
    };
    final changes = <String, Object?>{
      for (final MapEntry(key: column, value: (old, now)) in pairs.entries)
        if (_clean(old) != _clean(now)) column: _clean(now),
    };
    // The guardian's server id follows the guardian; it is not compared on
    // its own because the form only knows it when the guardian has one.
    if (changes.containsKey('guardian_id')) {
      changes['guardian_fhir_id'] = _clean(guardianFhirId);
    }
    return changes;
  }

  static String? _clean(String? v) {
    final t = v?.trim();
    return t == null || t.isEmpty ? null : t;
  }
}
