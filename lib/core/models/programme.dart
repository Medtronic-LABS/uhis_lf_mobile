/// The UHIS frontline health programmes surfaced by the AI Worklist.
///
/// The wire-side `diagnosisType[]` field (spice-service `PatientDTO`) and the
/// per-domain detail endpoints (`/medical-review/tb/details`, `/pregnancy/info`,
/// `/immunisation/list`, etc.) carry programme membership in different shapes;
/// [Programme.fromTag] is the single home for the mapping.
///
/// **PILOT-SCOPE v1** — only the 3 care journeys in [kPilotProgrammes] are active.
/// Non-pilot programmes remain in the enum so wire data from the server still
/// deserialises correctly; they are simply gated out of the UI and pathway engine.
/// To expand scope post-pilot, add programmes back to [kPilotProgrammes].
///
/// The actual selectable set enforced at runtime is stricter than
/// [kPilotProgrammes] alone — see
/// `ServiceSelectionResolver.excludedFromSelection`
/// (`lib/features/visit/triage/service_selection_resolver.dart`), the single
/// choke point where a visit's final programme set is filtered before Step 2
/// renders. `tb` is currently paused there (form content not yet aligned)
/// despite being listed in [kPilotProgrammes] below — the two lists
/// intentionally diverge until that work lands.
enum Programme {
  imci,
  anc,
  /// Standalone PW registration visit (PWPROFILE). Not a clinical ANC visit;
  /// captures LMP, gravida, parity only. Subsequent ANC visits use [Programme.anc].
  pw,
  pnc,
  ncd,
  tb,
  epi,
  nutrition,
  familyPlanning,
  cataract,
  eyeCare,
  /// Communicable Diseases: Spice's `other_services` screening (14 Yes/No
  /// questions, referral on the phone). SK only, any member.
  otherServices,
  unknown;

  // ---------------------------------------------------------------------------
  // PILOT-SCOPE v1: active programmes for the July 2026 field pilot.
  // 3 care journeys: sick child (imci), pregnancy (anc/pnc), NCD.
  // To restore a programme: add it here + un-comment blocks tagged PILOT-SCOPE.
  // ---------------------------------------------------------------------------
  static const Set<Programme> kPilotProgrammes = {
    Programme.imci,
    Programme.anc,
    Programme.pw,
    Programme.pnc,
    Programme.ncd,
    Programme.tb,
    Programme.familyPlanning,
    Programme.cataract,
    Programme.eyeCare,
    Programme.otherServices,
  };

  /// True when this programme is included in the v1 pilot scope.
  bool get isPilot => kPilotProgrammes.contains(this);

  /// Programmes the SK cannot start a visit for: no service card, never
  /// auto-selected (rules, symptom tags, enrolment), never reach Step 2.
  /// Wherever one would be chosen, its [kPausedFallback] is chosen instead
  /// (rules, symptom tags, enrolment and the final selection alike), or
  /// nothing. Data and history for them still sync and display. To
  /// re-enable one, remove it here: this set is the only switch.
  /// - [tb]: form content not yet aligned.
  /// - [nutrition]: no formType yet (GAP 12).
  /// - [cataract]: not an SK service (LEAP-308); its findings go to
  ///   [eyeCare] instead, see [kPausedFallback].
  static const Set<Programme> kPausedProgrammes = {
    Programme.tb,
    Programme.nutrition,
    Programme.cataract,
  };

  /// Where a paused programme's findings go instead, so a patient who
  /// matches only it still gets a visit (cataract signs → Eye Care).
  static const Map<Programme, Programme> kPausedFallback = {
    Programme.cataract: Programme.eyeCare,
  };

  /// True when the SK cannot start a visit for this programme.
  bool get isPaused => kPausedProgrammes.contains(this);

  /// [programmes] with each paused one replaced by its [kPausedFallback]
  /// (when that is not paused itself) or dropped.
  static Set<Programme> withoutPaused(Iterable<Programme> programmes) => {
        for (final p in programmes)
          if (!p.isPaused)
            p
          else if (kPausedFallback[p] case final f? when !f.isPaused)
            f,
      };

  /// Case-insensitive tag mapper. Accepts the strings the spice service
  /// returns in `diagnosisType[]`, on enrolment markers, and on follow-up rows.
  static Programme? fromTag(String? tag) {
    if (tag == null) return null;
    final t = tag.trim().toUpperCase();
    if (t.isEmpty) return null;
    switch (t) {
      case 'IMCI':
      case 'ICCM':
      case 'IMCI_GENERAL':
      case 'ICCM_UNDER_5':
      case 'ICCM_UNDER_2':
      case 'UNDER_5':
      // Spice Childhood Visit / Child Health card (formType pncChild).
      case 'CHILDHOOD_VISIT':
      case 'CHILDHOODVISIT':
      case 'CHILD_MENU':
      case 'PNCCHILD':
      case 'PNC_CHILD':
        return Programme.imci;
      case 'ANC':
      case 'PREGNANCY':
      case 'PREGNANT':
      case 'EMTCT':
        return Programme.anc;
      case 'PWPROFILE':
      case 'PW_PROFILE':
        return Programme.pw;
      case 'PNC':
      case 'POSTNATAL':
      case 'PREGNANCY_OUTCOME':
      case 'PREGNANCYOUTCOME':
      // Expanded form-type names used by the unified Step 2 form
      // (FormTypeResolver expands pnc → pncMother; child is its own menu).
      case 'PNCMOTHER':
      case 'PNC_MOTHER':
      case 'PNC_NEONATE':
      case 'PNCNEONATAL':
        return Programme.pnc;
      case 'NCD':
      case 'HYPERTENSION':
      case 'HTN':
      case 'DIABETES':
      case 'DM':
      case 'DIABETES_MELLITUS':
      case 'CVD':
      // UHIS assessment-history serviceProvided for NCD follow-up visits.
      // medicalReview == ncdmedicalreview (Android MenuConstants).
      case 'NCDMEDICALREVIEW':
      case 'NCD_MEDICAL_REVIEW':
      case 'MEDICALREVIEW':
      case 'MEDICAL_REVIEW':
        return Programme.ncd;
      case 'TB':
      case 'TUBERCULOSIS':
      case 'PRESUMPTIVE_TB':
        return Programme.tb;
      case 'EPI':
      case 'IMMUNIZATION':
      case 'IMMUNISATION':
      // Offline-sync / assessment-history type for EPI vaccination visits.
      case 'CHILD_IMMUNIZATION':
      case 'CHILDIMMUNIZATION':
      case 'CHILD_IMMUNISATION':
      case 'CHILDIMMUNISATION':
        return Programme.epi;
      case 'NUTRITION':
      case 'SAM':
      case 'MAM':
      case 'MALNUTRITION':
        return Programme.nutrition;
      case 'FAMILY_PLANNING':
      case 'FP':
      case 'FAMILYPLANNING':
        return Programme.familyPlanning;
      case 'CATARACT':
      case 'EYE_CATARACT':
        return Programme.cataract;
      case 'EYE_CARE':
      case 'EYE':
      case 'EYECARE':
        return Programme.eyeCare;
      case 'OTHER_SERVICES':
      case 'OTHERSERVICES':
      case 'COMMUNICABLE_DISEASES':
        return Programme.otherServices;
    }
    return null;
  }

  /// Canonical wire tag — used when persisting and when re-emitting to the
  /// server. Stable across the column `patient_programmes.programme`.
  String get wireTag {
    switch (this) {
      case Programme.imci:
        return 'IMCI';
      case Programme.anc:
        return 'ANC';
      case Programme.pw:
        return 'PWPROFILE';
      case Programme.pnc:
        return 'PNC';
      case Programme.ncd:
        return 'NCD';
      case Programme.tb:
        return 'TB';
      case Programme.epi:
        return 'EPI';
      case Programme.nutrition:
        return 'NUTRITION';
      case Programme.familyPlanning:
        return 'FAMILY_PLANNING';
      case Programme.cataract:
        return 'CATARACT';
      case Programme.eyeCare:
        return 'EYE_CARE';
      case Programme.otherServices:
        return 'OTHER_SERVICES';
      case Programme.unknown:
        return 'UNKNOWN';
    }
  }

  static Programme? fromWireTag(String? tag) {
    if (tag == null) return null;
    switch (tag.toUpperCase()) {
      case 'IMCI':
        return Programme.imci;
      case 'ANC':
        return Programme.anc;
      case 'PWPROFILE':
      case 'PW_PROFILE':
        return Programme.pw;
      case 'PNC':
        return Programme.pnc;
      case 'NCD':
        return Programme.ncd;
      case 'TB':
        return Programme.tb;
      case 'EPI':
        return Programme.epi;
      case 'NUTRITION':
        return Programme.nutrition;
      case 'FAMILY_PLANNING':
        return Programme.familyPlanning;
      case 'CATARACT':
        return Programme.cataract;
      case 'EYE_CARE':
        return Programme.eyeCare;
      case 'OTHER_SERVICES':
        return Programme.otherServices;
    }
    return null;
  }

  /// Human-readable form label shown in visit-flow dialogs and headers.
  String get displayName {
    switch (this) {
      case Programme.imci:
        return 'Child Visit';
      case Programme.anc:
        return 'ANC Visit';
      case Programme.pw:
        return 'PW Registration';
      case Programme.pnc:
        return 'PNC Visit';
      case Programme.ncd:
        return 'NCD Check';
      case Programme.tb:
        return 'TB Check';
      case Programme.epi:
        return 'Vaccination';
      case Programme.nutrition:
        return 'Nutrition';
      case Programme.familyPlanning:
        return 'Family Planning';
      case Programme.cataract:
        return 'Cataract';
      case Programme.eyeCare:
        return 'Eye Care';
      case Programme.otherServices:
        return 'Communicable Diseases';
      case Programme.unknown:
        return 'Scheduled Visit';
    }
  }

  /// Parse from any string, returning [Programme.unknown] if not recognized.
  static Programme fromString(String? s) {
    if (s == null || s.isEmpty) return Programme.unknown;
    final tag = s.trim().toUpperCase();
    
    // Try fromTag first (handles many variations)
    final fromTagResult = fromTag(tag);
    if (fromTagResult != null) return fromTagResult;
    
    // Direct enum name match
    for (final p in Programme.values) {
      if (p.name.toUpperCase() == tag) return p;
    }
    
    return Programme.unknown;
  }
}
