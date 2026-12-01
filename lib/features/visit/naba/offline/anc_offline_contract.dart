import '../../../../core/clinical/guidelines/guideline_models.dart';

/// The one declared contract between the ANC offline rules and a stored
/// `anc.md` pack: every pointer id the selector and composer can cite, with
/// the section it must belong to. The rules read ids by number, so a pack
/// that renumbers sections would cite the wrong text (or send a
/// health-worker-only line to the family); [matches] is checked before any
/// plan is composed.
abstract final class AncOfflineContract {
  /// Pointer id -> section key (the text before the title in
  /// [GuidelinePointer.section], e.g. `ANC-7`).
  static const Map<String, String> sectionById = {
    'ANC-2.5': 'ANC-2',
    'ANC-2.6': 'ANC-2',
    'ANC-2.7': 'ANC-2',
    'ANC-3.5': 'ANC-3',
    'ANC-3.6': 'ANC-3',
    'ANC-4.3': 'ANC-4',
    'ANC-4.4': 'ANC-4',
    'ANC-4.5': 'ANC-4',
    'ANC-5.2': 'ANC-5',
    'ANC-5.3': 'ANC-5',
    'ANC-5.8': 'ANC-5',
    'ANC-5.9': 'ANC-5',
    'ANC-6.3': 'ANC-6',
    'ANC-7.1': 'ANC-7',
    'ANC-7.3': 'ANC-7',
    'ANC-7.4': 'ANC-7',
    'ANC-7.7': 'ANC-7',
    'ANC-7.9': 'ANC-7',
    'ANC-8.1': 'ANC-8',
    'ANC-8.2': 'ANC-8',
    'ANC-8.3': 'ANC-8',
    'ANC-8.4': 'ANC-8',
    'ANC-8.5': 'ANC-8',
  };

  /// Sections whose findings may go to the family on WhatsApp: supplements
  /// and rest (5), nutrition (6), danger signs (7) and birth preparedness
  /// (8). Risk assessment (3) and examination (4) stay in the SK's lists
  /// only. A clinical lead may widen this (spec Open decision 15).
  static const familyFacingSections = {'ANC-5', 'ANC-6', 'ANC-7', 'ANC-8'};

  /// `ANC-7 — Danger signs...` -> `ANC-7`.
  static String sectionKey(String section) => section.split(' ').first;

  static bool isFamilyFacing(GuidelinePointer pointer) =>
      familyFacingSections.contains(sectionKey(pointer.section));

  /// True when every contract id is in [pack] under its expected section.
  static bool matches(GuidelinePack pack) {
    for (final entry in sectionById.entries) {
      final pointer = pack.byId(entry.key);
      if (pointer == null || sectionKey(pointer.section) != entry.value) {
        return false;
      }
    }
    return true;
  }
}
