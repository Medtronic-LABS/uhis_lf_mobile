import '../../../core/models/programme.dart';
import '../naba/naba_models.dart';
import 'childhood_visit.dart';

/// Builds Spice-shaped assessment `summary` / `otherDetails` patches from
/// Step 3 (visit recommendation) inputs.
///
/// Spice writes these into `AssessmentViewModel.otherAssessmentDetails` on the
/// summary screen and persists them via `updateOtherAssessmentDetails()` before
/// offline-sync. On the wire they become `assessments[].summary` (not inside
/// `assessmentDetails`).
abstract final class VisitSummaryDetails {
  VisitSummaryDetails._();

  /// Assessment types that are never referred on Android — neither form has
  /// a referral outcome (AssessmentRepository.getReferralStatus(null) →
  /// Recovered) — so another programme's referral on the same visit must not
  /// mark them referred, at submit or at Step 3 Accept: for FP the server
  /// would open a FAMILY_PLANNING referral ticket (createReferralTicket).
  /// Spice has no referral for these: PW and FP summaries have no referral
  /// field, and eye care saves with a null referral result
  /// (EyeCareAssessmentFragment.onFormSubmit). Pregnancy outcome too:
  /// Spice `calculatePregnancyOutcomeStatus` only records "Recovered", so
  /// the row is never referred and has no summary.
  static const neverReferredAssessmentTypes = {
    'PWPROFILE',
    'FAMILY_PLANNING',
    'PREGNANCY_OUTCOME',
    'PREGNANCYOUTCOME',
    'EYE_CARE',
  };

  /// Whether [assessmentType] is never referred, under any spelling the
  /// app uses for it (`eye_care`, `EYECARE`, `EYE`, `FP`, `PW_PROFILE`).
  static bool isNeverReferred(String? assessmentType) {
    if (assessmentType == null || assessmentType.isEmpty) return false;
    if (isEyeCareWireType(assessmentType)) return true;
    final t = assessmentType.toUpperCase();
    return neverReferredAssessmentTypes.contains(t) ||
        t == 'FP' ||
        t == 'PW_PROFILE';
  }

  /// Eye care `summary`. Spice EyeCareAssessmentSummaryFragment stamps the
  /// reporting organisation on every eye care assessment, and
  /// updateOtherAssessmentDetails defaults referralFacilityType to "-1"
  /// when no PHU was picked (eye care is never referred, so none ever is).
  static Map<String, dynamic> eyeCareSummary(String? organizationFhirId) => {
    if (organizationFhirId != null && organizationFhirId.isNotEmpty)
      'referredSite': organizationFhirId,
    'referralFacilityType': '-1',
  };

  /// Whether Step 3 stamps referral keys on a row. A row's own referral
  /// wins (NCD + ANC visit where only ANC refers: NCD gets no facility).
  /// When no row on the visit was saved as referred, the referral came
  /// from Step 3 alone (EPI overdue vaccines, IMCI), so the visit's flag
  /// applies and the facility the SK picked is kept.
  static bool summaryReferred({
    required bool rowReferred,
    required bool anyRowReferred,
    required bool visitReferred,
  }) =>
      anyRowReferred ? rowReferred : visitReferred;

  /// Spice `yyyy-MM-dd'T'HH:mm:ssZZZZZ` midnight UTC — same as
  /// [ChildhoodVisit.formatNextVisitDate] / [NcdStatus.referredSummary].
  static String formatNextVisitDate(DateTime date) =>
      ChildhoodVisit.formatNextVisitDate(date);

  /// Spice `AssessmentFamilyPlanningSummaryFragment` — no follow-up date row.
  static bool isFamilyPlanningWireType(String? tag) {
    if (tag == null || tag.isEmpty) return false;
    final n = tag.toUpperCase().replaceAll('_', '').replaceAll(' ', '');
    return n == 'FP' || n == 'FAMILYPLANNING';
  }

  /// Spice `AssessmentPregnantWomenRegistrationSummaryFragment` — no follow-up
  /// date row; `updatePregnantWomanAssessmentDetails()` does not stamp summary.
  static bool isPwProfileWireType(String? tag) {
    if (tag == null || tag.isEmpty) return false;
    final n = tag.toUpperCase().replaceAll('_', '').replaceAll(' ', '');
    return n == 'PWPROFILE' ||
        n == 'PW' ||
        n == 'PREGNANTWOMENPROFILE' ||
        n == 'PREGNANTWOMENREGISTRATION';
  }

  /// PW registration-only visit — no Step 3 follow-up date (Spice parity).
  static bool isPwRegistrationOnlyVisit({
    required Set<Programme> programmes,
    Programme primaryProgramme = Programme.unknown,
  }) {
    final effective = _effectiveProgrammes(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
    );
    return effective.length == 1 && effective.contains(Programme.pw);
  }

  static bool isEyeCareWireType(String? tag) {
    if (tag == null || tag.isEmpty) return false;
    final n = tag.toUpperCase().replaceAll('_', '').replaceAll(' ', '');
    return n == 'EYECARE' || n == 'EYE';
  }

  static bool isCataractWireType(String? tag) {
    if (tag == null || tag.isEmpty) return false;
    final n = tag.toUpperCase().replaceAll('_', '').replaceAll(' ', '');
    return n == 'CATARACT';
  }

  /// Spice `BDEyeCareAssessmentSummaryFragment` — never stamps nextVisitDate.
  static bool isEyeCareOnlyVisit({
    required Set<Programme> programmes,
    Programme primaryProgramme = Programme.unknown,
    Iterable<String>? assessmentTypes,
  }) {
    if (_isEyeCareOnlyFromAssessments(assessmentTypes)) return true;
    final effective = _effectiveProgrammes(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
    );
    return effective.length == 1 && effective.contains(Programme.eyeCare);
  }

  static bool _isEyeCareOnlyFromAssessments(Iterable<String>? types) {
    if (types == null) return false;
    final normalized = types
        .map((t) => t.trim().toUpperCase())
        .where((t) => t.isNotEmpty)
        .toSet();
    return normalized.length == 1 && normalized.contains('EYE_CARE');
  }

  /// Communicable Diseases alone on the visit: Spice's summary has no
  /// follow-up date (only the referral facility), so none is scheduled.
  static bool isOtherServicesOnlyVisit({
    required Set<Programme> programmes,
    Programme primaryProgramme = Programme.unknown,
    Iterable<String>? assessmentTypes,
  }) {
    final types = assessmentTypes
        ?.map((t) => t.trim().toUpperCase())
        .where((t) => t.isNotEmpty)
        .toSet();
    if (types != null &&
        types.length == 1 &&
        types.single == 'OTHER_SERVICES') {
      return true;
    }
    final effective = _effectiveProgrammes(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
    );
    return effective.length == 1 &&
        effective.contains(Programme.otherServices);
  }

  /// Cataract-only visit (no combined NCD/ANC/etc. on this encounter).
  static bool isCataractOnlyVisit({
    required Set<Programme> programmes,
    Programme primaryProgramme = Programme.unknown,
  }) {
    final effective = _effectiveProgrammes(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
    );
    return effective.length == 1 && effective.contains(Programme.cataract);
  }

  /// Spice `AssessmentPregnancyOutcomeSummaryFragment` — no next follow-up row.
  static bool isPregnancyOutcomeWireType(String? tag) {
    if (tag == null || tag.isEmpty) return false;
    final n = tag.toUpperCase().replaceAll('_', '').replaceAll(' ', '');
    return n == 'PREGNANCYOUTCOME';
  }

  /// RMNCH mother PNC assessment (combined PO+PNC or standalone PNC visit).
  static bool isPncMotherWireType(String? tag) {
    if (tag == null || tag.isEmpty) return false;
    final n = tag.toUpperCase().replaceAll('_', '').replaceAll(' ', '');
    return n == 'PNCMOTHER' || n == 'PNC';
  }

  static bool isNcdWireType(String? tag) {
    if (tag == null || tag.isEmpty) return false;
    return tag.toUpperCase().replaceAll('_', '').replaceAll(' ', '') == 'NCD';
  }

  /// Spice BD NCD summary (NCDAssessmentSummaryFragment.initView and
  /// AssessmentViewModel.calculateOtherDetails): a referred NCD visit is
  /// dated today + 5 days, with no date picker.
  static DateTime ncdReferredNextVisitDate([DateTime? now]) {
    final n = now ?? DateTime.now();
    // Calendar days, not 120 hours: correct across a daylight-saving change.
    return DateTime(n.year, n.month, n.day + 5);
  }

  /// Assessment types whose Spice summary never dates the next visit, plus
  /// NCD itself and cataract (which carries NCD answers).
  static const _undatedOrNcdTypes = {
    'NCD',
    'CATARACT',
    'PWPROFILE',
    'FAMILYPLANNING',
    'FP',
    'EYECARE',
    'PREGNANCYOUTCOME',
    // Communicable Diseases: its summary has no date (LEAP-312), so it
    // doesn't stop ANC's +28 or an unreferred NCD's "no date".
    'OTHERSERVICES',
  };

  static bool _hasOtherDatedProgramme(Iterable<String>? assessmentTypes) =>
      normalizedAssessmentTypes(assessmentTypes)
          .any((t) => !_undatedOrNcdTypes.contains(t));

  static bool isAncWireType(String? tag) {
    if (tag == null || tag.isEmpty) return false;
    return tag.toUpperCase().replaceAll('_', '').replaceAll(' ', '') == 'ANC';
  }

  /// Spice AssessmentRMNCHSummaryFragment.bindAncSummary: today + 28 days,
  /// whatever the gestation, visit number, risk or referral.
  static DateTime ancNextVisitDate([DateTime? now]) {
    final n = now ?? DateTime.now();
    // Calendar days, not 672 hours: correct across a daylight-saving change.
    return DateTime(n.year, n.month, n.day + 28);
  }

  static bool includesAncAssessment({Iterable<String>? assessmentTypes}) =>
      normalizedAssessmentTypes(assessmentTypes).contains('ANC');

  /// No dated programme on the visit but ANC (NCD counts as undated here:
  /// its +5 is handled on its own).
  static bool _isAncOnlyDated(Iterable<String>? assessmentTypes) =>
      normalizedAssessmentTypes(assessmentTypes)
          .every((t) => t == 'ANC' || _undatedOrNcdTypes.contains(t));

  static const _childTypes = {'CHILDHOODVISIT', 'CHILDIMMUNIZATION'};

  /// Types that never date a visit, so they can ride with a child visit.
  static const _undatedTypes = {
    'PWPROFILE',
    'FAMILYPLANNING',
    'FP',
    'EYECARE',
    'PREGNANCYOUTCOME',
    'OTHERSERVICES',
  };

  /// A child health or vaccination visit with no other dated programme. In
  /// Spice both are the ChildHood Visit menu, whose summary hides the date:
  /// the next visit is the age-band date from birth (or none), never the
  /// SK's or NABA's. Beside PNC, ANC, NCD, etc. the visit keeps their date,
  /// and the child's own summary keeps its age-band stamp from submit.
  static bool isChildOnlyVisit({Iterable<String>? assessmentTypes}) {
    final types = normalizedAssessmentTypes(assessmentTypes);
    return types.any(_childTypes.contains) &&
        types.every(
          (t) => _childTypes.contains(t) || _undatedTypes.contains(t),
        );
  }

  /// Spice `RMNCH.calculateNextChildHoodVisitDate` from [dob]: null when
  /// there is no birth date, the child is past the last band, or the band
  /// date is not after today.
  static DateTime? childNextVisitDate(DateTime? dob, [DateTime? now]) {
    if (dob == null) return null;
    final n = now ?? DateTime.now();
    final months = ChildhoodVisit.ageInMonths(dob, n);
    if (months > ChildhoodVisit.maxVisitMonth) return null;
    final next =
        ChildhoodVisit.nextVisitDate(ageInMonths: months, birthDate: dob);
    if (next == null) return null;
    final day = DateTime(next.year, next.month, next.day);
    return day.isAfter(DateTime(n.year, n.month, n.day)) ? day : null;
  }

  /// An NCD visit with no other dated programme. Spice's NCD summary dates
  /// only a referred visit, so a cleared one has no next visit date.
  static bool isNcdOnlyVisit({Iterable<String>? assessmentTypes}) {
    final types = normalizedAssessmentTypes(assessmentTypes);
    return types.contains('NCD') && !_hasOtherDatedProgramme(types);
  }

  static Set<String> normalizedAssessmentTypes(Iterable<String>? types) {
    if (types == null) return {};
    return types
        .map((t) => t.trim().toUpperCase().replaceAll('_', '').replaceAll(' ', ''))
        .where((t) => t.isNotEmpty)
        .toSet();
  }

  static bool includesPregnancyOutcomeAssessment({
    Iterable<String>? assessmentTypes,
  }) {
    return normalizedAssessmentTypes(assessmentTypes)
        .contains('PREGNANCYOUTCOME');
  }

  static bool includesPncMotherAssessment({
    Iterable<String>? assessmentTypes,
  }) {
    final types = normalizedAssessmentTypes(assessmentTypes);
    return types.contains('PNCMOTHER') || types.contains('PNC');
  }

  /// PO saved without a [PNC_MOTHER] assessment on this encounter — Spice
  /// pregnancy-outcome summary has no follow-up date picker.
  static bool isPregnancyOutcomeOnlyVisit({
    Iterable<String>? assessmentTypes,
  }) {
    if (!includesPregnancyOutcomeAssessment(assessmentTypes: assessmentTypes)) {
      return false;
    }
    return !includesPncMotherAssessment(assessmentTypes: assessmentTypes);
  }

  /// Whether Step 3 should schedule local follow-up / stamp next_due_at.
  ///
  /// Eye care: never (Spice only stamps `referredSite` at submit).
  /// Cataract: only when referred (+5 day wire stamp); not when cleared.
  static bool shouldScheduleStep3FollowUp({
    required Set<Programme> programmes,
    Programme primaryProgramme = Programme.unknown,
    required bool isReferred,
    Iterable<String>? assessmentTypes,
  }) {
    if (isPwRegistrationOnlyVisit(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
    )) {
      return false;
    }
    if (isEyeCareOnlyVisit(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
      assessmentTypes: assessmentTypes,
    )) {
      return false;
    }
    if (isCataractOnlyVisit(
          programmes: programmes,
          primaryProgramme: primaryProgramme,
        ) &&
        !isReferred) {
      return false;
    }
    if (isPregnancyOutcomeOnlyVisit(assessmentTypes: assessmentTypes)) {
      return false;
    }
    if (isOtherServicesOnlyVisit(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
      assessmentTypes: assessmentTypes,
    )) {
      return false;
    }
    // Spice's NCD summary has no date unless the visit is referred.
    if (isNcdOnlyVisit(assessmentTypes: assessmentTypes) && !isReferred) {
      return false;
    }
    return true;
  }

  /// Resolves the Step 3 follow-up date after programme-aware Spice rules.
  static DateTime? resolveStep3FollowUpDate({
    required Set<Programme> programmes,
    Programme primaryProgramme = Programme.unknown,
    required bool isReferred,
    DateTime? skSelected,
    DateTime? firstTimelineDate,
    DateTime? programmeDefault,
    Iterable<String>? assessmentTypes,
    bool ncdReferred = false,
    DateTime? childNextVisit,
  }) {
    if (!shouldScheduleStep3FollowUp(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
      isReferred: isReferred,
      assessmentTypes: assessmentTypes,
    )) {
      return null;
    }
    // Child health / vaccination: the age-band date or none. Spice hides
    // the date on this summary, so neither the SK nor NABA can change it.
    if (isChildOnlyVisit(assessmentTypes: assessmentTypes)) {
      return childNextVisit;
    }
    if (skSelected != null) return skSelected;
    // The visit sends one date for every row, soonest first.
    var date = firstTimelineDate;
    // PNC mother: Spice's +3 when no row is dated.
    if (date == null &&
        includesPncMotherAssessment(assessmentTypes: assessmentTypes)) {
      date = pncMotherNextVisitDate();
    }
    // ANC (without PNC on the visit): Spice's +28 when no row is dated.
    if (date == null &&
        includesAncAssessment(assessmentTypes: assessmentTypes) &&
        !includesPncMotherAssessment(assessmentTypes: assessmentTypes)) {
      date = ancNextVisitDate();
    }
    // Referred NCD: Spice's +5 is always a candidate. A sooner date from
    // another programme is kept, but a later one (or an NCD row NABA left
    // out) never pushes the referred NCD past +5.
    if (ncdReferred) {
      final ncd = ncdReferredNextVisitDate();
      if (date == null || ncd.isBefore(date)) date = ncd;
    }
    return date ?? programmeDefault;
  }

  /// Types whose Spice summary never dates the next visit, plus PNC
  /// itself, the pregnancy outcome riding with it, and ANC (its rows are
  /// dropped on a PNC visit). Normalised: no underscores.
  static const _undatedOrPncTypes = {
    'PNC',
    'PNCMOTHER',
    'PREGNANCYOUTCOME',
    'PWPROFILE',
    'FAMILYPLANNING',
    'FP',
    'EYECARE',
    'ANC',
  };

  static bool _hasOtherDatedThanPnc(Iterable<String>? assessmentTypes) =>
      normalizedAssessmentTypes(assessmentTypes)
          .any((t) => !_undatedOrPncTypes.contains(t));

  /// Spice AssessmentRMNCHSummaryFragment.bindPNCSummary: today + 3 days.
  ///
  /// Spice means to band by days since delivery (3 / 7 / 14 / 42 days),
  /// but reads `daysSinceDelivery` from `maternalHealthAssessment`, where it
  /// never is (it lives on `pncMother`). The day count is therefore always
  /// 0, and every PNC mother visit is dated today + 3. Matched here so both
  /// apps send the same date; the SK can still pick another date.
  static DateTime pncMotherNextVisitDate([DateTime? now]) {
    final n = now ?? DateTime.now();
    // Calendar days, not 72 hours: correct across a daylight-saving change.
    return DateTime(n.year, n.month, n.day + 3);
  }

  static Set<Programme> _effectiveProgrammes({
    required Set<Programme> programmes,
    Programme primaryProgramme = Programme.unknown,
  }) {
    if (programmes.isNotEmpty) return programmes;
    if (primaryProgramme != Programme.unknown) return {primaryProgramme};
    return programmes;
  }

  /// Step 3 timeline rows — drop programmes Spice never dates on summary.
  ///
  /// When [programmes] / [primaryProgramme] indicate a visit that never gets a
  /// summary follow-up date (eye-care-only, PW-only, non-referred cataract),
  /// returns an empty list even if NABA sent generic untagged rows.
  static List<NabaFollowUpItem> followUpItemsForSummary(
    List<NabaFollowUpItem> items, {
    Set<Programme> programmes = const {},
    Programme primaryProgramme = Programme.unknown,
    bool isReferred = false,
    Iterable<String>? assessmentTypes,
    bool ncdReferred = false,
    DateTime? childNextVisit,
  }) {
    if (!shouldScheduleStep3FollowUp(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
      isReferred: isReferred,
      assessmentTypes: assessmentTypes,
    )) {
      return const [];
    }
    // Child health / vaccination: one row with the age-band date, or none
    // past the last band — NABA's "in 1 day" never becomes the next visit.
    if (isChildOnlyVisit(assessmentTypes: assessmentTypes)) {
      if (childNextVisit == null) return const [];
      final first = items.isEmpty ? null : items.first;
      return [
        NabaFollowUpItem(
          activity: first?.activity ?? '',
          timeline: '',
          programme: 'CHILDHOOD_VISIT',
          resolvedDate: childNextVisit,
        ),
      ];
    }
    var filtered = items
        .where(
          (i) =>
              !isFamilyPlanningWireType(i.programme) &&
              !isPwProfileWireType(i.programme) &&
              !isEyeCareWireType(i.programme) &&
              !isCataractWireType(i.programme) &&
              (i.programme ?? '').trim().toUpperCase() != 'OTHER_SERVICES',
        )
        .toList();
    // PO+PNC: PNC summary dates the next visit — drop ANC rows while the
    // patient may still be ANC-enrolled until postpartum projection lands.
    // PNC rows show Spice's PNC date, so the date the SK sees is the one
    // sent. Untagged rows too, but only when no other dated programme is on
    // the visit: there they may be that programme's advice (e.g. a child
    // visit's), which must keep its own date.
    if (includesPncMotherAssessment(assessmentTypes: assessmentTypes)) {
      final pncDate = pncMotherNextVisitDate();
      final pncOnly = !_hasOtherDatedThanPnc(assessmentTypes);
      filtered = [
        for (final i in filtered)
          if (!isAncWireType(i.programme))
            (pncOnly && (i.programme ?? '').trim().isEmpty) ||
                    isPncMotherWireType(i.programme)
                ? NabaFollowUpItem(
                    activity: i.activity,
                    timeline: i.timeline,
                    programme: i.programme,
                    resolvedDate: pncDate,
                  )
                : i,
      ];
    }
    // ANC (no PNC on the visit, which drops ANC rows above): ANC rows show
    // Spice's +28 instead of NABA's "1 week", so the date the SK sees is
    // the one sent. Untagged rows too, but only when ANC is the only dated
    // programme on the visit: there they may be another programme's advice.
    if (includesAncAssessment(assessmentTypes: assessmentTypes) &&
        !includesPncMotherAssessment(assessmentTypes: assessmentTypes)) {
      final ancDate = ancNextVisitDate();
      final ancOnly = _isAncOnlyDated(assessmentTypes);
      filtered = [
        for (final i in filtered)
          isAncWireType(i.programme) ||
                  (ancOnly && (i.programme ?? '').trim().isEmpty)
              ? NabaFollowUpItem(
                  activity: i.activity,
                  timeline: i.timeline,
                  programme: i.programme,
                  resolvedDate: ancDate,
                )
              : i,
      ];
    }
    // NCD not referred: Spice's NCD summary has no date, so NCD rows go.
    // Untagged rows too when no other dated programme is on the visit.
    if (!ncdReferred &&
        normalizedAssessmentTypes(assessmentTypes).contains('NCD')) {
      final ncdOnly = !_hasOtherDatedProgramme(assessmentTypes);
      filtered = [
        for (final i in filtered)
          if (!isNcdWireType(i.programme) &&
              !(ncdOnly && (i.programme ?? '').trim().isEmpty))
            i,
      ];
    }
    // NCD itself referred (not just another programme on the visit): NCD
    // rows show Spice's +5 days instead of NABA's "2 weeks" / "7 days", so
    // the date the SK sees is the one sent. Untagged rows too, but only when
    // no other dated programme is on the visit: there they may be that
    // programme's advice (e.g. IMCI "2 days"), which must keep its date.
    if (ncdReferred) {
      final ncdDate = ncdReferredNextVisitDate();
      final ncdOnly = !_hasOtherDatedProgramme(assessmentTypes);
      filtered = [
        for (final i in filtered)
          isNcdWireType(i.programme) ||
                  (ncdOnly && (i.programme ?? '').trim().isEmpty)
              ? NabaFollowUpItem(
                  activity: i.activity,
                  timeline: i.timeline,
                  programme: i.programme,
                  resolvedDate: ncdDate,
                )
              : i,
      ];
    }
    return filtered;
  }

  /// Rule-based fallback must not invent a generic follow-up on visits Spice
  /// never dates on summary (FP/PW/Eye) or where a programme default applies
  /// (referred Cataract → +5 days, not a generic 4-week row).
  static bool shouldAddGenericFollowUpFallback({
    required Set<Programme> programmes,
    Programme primaryProgramme = Programme.unknown,
    Iterable<String>? assessmentTypes,
  }) {
    if (isPregnancyOutcomeOnlyVisit(assessmentTypes: assessmentTypes)) {
      return false;
    }
    if (isPwRegistrationOnlyVisit(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
    )) {
      return false;
    }
    if (isEyeCareOnlyVisit(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
    )) {
      return false;
    }
    if (isCataractOnlyVisit(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
    )) {
      return false;
    }
    final effective = _effectiveProgrammes(
      programmes: programmes,
      primaryProgramme: primaryProgramme,
    );
    if (effective.length == 1 &&
        effective.contains(Programme.familyPlanning)) {
      return false;
    }
    return true;
  }

  /// Per-assessment-type patch for keys that belong in wire `summary`.
  ///
  /// Returns an empty map when this type gets nothing from Step 3 (e.g. TB has
  /// no nextVisitDate on Spice's TB summary; Eye Care's `referredSite` is
  /// already stamped at form submit).
  static Map<String, dynamic> patchFor({
    required String assessmentType,
    DateTime? nextVisitDate,
    required bool isReferred,
    String? referralFacilityType,
    String? referredSiteId,
    String? otherServicesFacilityType,
  }) {
    final type = assessmentType.toUpperCase();
    final patch = <String, dynamic>{};

    // Communicable Diseases: Spice updateOtherServicesAssessmentDetails —
    // only the facility the SK picked from this service's own options, no
    // nextVisitDate or referredSiteId. The visit-wide facility (RMNCH / NCD)
    // never applies here.
    if (type == 'OTHER_SERVICES') {
      final picked = otherServicesFacilityType?.trim();
      if (isReferred && picked != null && picked.isNotEmpty) {
        patch['referralFacilityType'] = picked;
      }
      return patch;
    }

    final stampNextVisit = switch (type) {
      // Spice AssessmentRMNCHSummaryFragment — always stamps nextVisitDate.
      'ANC' || 'PNC' || 'PNC_MOTHER' || 'PNC_NEONATE' || 'PNC_CHILD' => true,
      // Spice BD NCD / Cataract summary — only when referred.
      'NCD' || 'CATARACT' => isReferred,
      // Spice ICCM / Other Symptoms — date picker / OnTreatment auto.
      'ICCM' || 'IMCI' || 'OTHER' || 'OTHER_SYMPTOMS' || 'OTHERSYMPTOMS' =>
        true,
      // Childhood age-band date is stamped at form submit and is final
      // (Spice hides the date on this summary): Step 3 never replaces it.
      'CHILDHOOD_VISIT' => false,
      // Spice TB / Eye summary: no nextVisitDate on summary (Eye has referredSite
      // from form submit; TB only referral site).
      'TB' || 'EYE_CARE' || 'CHILD_IMMUNIZATION' => false,
      'PWPROFILE' || 'PREGNANCY_OUTCOME' || 'PREGNANCYOUTCOME' || 'FP' ||
      'FAMILY_PLANNING' =>
        false,
      _ => nextVisitDate != null,
    };

    // Spice's eye care summary has no nextVisitDate, in any spelling (the
    // switch above only names EYE_CARE).
    if (stampNextVisit && nextVisitDate != null && !isEyeCareWireType(type)) {
      patch['nextVisitDate'] = formatNextVisitDate(nextVisitDate);
    }

    // Childhood: Spice's summary screen hides the PHU picker for a child
    // (AssessmentRMNCHSummaryFragment.bindChildHoodSummary), so no Step 3
    // facility is added: the referred default-facility id stamped at submit
    // (ChildhoodVisit.summary) is all Spice sends.
    if (type == 'CHILDHOOD_VISIT' || type == 'CHILD_MENU') {
      return patch;
    }

    // Spice AssessmentViewModel.updateOtherAssessmentDetails (RMNCH PNC
    // summary): the picked facility goes out as `referralFacilityType`,
    // `"-1"` when none was picked, and `referredSiteId` is removed.
    if (type == 'PNC_MOTHER' || type == 'PNC') {
      final picked = isReferred ? referralFacilityType?.trim() : null;
      patch['referralFacilityType'] =
          picked == null || picked.isEmpty ? '-1' : picked;
      return patch;
    }

    // Referral facility keys — Spice RMNCH / NCD / TB summary spinners.
    // Eye's `referredSite` and "-1" facility type stay from form submit.
    // PW, FP and eye care are never referred (Spice has no referral for
    // them), even when another programme on the visit refers.
    if (isReferred && !isNeverReferred(type)) {
      if (referralFacilityType != null && referralFacilityType.isNotEmpty) {
        patch['referralFacilityType'] = referralFacilityType;
      }
      // Only Spice's NCD and cataract summaries keep referredSiteId (they
      // set referralFacilityType first). The RMNCH summaries fold the site
      // into referralFacilityType and drop it, so ANC, TB, etc. on the same
      // visit as a referred NCD must not get the NCD spinner's site.
      if (referredSiteId != null &&
          referredSiteId.isNotEmpty &&
          (type == 'NCD' || type == 'CATARACT')) {
        patch['referredSiteId'] = referredSiteId;
      }
    }

    return patch;
  }
}
