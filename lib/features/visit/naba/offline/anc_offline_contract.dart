import '../../../../core/clinical/guidelines/guideline_models.dart';

/// The one declared contract between the ANC offline rules and a stored
/// `anc.md` pack: every pointer id the selector and composer can cite, with
/// the section it must belong to. The rules read ids by number, so a pack
/// that renumbers sections would cite the wrong text (or send a
/// health-worker-only line to the family); [matches] is checked before any
/// plan is composed.
///
/// Ids are hand-written next to their headings in `anc.md`, so an inserted
/// section renumbers ids and headings together and keys alone cannot catch
/// it. The contract therefore pins the full heading of every section it
/// relies on ([sectionHeadings]). A heading reworded on the server is
/// refused and the plan falls back to the template (fail closed): a reworded
/// heading needs an app update; this is deliberate.
abstract final class AncOfflineContract {
  // The one home of every pointer id the ANC rules cite, named by role.
  static const visitsFour = 'ANC-2.5';
  static const doctorCheckUp = 'ANC-2.6';
  static const visitsSix = 'ANC-2.7';
  static const highRiskCharacteristics = 'ANC-3.5';
  static const highRiskIdentification = 'ANC-3.6';
  static const highBloodPressure = 'ANC-4.3';
  static const weightGain = 'ANC-4.4';
  static const fundalHeight = 'ANC-4.5';
  static const ironCalcium = 'ANC-5.2';
  static const ironCalciumTiming = 'ANC-5.3';
  static const ttVaccine = 'ANC-5.8';
  static const fetalMovement = 'ANC-5.9';
  static const anaemiaDiet = 'ANC-6.3';
  static const bleeding = 'ANC-7.1';
  static const preEclampsiaSigns = 'ANC-7.3';
  static const convulsions = 'ANC-7.4';
  static const feverDischarge = 'ANC-7.7';
  static const goToHospital = 'ANC-7.9';
  static const homeDelivery = 'ANC-8.1';
  static const deliveryFacility = 'ANC-8.2';
  static const savings = 'ANC-8.3';
  static const bloodGroup = 'ANC-8.4';
  static const transport = 'ANC-8.5';

  /// Section key -> the exact heading in [GuidelinePointer.section] for every
  /// section the contract relies on (the one home of the keys' headings).
  static const Map<String, String> sectionHeadings = {
    'ANC-2': 'ANC-2 — Visit schedule',
    'ANC-3': 'ANC-3 — Pregnancy history and risk assessment',
    'ANC-4': 'ANC-4 — Examination and tests',
    'ANC-5': 'ANC-5 — Care during pregnancy',
    'ANC-6': 'ANC-6 — Nutrition',
    'ANC-7':
        'ANC-7 — Danger signs during pregnancy, labour and after childbirth',
    'ANC-8': 'ANC-8 — Birth preparedness and institutional delivery',
    'ANC-10': 'ANC-10 — Essential newborn care (counselling from 35 weeks)',
    'ANC-11': 'ANC-11 — Newborn danger signs (counselling from 35 weeks)',
    'ANC-12': 'ANC-12 — Importance of colostrum (counselling from 35 weeks)',
  };

  /// Pointer id -> section key (the text before the title in
  /// [GuidelinePointer.section], e.g. `ANC-7`).
  static const Map<String, String> sectionById = {
    visitsFour: 'ANC-2',
    doctorCheckUp: 'ANC-2',
    visitsSix: 'ANC-2',
    highRiskCharacteristics: 'ANC-3',
    highRiskIdentification: 'ANC-3',
    highBloodPressure: 'ANC-4',
    weightGain: 'ANC-4',
    fundalHeight: 'ANC-4',
    ironCalcium: 'ANC-5',
    ironCalciumTiming: 'ANC-5',
    ttVaccine: 'ANC-5',
    fetalMovement: 'ANC-5',
    anaemiaDiet: 'ANC-6',
    bleeding: 'ANC-7',
    preEclampsiaSigns: 'ANC-7',
    convulsions: 'ANC-7',
    feverDischarge: 'ANC-7',
    goToHospital: 'ANC-7',
    homeDelivery: 'ANC-8',
    deliveryFacility: 'ANC-8',
    savings: 'ANC-8',
    bloodGroup: 'ANC-8',
    transport: 'ANC-8',
  };

  /// Anchors for the checklist sections no contract id above sits in: the
  /// first staged pointer of each week-35+ section (10-12), so a pack that
  /// inserts or renumbers sections there is rejected by [matches].
  static const Map<String, String> checklistAnchors = {
    'ANC-10.1': 'ANC-10',
    'ANC-11.1': 'ANC-11',
    'ANC-12.1': 'ANC-12',
  };

  /// Sections the trimester checklist may send to the family on WhatsApp:
  /// exactly the sections of the staged pointers in the v1 golden pack
  /// (antenatal visits 2, supplements and rest 5, nutrition 6, and the
  /// week-35+ delivery and newborn-care sections 10-12). A staged pointer in
  /// any other section (for example a health-worker-only risk or examination
  /// line from a later pack) stays in the SK's own counselling list and is
  /// never sent to the family. Pending clinical sign-off (spec Open decision
  /// 15), like [familyFacingSections].
  static const checklistSections = {
    'ANC-2',
    'ANC-5',
    'ANC-6',
    'ANC-10',
    'ANC-11',
    'ANC-12',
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

  static bool isChecklistFamilyFacing(GuidelinePointer pointer) =>
      checklistSections.contains(sectionKey(pointer.section));

  /// True when every contract id and checklist anchor is in [pack] under the
  /// exact expected heading ([sectionHeadings]).
  static bool matches(GuidelinePack pack) {
    for (final entry in [...sectionById.entries, ...checklistAnchors.entries]) {
      final pointer = pack.byId(entry.key);
      if (pointer == null || pointer.section != sectionHeadings[entry.value]) {
        return false;
      }
    }
    return true;
  }
}
