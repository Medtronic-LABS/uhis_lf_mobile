/// Whether a patient qualifies for at least one clinical service/programme.
library;

/// True if a patient of this age qualifies for at least one clinical
/// service/programme, mirroring `SymptomPickerScreen`'s service-card
/// eligibility rules (`_InlineServiceSelector._visibleCards`): vaccination
/// and IMCI need `PatientContext.isYoungChild` (< 25 months); every other
/// programme (ANC/PNC/FP/PW/NCD/TB) needs age 15+ (the female-only branches
/// there are a subset of the 15+ rule, so gender never changes this
/// *any-eligible* outcome — only which specific card shows). The real gap is
/// approximately ages 3–14: too old for vaccination/IMCI, too young for the
/// 15+ programmes.
///
/// This function only has whole years to work with, so it can't reproduce
/// `isYoungChild`'s exact 25-month cutoff — it deliberately over-approximates
/// to `ageYears < 3` (covers 0–2 years fully) rather than under-approximate,
/// per the fail-open philosophy below: a 2-year-1-month patient reads as
/// "eligible" here even though no card would actually render for them, which
/// is the safe direction (never falsely blocks a patient from starting care).
///
/// A null age fails OPEN (returns true) — an unknown age must never block a
/// patient from starting care.
///
/// `_visibleCards` is private to its file, so this can't be automatically
/// cross-checked against it — `test/core/clinical/service_eligibility_test.dart`
/// only pins this function's own behavior at the age boundaries. If
/// `_visibleCards`'s rules ever change, update this function to match by hand.
bool hasAnyEligibleProgramme({required int? ageYears}) {
  if (ageYears == null) return true;
  return ageYears < 3 || ageYears >= 15;
}

/// What Start Checkup does for a member who is not a young child.
enum StartCheckupGate {
  /// Go on to Step 2.
  proceed,

  /// Only Communicable Diseases applies and it isn't ticked yet.
  selectService,

  /// No service applies at this age ("No eligible programmes").
  noEligible,
}

/// Start Checkup for a member 25 months or older. Communicable Diseases
/// is offered at every age (Spice `other_services`: minAge 0, no maxAge),
/// so it opens the 3–14 gap that [hasAnyEligibleProgramme] leaves.
StartCheckupGate startCheckupGate({
  required int? ageYears,
  required bool communicableDiseasesVisible,
  required bool communicableDiseasesSelected,
}) {
  if (hasAnyEligibleProgramme(ageYears: ageYears)) {
    return StartCheckupGate.proceed;
  }
  if (communicableDiseasesSelected) return StartCheckupGate.proceed;
  if (communicableDiseasesVisible) return StartCheckupGate.selectService;
  return StartCheckupGate.noEligible;
}

/// The young-child (under 25 months) Step 1 button.
enum YoungChildCta {
  /// Nothing selected: button disabled.
  disabled,

  /// Vaccination only: opens the immunisation step.
  vaccination,

  /// Anything else: Start Checkup.
  checkup,
}

/// Which young-child button shows. Communicable Diseases counts as a
/// selection, and with it Vaccination no longer means vaccination-only.
YoungChildCta youngChildCta({
  required bool vaccination,
  required bool childHealth,
  required bool communicableDiseases,
}) {
  if (!vaccination && !childHealth && !communicableDiseases) {
    return YoungChildCta.disabled;
  }
  if (vaccination && !childHealth && !communicableDiseases) {
    return YoungChildCta.vaccination;
  }
  return YoungChildCta.checkup;
}

/// Whether the patient page's Start Visit can open Step 1. Communicable
/// Diseases is offered at every age unless already done today, so a
/// 3–14-year-old can still start a visit for it.
bool canStartVisit({
  required int? ageYears,
  required bool communicableDiseasesDoneToday,
}) =>
    hasAnyEligibleProgramme(ageYears: ageYears) ||
    !communicableDiseasesDoneToday;
