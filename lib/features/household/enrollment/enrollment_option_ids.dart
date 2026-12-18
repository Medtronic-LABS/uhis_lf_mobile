import '../../visit/forms/form_config.dart';

/// Resolves household / member option values to the option **ids** declared
/// in `assets/forms/field_library.json` — the values Spice stores and sends.
///
/// The enrollment screens still render English labels ("Male", "BRAC VO",
/// "Personal (Self)"); this is the one place those labels become ids, so the
/// local row (and therefore every payload built from it) carries the same
/// value online and offline. Accepts an id, English label or Bangla label
/// (via [FieldOption.matchId]); an unmatched value is returned unchanged so
/// nothing the SK entered is silently dropped.
class EnrollmentOptionIds {
  EnrollmentOptionIds(Map<String, FieldDef> fields) : _fields = fields;

  /// Uses the app-wide [FormConfig] loaded at startup (`main.dart`).
  factory EnrollmentOptionIds.fromFormConfig() =>
      EnrollmentOptionIds(FormConfig.instance.fields);

  final Map<String, FieldDef> _fields;

  // field_library.json keys (Spice member_registration / household_registration).
  static const _householdTypeKey = 'household_type';
  static const _occupationKey = 'householdHeadOccupation';
  static const _genderKey = 'gender';
  static const _maritalStatusKey = 'maritalStatus';
  static const _phoneCategoryKey = 'phoneNumberCategory';
  static const _idTypeKey = 'id_type';
  static const _disabilityKey = 'disability';

  /// `BRACVO` / `BRACNVO`.
  String? householdType(String? value) => _id(_householdTypeKey, value);

  /// Spice occupation ids (same text as the English label).
  String? occupation(String? value) => _id(_occupationKey, value);

  /// `male` / `female` / `Other`.
  String? gender(String? value) => _id(_genderKey, value);

  /// `married` / `single` / `unmarried`.
  String? maritalStatus(String? value) => _id(_maritalStatusKey, value);

  /// `personal` / `household_head` / `family` / `friend`.
  String? phoneNumberCategory(String? value) => _id(_phoneCategoryKey, value);

  /// `nid` / `brn` / `na`.
  String? idType(String? value) => _id(_idTypeKey, value);

  /// `present` / `absent`. The enrollment UI asks Yes/No ("does the member
  /// have a disability?"), so map those before the option lookup.
  String? disability(String? value) {
    final s = value?.trim().toLowerCase();
    if (s == null || s.isEmpty) return null;
    if (s == 'yes') return 'present';
    if (s == 'no' || s == 'none') return 'absent';
    return _id(_disabilityKey, value);
  }

  String? _id(String fieldKey, String? value) {
    if (value == null || value.trim().isEmpty) return null;
    final options = _fields[fieldKey]?.options ?? const <FieldOption>[];
    return FieldOption.matchId(value.trim(), options) ?? value.trim();
  }
}
