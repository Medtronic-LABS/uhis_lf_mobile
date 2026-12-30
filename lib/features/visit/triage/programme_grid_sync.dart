import '../../../core/models/programme.dart';
import '../../../core/risk/pregnancy_rmnch_menu_gating.dart';
import '../../../core/db/pregnancy_snapshot_dao.dart';

/// Pure helpers for the Step 1 eligible-services grid.
///
/// Keeps pathway ↔ SK selection merge rules testable without widget pumping.
abstract final class ProgrammeGridSync {
  ProgrammeGridSync._();

  /// Female-only maternal / reproductive programmes.
  ///
  /// Never auto-select or seed these for confirmed male patients — symptom
  /// catalogue tags (e.g. chest_pain → ANC+NCD) and bad ANC/PW enrolment
  /// data must not open pregnancy forms for males.
  static const Set<Programme> maternalProgrammes = {
    Programme.anc,
    Programme.pnc,
    Programme.pw,
    Programme.familyPlanning,
  };

  /// Pathway activations that should be added to the SK's selection set.
  ///
  /// Never resurrects a programme the SK explicitly deselected in this visit
  /// ([dismissedBySk]) — even when the pathway engine still considers it active.
  static Set<Programme> additionsFromPathways({
    required Set<Programme> activated,
    required Set<Programme> selected,
    required Set<Programme> dismissedBySk,
  }) =>
      activated.difference(selected).difference(dismissedBySk);

  /// Drops [maternalProgrammes] when [isMale] is true; otherwise returns
  /// [programmes] unchanged. Prefer this over `!isFemale` so `Sex.unknown`
  /// patients are not blocked by missing gender data.
  static Set<Programme> withoutMaternalIfMale(
    Set<Programme> programmes, {
    required bool isMale,
  }) =>
      isMale ? programmes.difference(maternalProgrammes) : programmes;

  /// Enrolled programmes that may be auto-selected for *this* visit.
  ///
  /// Maternal programmes are gated by current state so a historical PNC
  /// enrollment does not force PNC forms onto a still-pregnant ANC visit
  /// (and vice versa). NCD / FP / other programmes stay eligible when enrolled.
  /// Confirmed males never receive maternal seeds regardless of pregnancy
  /// flags or stale ANC/PW enrolment.
  static Set<Programme> applicableEnrolledSeed({
    required Set<Programme> enrolled,
    required bool isPregnant,
    required bool isPostpartum,
    bool isMale = false,
  }) {
    // Paused programmes go through Programme.withoutPaused, the single
    // switch: Cataract enrolment seeds Eye Care, TB / Nutrition seed
    // nothing. Un-pausing one seeds it again with no change here.
    return Programme.withoutPaused(enrolled.where((p) {
      switch (p) {
        case Programme.anc:
        case Programme.pw:
          return !isMale && isPregnant;
        case Programme.pnc:
          return !isMale && isPostpartum;
        case Programme.unknown:
          return false;
        // Communicable Diseases is picked by the SK (a Spice menu tile),
        // never seeded from enrolment.
        case Programme.otherServices:
          return false;
        // FP: hidden during pregnancy; after delivery only once PNC is enrolled.
        case Programme.familyPlanning:
          if (isMale) return false;
          if (isPregnant) return false;
          if (isPostpartum) return enrolled.contains(Programme.pnc);
          return true;
        // Other non-maternal programmes are always applicable when enrolled.
        case Programme.ncd:
        case Programme.eyeCare:
        case Programme.epi:
        case Programme.imci:
        case Programme.cataract:
        case Programme.tb:
        case Programme.nutrition:
          return true;
      }
    }));
  }

  /// Programmes a selected symptom's catalogue tag set should contribute to
  /// auto-selection. Excludes [Programme.imci]/[Programme.epi] unless
  /// [isChildVisitEligible] -- several everyday adult symptoms (fever,
  /// vomiting, edema, convulsions, unconscious, difficulty breathing) are
  /// cross-tagged with imci in `UnifiedSymptomCatalog` for clinical-rule
  /// relevance elsewhere, and folding that tag into an adult's selection
  /// would falsely mark the visit as a child visit (see
  /// `VisitFlowScreen._isChildVisit`), routing Step 2 to the immunisation
  /// timeline instead of the real programme form.
  ///
  /// When [isMale] is true, also drops [maternalProgrammes] so ANC-tagged
  /// adult symptoms (chest pain, headache, …) cannot silently open ANC/PNC
  /// forms for male patients.
  ///
  /// Paused programmes go to their fallback ([Programme.withoutPaused]):
  /// "Gradual vision loss", tagged only cataract, selects Eye Care.
  static Set<Programme> catalogProgrammesFor(
    Set<Programme> symptomProgrammes, {
    required bool isChildVisitEligible,
    bool isMale = false,
  }) {
    final withoutChild = isChildVisitEligible
        ? Set<Programme>.from(symptomProgrammes)
        : symptomProgrammes.difference({Programme.imci, Programme.epi});
    return withoutMaternalIfMale(
      Programme.withoutPaused(withoutChild),
      isMale: isMale,
    );
  }

  /// Drops [Programme.pnc] unless the patient is postpartum, on a PO visit,
  /// or [pncEligibleForActivation] (PO can be recorded this session).
  static Set<Programme> withoutPncUnlessPostpartum(
    Set<Programme> programmes, {
    required bool isPostpartum,
    bool isDeliveryVisit = false,
    bool pncEligibleForActivation = false,
  }) {
    if (isPostpartum && !isDeliveryVisit) return programmes;
    if (isDeliveryVisit || pncEligibleForActivation) return programmes;
    return programmes.difference({Programme.pnc});
  }

  /// True when [Programme.pnc] is selected but delivery is not yet on record
  /// — the visit must capture PO this session (PW+ANC parity at Continue).
  static bool shouldAutoEnableDeliveryForPnc({
    required bool hasPnc,
    required bool isPostpartum,
  }) =>
      hasPnc && !isPostpartum;

  /// Clears ANC/PW when a delivery visit is required for PNC (Continue backfill).
  static Set<Programme> applyPncRequiresDelivery(Set<Programme> programmes) {
    return programmes
      ..remove(Programme.anc)
      ..remove(Programme.pw);
  }

  /// Apply Pregnancy Outcome (delivery) selection to the service grid.
  ///
  /// Clears **only** ANC and PW. PNC stays optional — the SK may combine PO +
  /// PNC on the same visit. Other selected programmes (NCD, etc.) stay on.
  static ({Set<Programme> selected, Set<Programme> dismissedBySk})
      applyDeliverySelected({
    required Set<Programme> selected,
    required Set<Programme> dismissedBySk,
  }) {
    final nextSelected = Set<Programme>.from(selected)
      ..remove(Programme.anc)
      ..remove(Programme.pw);
    final nextDismissed = Set<Programme>.from(dismissedBySk)
      ..add(Programme.anc)
      ..add(Programme.pw);
    return (selected: nextSelected, dismissedBySk: nextDismissed);
  }

  /// Whether the Pregnancy Outcome (delivery) card should be locked
  /// (disabled) in the Step 1 service grid.
  ///
  /// When an open pregnancy episode exists, [isPregnant] alone isn't enough
  /// to unlock this — it's derived from three legacy signals (synced
  /// `pregnancyFacts`, `activeProgrammes.contains(Programme.pw)`, or a raw
  /// JSON flag on the patient record, see `PatientContextBuilder`) that can
  /// disagree with `PregnancyEpisodeDao`'s own open-episode row — e.g. a
  /// patient flagged pregnant by a stale/legacy signal but never actually
  /// registered (no open episode). This is the original bug this function
  /// was written to fix: *"Patient P1 is not registered for PW, still
  /// Pregnancy Outcome is showing."*
  ///
  /// When NO episode exists at all, though, Outcome is deliberately
  /// unlocked regardless of `isPregnant` — this supports an SK reaching a
  /// household *after* the child is already born, with no prior PW/ANC visit
  /// and therefore no local episode to check `isPregnant` against.
  /// Submitting in this state creates-and-closes a fresh episode in one
  /// shot (see `PregnancyEpisodeDao.closeEpisode` and
  /// `UnifiedFormNotifier._persistPregnancyEpisodeAfterSubmit`). Don't
  /// re-lock this branch — it's an intentional allowance, not a regression
  /// of the bug fix above.
  /// Spice `isPOMenuDisable` + patient-level postpartum from context.
  static bool isPregnancyOutcomeLocked({
    required bool isPostpartumFromContext,
    PregnancySnapshotRow? relevantObstetric,
    DateTime? now,
  }) {
    if (isPostpartumFromContext) return true;
    return PregnancyRmnchMenuGating.isPregnancyOutcomeLocked(
      relevantObstetric,
      now: now,
    );
  }

  /// Whether the Step 1 ANC card should be locked (disabled).
  ///
  /// Mirrors [ServiceSelectionResolver]'s postpartum ANC strip and Spice's
  /// single-RMNCH-tile switch to PNC after delivery — postpartum blocks ANC
  /// regardless of historical PW/ANC enrolment ([isPwGateOpen]).
  static bool isAncGridLocked({
    required bool isPostpartum,
    required bool isPwGateOpen,
    required bool isDeliveryVisit,
    required bool ancRevisitTooSoon,
    bool ancEarlyLmpBlocked = false,
  }) {
    if (isPostpartum) return true;
    if (ancEarlyLmpBlocked) return true;
    return !isPwGateOpen || isDeliveryVisit || ancRevisitTooSoon;
  }
}
