import '../../../core/time/calendar_day.dart';
import 'canonical_visit_data.dart';
import 'childhood_visit.dart';
import 'form_config.dart';

/// Section-group tag attached to each [FormSection] in the result of
/// [UnifiedSectionRules.activeSections].  Consumers use this to render
/// group-divider rows (Vitals / Enrolled Programmes / Recommended Programmes).
enum SectionGroup { vitals, enrolled, recommended }

/// A [FormSection] annotated with its [SectionGroup].
class AnnotatedFormSection {
  const AnnotatedFormSection({required this.section, required this.group});

  final FormSection section;
  final SectionGroup group;
}

/// Pure-Dart rules engine: given active formTypes + current field values,
/// returns the ordered, deduplicated list of [AnnotatedFormSection]s to render.
///
/// ## Ordering contract
///
/// 1. **Vitals** — sections whose [FormSection.sectionId] is in
///    [_vitalsSectionIds] are collected first, across all active form types.
///    Their field IDs are claimed before any other pass so they never appear
///    duplicated in programme sections.
/// 2. **Enrolled programme sections** — sections from form types listed in
///    [enrolledFormTypes] are collected next, deduplicating against vitals.
/// 3. **Recommended programme sections** — sections from the remaining
///    (pathway-recommended) form types are collected last.
///
/// ## Dedup rule
///
/// A fieldId is claimed the first time a section that owns it is added to the
/// result. All later sections that reference the same fieldId have it stripped.
/// A section left with no remaining fieldRefs is omitted entirely.
///
/// ## Conditional visibility rules
///
/// - `birthPreparedness`: `anc` active (no GA threshold).
///   [gestationalWeeks] (from PatientContext at launch) takes precedence over
///   the in-form `gestationalAge` field the SK may not have filled yet.
/// - `pregnancyOutcome`: shown on delivery visits; ordered before PNC sections.
/// - `pncChild` / `pncNeonatal`: only when `isChildAlive` == `'yes'`.
/// - NCD `bpReadings`: only when NCD active and ANC is NOT active.
abstract final class UnifiedSectionRules {
  UnifiedSectionRules._();

  /// Programmes that share height/weight/BP/BG when two or more appear on one
  /// visit. A synthetic [commonVitals] section is injected at the top instead
  /// of rendering those fields under each programme header.
  static const Set<String> _vitalsSharingFormTypes = {
    'anc',
    'ncd',
    'pncMother',
    'cataract',
  };

  /// Flat BP field ids (ANC/PNC pair card and commonVitals layout).
  static const Set<String> _sharedBpFlatFieldIds = {
    'systolic',
    'diastolic',
    'pulse',
    'bloodPressure',
    'bpLogDetails',
  };

  /// Semantic field equivalence groups (cross-programme).
  ///
  /// When any field in a group is claimed, the entire group is pre-claimed so
  /// that two programmes that represent the same measurement with different
  /// field IDs do not both render a capture widget.
  ///
  /// Cross-programme dedup for supplements and pulse. Shared vitals (height,
  /// weight, BMI, BP, BG) are handled by [_buildCombinedCommonVitalsSection]
  /// on combined visits instead of these groups.
  static const List<Set<String>> _semanticFieldGroups = [
    // Height / weight / BMI are intentionally NOT cross-claimed: Android NCD
    // shows its own Biometric card even when ANC/PNC also capture them.
    {'pulse'},
    // ── Folic acid supplements ───────────────────────────────────────────────
    // TextLabel `folicAcidTablets` is intentionally excluded — claiming it with
    // the numeric consumed field strips the input from the section.
    {'folicAcidProvided'},
    // ── IFA / iron supplements ──────────────────────────────────────────────
    // TextLabels (`ifaTablets` / `calciumTablets`) are section headings only;
    // do not group them with capture fields or PNC "Total Consumed" is dropped
    // when the heading is claimed first in maternalHealthAssessment.
    {'ifaTotalConsumed', 'ifaTabletsConsumed'},
    {'ifaProvided', 'ifaTabletsProvided'},
    // ── Calcium supplements ─────────────────────────────────────────────────
    {'calciumTotalConsumed', 'calciumTabletsConsumed'},
    {'calciumProvided', 'calciumTabletsProvided'},
  ];

  /// BG aliases — claimed only within a single formType so ANC lab + NCD
  /// glucoseLog can each show BloodGlucoseEntry, while the bare `glucose`
  /// field is still suppressed next to `glucoseType` inside NCD.
  static const Set<String> _bloodGlucoseFieldIds = {
    'glucoseType',
    'glucose',
    'bloodSugar',
    'ancBloodGlucose',
    'fastingBloodSugar',
    'randomBloodSugar',
  };

  /// The only BG ids that collapse into each other: the BloodGlucoseEntry
  /// widget (`glucoseType`) renders the type toggle and its numeric value
  /// together, so the bare `glucose` EditText must not render beside it.
  ///
  /// PNC's `bloodSugar` selector instead *reveals* `fastingBloodSugar` /
  /// `randomBloodSugar`. Collapsing the whole alias set dropped those two
  /// targets from the section, leaving nothing to type into once the SK
  /// picked Fasting or Random.
  static const Set<String> _bloodGlucoseEntryFieldIds = {
    'glucoseType',
    'glucose',
  };

  /// Biometrics shared by id across programmes — claimed only within a
  /// formType so NCD keeps Height/Weight/BMI even when ANC also has Weight.
  static const Set<String> _biometricFieldIds = {'height', 'weight', 'bmi'};

  /// Returns a human-readable description of which semantic groups had members
  /// present in [activeFieldIds].  Used by the debug log at form-open time.
  static List<String> mergedGroupDescriptions(Set<String> activeFieldIds) {
    const groupLabels = <Set<String>, String>{
      {'ifaTotalConsumed', 'ifaTabletsConsumed'}: 'IFA consumed',
      {'ifaProvided', 'ifaTabletsProvided'}: 'IFA provided',
      {'calciumTotalConsumed', 'calciumTabletsConsumed'}: 'Calcium consumed',
      {'calciumProvided', 'calciumTabletsProvided'}: 'Calcium provided',
    };
    final merged = <String>[];
    for (final entry in groupLabels.entries) {
      final presentCount = entry.key.where(activeFieldIds.contains).length;
      if (presentCount > 1) {
        merged.add(entry.value);
      }
    }
    return merged;
  }

  /// Claim [fieldId] in [claimed] and also pre-claim every field in the same
  /// semantic equivalence group (if any).
  static void _claimField(String fieldId, Set<String> claimed) {
    claimed.add(fieldId);
    for (final group in _semanticFieldGroups) {
      if (group.contains(fieldId)) {
        claimed.addAll(group);
        return;
      }
    }
  }

  static bool _isCombinedVitalsVisit(List<String> activeFormTypes) {
    final count = activeFormTypes
        .where(_vitalsSharingFormTypes.contains)
        .length;
    return count >= 2;
  }

  /// Pre-claim a shared vital and its cross-programme aliases.
  static void _claimSharedVitalGlobally(String fieldId, Set<String> claimed) {
    if (_biometricFieldIds.contains(fieldId)) {
      claimed.addAll(_biometricFieldIds);
      return;
    }
    if (_bloodGlucoseFieldIds.contains(fieldId)) {
      claimed.addAll(_bloodGlucoseFieldIds);
      return;
    }
    if (_sharedBpFlatFieldIds.contains(fieldId)) {
      claimed.addAll(_sharedBpFlatFieldIds);
      return;
    }
    claimed.add(fieldId);
  }

  static FieldRef? _resolveFieldRef(
    FormConfig config, {
    required String fieldId,
    String? preferFormType,
    String? preferSectionId,
  }) {
    if (preferFormType != null) {
      for (final section in config.forms[preferFormType] ?? []) {
        if (preferSectionId != null && section.sectionId != preferSectionId) {
          continue;
        }
        for (final ref in section.fieldRefs) {
          if (ref.id == fieldId) return ref;
        }
      }
    }
    for (final sections in config.forms.values) {
      for (final section in sections) {
        for (final ref in section.fieldRefs) {
          if (ref.id == fieldId) return ref;
        }
      }
    }
    return null;
  }

  /// Shared vitals block for multi-programme visits (ANC+NCD, NCD+PNC, etc.).
  static AnnotatedFormSection? _buildCombinedCommonVitalsSection({
    required FormConfig config,
    required List<String> activeFormTypes,
    required Set<String> claimedFieldIds,
  }) {
    if (!_isCombinedVitalsVisit(activeFormTypes)) return null;

    final refs = <FieldRef>[];

    for (final id in ['height', 'weight', 'bmi']) {
      final ref = _resolveFieldRef(
        config,
        fieldId: id,
        preferFormType: 'commonVitals',
      );
      if (ref != null && !refs.any((r) => r.id == id)) {
        refs.add(ref);
      }
    }
    if (refs.any((r) => _biometricFieldIds.contains(r.id))) {
      _claimSharedVitalGlobally('height', claimedFieldIds);
    }

    void addField(
      String fieldId, {
      String? preferFormType,
      String? preferSectionId,
    }) {
      if (refs.any((r) => r.id == fieldId)) return;
      final ref = _resolveFieldRef(
        config,
        fieldId: fieldId,
        preferFormType: preferFormType,
        preferSectionId: preferSectionId,
      );
      if (ref == null) return;
      refs.add(ref);
      _claimSharedVitalGlobally(fieldId, claimedFieldIds);
    }

    final hasNcd = activeFormTypes.contains('ncd');
    if (hasNcd) {
      addField('bpLogDetails', preferFormType: 'ncd', preferSectionId: 'bpLog');
    } else {
      for (final id in ['bloodPressure', 'systolic', 'diastolic']) {
        addField(id, preferFormType: 'commonVitals');
      }
      if (activeFormTypes.contains('anc')) {
        addField(
          'pulse',
          preferFormType: 'anc',
          preferSectionId: 'ancSpecificVitals',
        );
      } else if (activeFormTypes.contains('pncMother')) {
        addField(
          'pulse',
          preferFormType: 'pncMother',
          preferSectionId: 'maternalHealthAssessment',
        );
      }
    }

    final hasAncOrPnc =
        activeFormTypes.contains('anc') ||
        activeFormTypes.contains('pncMother');
    if (hasNcd && hasAncOrPnc) {
      addField(
        'glucoseType',
        preferFormType: 'ncd',
        preferSectionId: 'glucoseLog',
      );
    }

    if (refs.isEmpty) return null;

    FormSection? template;
    for (final s in config.forms['commonVitals'] ?? const <FormSection>[]) {
      if (s.sectionId == 'commonVitals') {
        template = s;
        break;
      }
    }

    return AnnotatedFormSection(
      section: FormSection(
        sectionId: 'commonVitals',
        title: template?.title ?? 'Vitals',
        formType: 'commonVitals',
        fieldRefs: refs,
      ),
      group: SectionGroup.vitals,
    );
  }

  /// Within one formType: claim BG field + aliases so BloodGlucoseEntry and
  /// bare `glucose` never both render in the same programme section.
  static void _claimBloodGlucoseLocal(
    String fieldId,
    Set<String> localClaimed,
  ) {
    if (!_bloodGlucoseEntryFieldIds.contains(fieldId)) {
      localClaimed.add(fieldId);
      return;
    }
    localClaimed.addAll(_bloodGlucoseEntryFieldIds);
  }

  /// Spice `BDNCDAssessmentFragment.handleDateOfBirth` — Eye Care card in
  /// NCD is hidden when the member is under 35 years.
  static const int ncdEyeCareMinAgeYears = 35;

  /// Returns ordered, deduplicated [AnnotatedFormSection]s for rendering.
  ///
  /// [enrolledFormTypes] — the expanded formType keys (from `_toFormTypes()`)
  /// of programmes the patient is already enrolled in.  These sections are
  /// rendered between Vitals and the pathway-recommended sections.
  ///
  /// [ageInMonths] — member age for NCD Eye Care gate (Spice parity: hide
  /// when under [ncdEyeCareMinAgeYears]). Null leaves the section visible.
  static List<AnnotatedFormSection> activeSections({
    required FormConfig config,
    required List<String> activeFormTypes,
    required CanonicalVisitData currentData,
    int? gestationalWeeks,
    List<String> enrolledFormTypes = const [],
    int? ageInMonths,
  }) {
    final renderFormTypes = FieldVisibilityRules.effectiveActiveFormTypes(
      activeFormTypes: activeFormTypes,
      data: currentData,
    );
    final claimedFieldIds = <String>{};
    final vitalsSections = <AnnotatedFormSection>[];
    final enrolledSections = <AnnotatedFormSection>[];
    final recommendedSections = <AnnotatedFormSection>[];
    final combinedVitals = _isCombinedVitalsVisit(renderFormTypes);

    // ── Pass 1: shared common vitals (combined visits only) ────────────────
    final commonVitals = _buildCombinedCommonVitalsSection(
      config: config,
      activeFormTypes: renderFormTypes,
      claimedFieldIds: claimedFieldIds,
    );
    if (commonVitals != null) {
      vitalsSections.add(commonVitals);
    }

    // ── Pass 2: programme sections ──────────────────────────────────────────
    //
    // Delivery visit (pregnancyOutcome active): outcome sections come FIRST
    // (Android: document birth before mother/child PNC), then enrolled PNC,
    // then any other recommended forms. Routine visits keep enrolled →
    // recommended order.
    final hasPregnancyOutcome = renderFormTypes.contains('pregnancyOutcome');

    void collectFormType(
      String formType,
      SectionGroup sectionGroup,
      List<AnnotatedFormSection> sink,
    ) {
      // Per-programme claim set so BG (same field ids) can reappear under
      // ANC and NCD, while still collapsing aliases inside one programme.
      final localClaimed = <String>{};
      for (final section in config.forms[formType] ?? []) {
        if (!_isSectionVisible(
          section: section,
          activeFormTypes: renderFormTypes,
          enrolledFormTypes: enrolledFormTypes,
          currentData: currentData,
          gestationalWeeks: gestationalWeeks,
          ageInMonths: ageInMonths,
        )) {
          continue;
        }

        // Claim while filtering so glucoseType collapses bare `glucose`
        // in the same section before it is kept in [remaining]. On combined
        // vitals visits shared measurements were pre-claimed in pass 1.
        final remaining = <FieldRef>[];
        for (final r in section.fieldRefs) {
          if (localClaimed.contains(r.id)) continue;
          final perFormType =
              !combinedVitals &&
              (_bloodGlucoseFieldIds.contains(r.id) ||
                  _biometricFieldIds.contains(r.id));
          if (!perFormType && claimedFieldIds.contains(r.id)) {
            continue;
          }
          remaining.add(r);
          if (_bloodGlucoseFieldIds.contains(r.id)) {
            _claimBloodGlucoseLocal(r.id, localClaimed);
          } else if (_biometricFieldIds.contains(r.id)) {
            localClaimed.add(r.id);
          } else {
            _claimField(r.id, localClaimed);
            _claimField(r.id, claimedFieldIds);
          }
        }
        if (remaining.isEmpty) continue;

        sink.add(
          AnnotatedFormSection(
            section: remaining.length == section.fieldRefs.length
                ? section
                : FormSection(
                    sectionId: section.sectionId,
                    title: section.title,
                    formType: section.formType,
                    fieldRefs: remaining,
                  ),
            group: sectionGroup,
          ),
        );
      }
    }

    final outcomeFirstSections = <AnnotatedFormSection>[];
    if (hasPregnancyOutcome) {
      collectFormType(
        'pregnancyOutcome',
        SectionGroup.recommended,
        outcomeFirstSections,
      );
    }

    final enrolledPass = renderFormTypes.where(
      (ft) => enrolledFormTypes.contains(ft) && ft != 'pregnancyOutcome',
    );
    final recommendedPass = renderFormTypes.where(
      (ft) => !enrolledFormTypes.contains(ft) && ft != 'pregnancyOutcome',
    );

    for (final formType in enrolledPass) {
      collectFormType(formType, SectionGroup.enrolled, enrolledSections);
    }
    for (final formType in recommendedPass) {
      collectFormType(formType, SectionGroup.recommended, recommendedSections);
    }

    final result = [
      ...vitalsSections,
      ...outcomeFirstSections,
      ...enrolledSections,
      ...recommendedSections,
    ];
    // Debug log is intentionally NOT called here — the caller
    // (UnifiedFormScreen) gates it so it only fires when the section shape
    // actually changes, suppressing per-field-change spam.

    return result;
  }

  static void debugLogSections(
    List<AnnotatedFormSection> result,
    int uniqueFieldCount,
  ) {
    // Collect all field IDs that are present across ALL sections (before
    // dedup) so mergedGroupDescriptions can flag cross-program duplicates.
    final allFieldIds = <String>{};
    for (final a in result) {
      for (final r in a.section.fieldRefs) {
        allFieldIds.add(r.id);
      }
    }
    final merged = mergedGroupDescriptions(allFieldIds);
    // ignore: avoid_print
    print(
      '[Form] ── Section breakdown '
      '(${result.length} sections · $uniqueFieldCount unique fields) ──',
    );
    if (merged.isNotEmpty) {
      // ignore: avoid_print
      print(
        '[Form]   📎 Common fields merged (captured once): ${merged.join(', ')}',
      );
    }

    String? lastHeader;
    for (final a in result) {
      final formType = a.section.formType;
      final programme = _programmeLabel(formType);
      final header = switch (a.group) {
        SectionGroup.vitals => '📊 COMMON VITALS',
        SectionGroup.enrolled => '✅ $programme (enrolled)',
        SectionGroup.recommended => '🔵 $programme (recommended)',
      };
      if (header != lastHeader) {
        // ignore: avoid_print
        print('[Form]   $header');
        lastHeader = header;
      }
      final fields = a.section.fieldRefs.map((r) => r.id).join(' · ');
      // ignore: avoid_print
      print('[Form]     · ${a.section.sectionId}: $fields');
    }
    // ignore: avoid_print
    print('[Form] ── end ──────────────────────────────────────────────');
  }

  /// Returns a human-readable programme name from a formType key.
  static String _programmeLabel(String formType) => switch (formType) {
    'commonVitals' => 'Vitals',
    'anc' => 'ANC',
    'pncMother' => 'PNC (Mother)',
    'pncChild' => 'PNC (Child)',
    'pncNeonatal' => 'PNC (Neonate)',
    'pregnancyOutcome' => 'Pregnancy Outcome',
    'ncd' => 'NCD',
    'cataract' => 'Cataract',
    'eye_care' => 'Eye Care',
    'family_planning' => 'Family Planning',
    'other_services' => 'Communicable Diseases',
    'pwProfile' => 'PW Profile',
    _ => formType.toUpperCase(),
  };

  static bool _isSectionVisible({
    required FormSection section,
    required List<String> activeFormTypes,
    required CanonicalVisitData currentData,
    List<String> enrolledFormTypes = const [],
    int? gestationalWeeks,
    int? ageInMonths,
  }) {
    final id = section.sectionId;

    // Spice BDNCDAssessmentFragment.handleDateOfBirth: hide NCD Eye Care
    // when age < 35. Standalone eye_care form is unaffected.
    if (id == 'eyeCare' && section.formType == 'ncd') {
      if (ageInMonths != null && ageInMonths < ncdEyeCareMinAgeYears * 12) {
        return false;
      }
    }

    if (section.formType == 'pregnancyOutcome') {
      // ignore: avoid_print
      print(
        '[SectionVisibility] pregnancyOutcome section=$id '
        'activeFormTypes=$activeFormTypes '
        'containsPregnancyOutcome=${activeFormTypes.contains('pregnancyOutcome')}',
      );
    }

    // pregnancyDetailsAndHistory: only for first-time pregnancy registration.
    // Once PW/ANC is on file the LMP cannot be re-edited — hide on all
    // subsequent visits where the patient is already enrolled in ANC or pwProfile.
    if (id == 'pregnancyDetailsAndHistory') {
      return !enrolledFormTypes.contains('anc') &&
          !enrolledFormTypes.contains('pwProfile');
    }

    // birthPreparedness: shown whenever ANC is active.
    if (id == 'birthPreparedness') {
      return activeFormTypes.contains('anc');
    }

    // pregnancyOutcome: only shown when the SK confirmed a delivery visit
    // (isDeliveryVisit=true in VisitFormScreen → 'pregnancyOutcome' added to
    // activeFormTypes by _toFormTypes). Never shown on routine PNC visits.
    if (id == 'pregnancyOutcome') {
      return activeFormTypes.contains('pregnancyOutcome');
    }

    // pregnancyOutcome sub-sections: gated by deliveryOutcomeType selection.
    // ancServicesBirthPreparedness + outcomeType always show when PO is active.
    // deliveryOutcomes also opens for maternal death during/after delivery
    // (Android timeOfDeath conditions).
    if (section.formType == 'pregnancyOutcome' &&
        id != 'outcomeType' &&
        id != 'ancServicesBirthPreparedness') {
      final outcome = currentData.getValue('deliveryOutcomeType')?.toString();
      // ignore: avoid_print
      print(
        '[SectionVisibility] pregnancyOutcome sub-section=$id outcome=$outcome',
      );
      if (outcome == null || outcome.isEmpty) return false;
      switch (id) {
        case 'maternalDeath':
          return outcome == 'maternalDeath';
        case 'abortion':
          return outcome == 'abortion';
        case 'deliveryOutcomes':
          if (outcome == 'liveBirth') return true;
          if (outcome == 'maternalDeath') {
            final tod = currentData.getValue('timeOfDeath')?.toString();
            return tod == 'duringChildbirth' ||
                tod == 'within42DaysAfterDelivery';
          }
          return false;
        case 'newbornDetails':
          // Spice builds baby cards from liveBirthNumbers whenever delivery
          // outcomes are visible (live birth, or maternal death during/after).
          final live = FieldVisibilityRules._countValue(
            currentData,
            'liveBirthNumbers',
          );
          if (live < 1) return false;
          if (outcome == 'liveBirth') return true;
          if (outcome == 'maternalDeath') {
            final tod = currentData.getValue('timeOfDeath')?.toString();
            return tod == 'duringChildbirth' ||
                tod == 'within42DaysAfterDelivery';
          }
          return false;
        case 'counsellingAdverseEvent':
          return true; // summary-only fields; section kept for parity
        default:
          return true;
      }
    }

    // Combined delivery visit: mother/child PNC only after a live-birth
    // delivery path. Abortion and maternal death end the pregnancy episode
    // without opening PNC (Android PregnancyCohortRules).
    if (activeFormTypes.contains('pregnancyOutcome') &&
        (section.formType == 'pncMother' ||
            section.formType == 'pncChild' ||
            section.formType == 'pncNeonatal')) {
      final outcome = currentData.getValue('deliveryOutcomeType')?.toString();
      if (outcome != 'liveBirth') {
        return false;
      }
    }

    // pncChild / pncNeonatal: child alive field must be 'yes' when riding a
    // mother PNC / delivery visit. Standalone Childhood Visit (Child Health
    // card → formType pncChild only) has no isChildAlive field — always show.
    if (id == 'pncChild' || id == 'pncNeonatal') {
      final withMotherContext =
          activeFormTypes.contains('pncMother') ||
          activeFormTypes.contains('pregnancyOutcome');
      if (id == 'pncChild' && !withMotherContext) {
        return true;
      }
      final alive =
          currentData.getValue('isChildAlive') ??
          currentData.getValue('babyAlive');
      return alive == 'yes' ||
          alive == true ||
          alive?.toString().toLowerCase() == 'yes';
    }
    // NCD bpReadings: show only when NCD active and ANC is NOT active.
    if (id == 'bpReadings') {
      return activeFormTypes.contains('ncd') &&
          !activeFormTypes.contains('anc');
    }

    return true;
  }
}

/// Field-level (as opposed to [UnifiedSectionRules]'s section-level)
/// conditional-visibility evaluation — replaces what used to be silently
/// discarded `condition`/`visibility`/`compositeGroup` data from
/// `field_library.json` (see `FieldDef.fromJson`, `FormConfig.
/// buildVisibilityRules`).
abstract final class FieldVisibilityRules {
  FieldVisibilityRules._();

  // Android AssessmentRMNCHFragment.updateANCConditionalFieldVisibility().
  static const int _gaWeek12 = 12;
  static const int _gaWeek13 = 13;
  static const int _gaWeek24 = 24;
  static const int _gaWeek27 = 27;
  static const int _gaWeek28 = 28;
  static const int _gaWeek40 = 40;

  /// Form types where Android filters `isSummary == true` out of the fill
  /// form (`AssessmentRMNCHFragment` for anc/pncMother;
  /// `AssessmentPregnancyOutcomeFragment` for pregnancyOutcome).
  /// Childhood visit / NCD / TB keep isSummary fields on the fill form
  /// (flag means "also show on summary").
  static const Set<String> _rmnchSummaryOnlyFormTypes = {
    'anc',
    'pncMother',
    'pregnancyOutcome',
  };

  /// Option name Android uses inside the NCD symptoms dialog to reveal the
  /// free-text "Any new or worsening symptoms" field
  /// (`BDNCDAssessmentFragment.hideOrShowAnyNewWorseningSymptomView`).
  /// Returns whether [field] should render, given the current form [data]
  /// and the [rulesByTargetId] lookup built by
  /// `FormConfig.buildVisibilityRules`.
  ///
  /// Evaluation order:
  /// 0. `isSummary` fields — hide only on RMNCH fill forms (Android parity).
  /// 1. NCD `newWorseningSymptoms` — always hidden for SK (Android option
  ///    absent from list). Follow-up swap: show `ncdSymptomsMedication`, hide
  ///    first-visit diagnosis / smoker / BP-DM medication questions
  ///    (`BDNCDAssessmentFragment.onRenderingComplete`).
  /// 2. A generic `condition` rule targeting this field (another field's
  ///    value equals a declared trigger value) — the common case, covers
  ///    ~96 Yes/No/Other-dependent follow-up fields.
  /// 3. PW Profile LMP threshold — Android
  ///    `AssessmentPregnantWomenRegistrationFragment` (42-day / 6-week gate).
  /// 4. The obstetric-history progressive-disclosure chain (Gravida → Parity
  ///    → Living Children → Age of Last Child) — a separate mechanism from
  ///    (2): the field library only tags `compositeRole` (trigger/member),
  ///    the actual reveal thresholds are hand-ported here from the design
  ///    mockup's `handleGravidaChange()`/`handleParityChange()`/
  ///    `handleLivingChange()` JS, since the JSON doesn't encode them.
  ///    Other `compositeGroup` values (e.g. supplement consumed/provided
  ///    pairs) are unrelated dedup metadata handled elsewhere and are not
  ///    interpreted here.
  /// 5. ANC gestational-age / visit-number gates — only when [formType] is
  ///    `anc`.
  /// 6. Adult height — hidden when a prior height was prefilled/locked
  ///    (NCD/cataract/ANC; value stays in data for BMI / payload).
  /// 7. The field's own declared base `visibility` ("visible"/"gone").
  ///
  /// [gestationalWeeks] — current GA from LMP/snapshot; null when unknown.
  /// [gestationalAgeWeeks] — the same GA with the part week kept (Spice);
  /// used instead of [gestationalWeeks] when given.
  /// [ancVisitNumber] — 1-based ANC visit count; null treated as visit 1 for
  /// BMI / previous-pregnancy-complications / height gates. Height is visit-1
  /// only when no prior height is locked (Spice AssessmentRMNCHFragment); the
  /// form still renders weight in the height+weight pair shell when height is
  /// hidden.
  /// [priorHeightLocked] — true when height was seeded from a prior visit and
  /// must not be re-entered; hides the field on programmes that collect
  /// height (NCD, cataract, ANC). PNC mother has no height field.
  /// [isNcdFollowUp] — Android BDNCD: on a prior-NCD visit, show
  /// `ncdSymptomsMedication` and hide first-visit diagnosis / smoker /
  /// BP–DM medication fields (values stay prefilled for payload).
  /// [formType] — owning programme layout key (e.g. `ncd`, `anc`).
  /// [pncVisitNumber] — 1-based PNC mother visit count; on visit 2+ Android
  /// hides HTN/eclampsia/DM/GDM (values stay prefilled in data).
  static bool isFieldVisible({
    required FieldDef field,
    required CanonicalVisitData data,
    required Map<String, List<FieldVisibilityRule>> rulesByTargetId,
    int? gestationalWeeks,
    double? gestationalAgeWeeks,
    int? ancVisitNumber,
    int? pncVisitNumber,
    String? formType,
    int? ageInMonths,
    bool priorHeightLocked = false,
    bool isNcdFollowUp = false,
  }) {
    final ga = gestationalAgeWeeks ?? gestationalWeeks?.toDouble();
    if (field.isSummary &&
        formType != null &&
        _rmnchSummaryOnlyFormTypes.contains(formType)) {
      return false;
    }

    // Android SK: free-text is toggled only when the (missing) "Any new or
    // worsening symptoms" checkbox is selected — so it never appears.
    if (field.id == 'newWorseningSymptoms') {
      return false;
    }

    // Android BDNCDAssessmentFragment.onRenderingComplete — NCD menu only.
    if (formType == 'ncd' || field.id == 'ncdSymptomsMedication') {
      final ncdFollowUpGate = _ncdFollowUpVisibility(
        fieldId: field.id,
        isNcdFollowUp: isNcdFollowUp,
      );
      if (ncdFollowUpGate != null) return ncdFollowUpGate;
    }

    // PNC mother visit 2+: Spice managePncFormBasedOnPregnancyDetail hides
    // chronic illness radios after visit 1 (still prefilled into data / payload).
    if (formType == 'pncMother' &&
        (pncVisitNumber ?? 1) > 1 &&
        _pncVisit2HiddenChronicIds.contains(field.id)) {
      return false;
    }

    // Spice managePncFormBasedOnPregnancyDetail: the PNC pregnancy-history
    // card (parity and living children, no gravida) shows only on PNC
    // visit 1 for a mother with no ANC visit. Both fields show together;
    // the PW gravida → parity chain does not apply here.
    if (formType == 'pncMother' &&
        _pncPregnancyHistoryIds.contains(field.id)) {
      return isPncPregnancyHistoryShown(
        pncVisitNumber: pncVisitNumber,
        ancVisitNumber: ancVisitNumber,
      );
    }

    // Childhood visit: Spice exclusive age bands (showHideOptionsForChildHealth).
    // Age-gated fields are base-visible in the library so other consumers are
    // unaffected; this formType gate hides them outside the matching band.
    if (formType == 'pncChild') {
      final childhoodGate = ChildhoodVisit.fieldVisible(field.id, ageInMonths);
      if (childhoodGate != null) return childhoodGate;
    }

    // Cataract: Spice keeps NCD vitals `gone` until ncdServiceProvided=yes.
    // Those fields share the library with standalone NCD (base visibility
    // `visible`), so without this formType gate they render on every cataract
    // visit. Secondary gates (medicationFrequency ← prior diagnosis) still
    // run through the generic rules below once NCD service is Yes.
    if (formType == 'cataract') {
      final cataractGate = _cataractNcdVisibility(field.id, data);
      if (cataractGate != null) return cataractGate;
    }

    // PW Profile owns its LMP threshold and obstetric-history disclosure
    // (Android AssessmentPregnantWomenRegistrationFragment). Evaluated before
    // the generic rules so a cross-programme condition — e.g. Family
    // Planning's numberOfLivingChildren targeting ageOfLastChild — cannot
    // reveal a PW field the Android form keeps hidden.
    if (formType == 'pwProfile') {
      final pwGate = _pwProfileLmpVisibility(fieldId: field.id, data: data);
      if (pwGate != null) return pwGate;
    }

    // Pregnancy outcome: birth attendant only when home AND not cesarean
    // (Android AssessmentPregnancyOutcomeFragment).
    if (formType == 'pregnancyOutcome' && field.id == 'birthAttendant') {
      final place = data.getValue('placeOfDelivery')?.toString();
      final mode = data.getValue('modeOfDelivery')?.toString();
      return place == 'home' && mode != 'cesareanSection';
    }

    // Prior adult height wins over ANC visit-1 show: once NCD/ANC/etc. already
    // recorded height, keep the weight-only pair shell (value stays in data).
    if (field.id == 'height' &&
        priorHeightLocked &&
        (_adultHeightHideOnPriorFormTypes.contains(formType) ||
            formType == 'commonVitals')) {
      return false;
    }

    // Shared vitals block inherits ANC visit/GA gates when height/BMI render
    // there on combined ANC visits.
    if (formType == 'commonVitals') {
      if (field.id == 'height' || field.id == 'bmi') {
        final ancGate = _ancConditionalVisibility(
          fieldId: field.id,
          data: data,
          gestationalAgeWeeks: ga,
          ancVisitNumber: ancVisitNumber,
        );
        if (ancGate != null) return ancGate;
      }
    }

    final rules = rulesByTargetId[field.id];
    if (rules != null && rules.isNotEmpty) {
      for (final rule in rules) {
        final driverValue = data.getValue(rule.driverId);
        if (rule.matches(driverValue)) {
          return rule.visibility == 'visible';
        }
      }
      // Driver answered but no reveal/hide rule matched. Spice keeps
      // condition-gated fields gone until a parent fires — so when every
      // targeting rule is a "become visible" gate and at least one driver is
      // set, stay hidden. (Standalone NCD leaves ncdServiceProvided unset, so
      // those fields still fall through to their base `visible`.)
      final anyDriverSet = rules.any((r) => data.getValue(r.driverId) != null);
      if (anyDriverSet && rules.every((r) => r.visibility == 'visible')) {
        return false;
      }
      // No rule's trigger value matched — fall through to base visibility.
    }

    if (field.compositeGroup == 'obstetricHistory') {
      final chain = _obstetricChainVisibility(field.id, data);
      if (chain != null) return chain;
    }

    // ANC visit/GA gates apply only inside the ANC layout.
    if (formType == 'anc') {
      final ancGate = _ancConditionalVisibility(
        fieldId: field.id,
        data: data,
        gestationalAgeWeeks: ga,
        ancVisitNumber: ancVisitNumber,
      );
      if (ancGate != null) return ancGate;
    }

    return field.visibility != 'gone';
  }

  /// Programmes that collect adult height and should hide the field once a
  /// prior value is locked (prefilled from NCD / ANC / Cataract history).
  static const Set<String> _adultHeightHideOnPriorFormTypes = {
    'ncd',
    'cataract',
    'anc',
    'commonVitals',
  };

  /// Android `AssessmentRMNCHFragment.managePncFormBasedOnPregnancyDetail`
  /// visit &gt; 1 — gone(), values autopopulated from prior `pncIllness`.
  /// Fields of Spice's PNC `pregnancyHistory` card.
  static const Set<String> _pncPregnancyHistoryIds = {
    'parity',
    'livingChildren',
  };

  static const Set<String> _pncVisit2HiddenChronicIds = {
    'htnPatient',
    'eclampsia',
    'dmPatient',
    'gdmPatient',
  };

  /// First-visit-only NCD fields UHIS hides once a prior NCD assessment exists
  /// (`BDNCDAssessmentFragment`: diagnosedBP / diagnosedGlucose / smoker).
  /// BP/DM medication questions are included so prefilled diagnosis=Yes cannot
  /// re-reveal them via generic condition rules on follow-up.
  static const Set<String> _ncdFollowUpHiddenFieldIds = {
    'isBeforeHtnDiagnosis',
    'diagnosedBP',
    'medicationFrequencyBp',
    'isBeforeDiabetesDiagnosis',
    'diagnosedGlucose',
    'medicationFrequencyBg',
    'isRegularSmoker',
  };

  /// UHIS BDNCD follow-up swap, or `null` when the field is not gated here.
  static bool? _ncdFollowUpVisibility({
    required String fieldId,
    required bool isNcdFollowUp,
  }) {
    if (fieldId == 'ncdSymptomsMedication') {
      return isNcdFollowUp;
    }
    if (isNcdFollowUp && _ncdFollowUpHiddenFieldIds.contains(fieldId)) {
      return false;
    }
    return null;
  }

  /// Fields Spice reveals only when `ncdServiceProvided == yes` on cataract.
  static const Set<String> _cataractNcdYesFieldIds = {
    'height',
    'weight',
    'bmi',
    'isBeforeHtnDiagnosis',
    'medicationFrequencyBp',
    'bpLogDetails',
    'isRegularSmoker',
    'isBeforeDiabetesDiagnosis',
    'medicationFrequencyBg',
    'glucoseType',
    'glucose',
  };

  /// Returns an explicit visibility override for cataract NCD-gated fields,
  /// or `null` when the field is not gated (caller continues as usual).
  static bool? _cataractNcdVisibility(String fieldId, CanonicalVisitData data) {
    if (!_cataractNcdYesFieldIds.contains(fieldId)) return null;
    final ncd = data.getValue('ncdServiceProvided')?.toString().toLowerCase();
    if (ncd != 'yes') return false;
    // ncdServiceProvided=yes — let secondary condition rules decide
    // (e.g. medicationFrequencyBp needs isBeforeHtnDiagnosis=yes).
    return null;
  }

  /// Android `PregnantWomen.LMP_THRESHOLD_DAYS` — full PW profile only after
  /// 6 weeks (42 days) from LMP.
  static const int lmpThresholdDays = 42;

  /// Expected delivery date is LMP + 280 days (40 weeks).
  static const int eddOffsetDays = 280;

  /// Largest gap, in days, between a scanned card's EDD and its LMP + 280
  /// days before one of the two is treated as misread. Matches the card
  /// extraction service's `_LMP_EDD_TOLERANCE_DAYS`: an EDD re-dated from a
  /// dating scan (common on a late first ANC) still agrees with the LMP.
  static const int scanEddToleranceDays = 21;

  /// A scanned card's EDD more than this many days from today cannot belong to
  /// a card scanned now: it is the printed `00/00/2024` placeholder of an empty
  /// EDD box or a misread year. It is ignored, so it cannot veto a good LMP.
  static const int scanEddPlausibleDays = 365;

  /// Android `pregnancy_woman_profile.json` LMP `minDays` — earliest selectable
  /// LMP is today minus this many days (~42 weeks).
  static const int lmpMinDaysBefore = 294;

  /// Android `PregnantWomen.PREGNANCY_TEST_MAX_GESTATIONAL_DAYS` (16 weeks).
  static const int pregnancyTestMaxGestationalDays = 16 * 7;

  static const Set<String> _pwTooEarlyFieldIds = {
    'TooEarlyTitle',
    'TooEarlyDesc1',
    'TooEarlyDesc2',
  };

  static const Set<String> _pwAfterThresholdFieldIds = {
    'EDDTitle',
    'EDD',
    'gestationalWeekTitle',
    'gestationalWeek',
    'gravida',
  };

  static const Set<String> _pwObstetricMemberIds = {
    'parity',
    'livingChildren',
    'ageOfLastChild',
  };

  /// Whole-number reading of a count field (gravida / parity / living
  /// children), or 0 when absent or unparseable.
  ///
  /// Those fields are declared `inputType: 2` in the layout manifests, so the
  /// numeric widget stores them as doubles (`3` is entered, `3.0` is stored) —
  /// parse as [num] so the disclosure chain still sees 3.
  static int _countValue(CanonicalVisitData data, String fieldId) {
    final raw = data.getValue(fieldId);
    if (raw is num) return raw.toInt();
    return num.tryParse(raw?.toString() ?? '')?.toInt() ?? 0;
  }

  /// Progressive disclosure for the obstetric-history chain: Gravida → Parity
  /// → Living Children → Age of Last Child. Returns `null` for fields outside
  /// the chain (caller falls through to base visibility).
  static bool? _obstetricChainVisibility(
    String fieldId,
    CanonicalVisitData data,
  ) {
    switch (fieldId) {
      case 'gravida':
        // Trigger — always visible once the section itself renders,
        // regardless of its own base visibility (declared "gone" in the
        // JSON, since Android reveals it via app-side composite-group
        // handling this Flutter port doesn't otherwise have visibility into).
        return true;
      case 'parity':
        return _countValue(data, 'gravida') >= 2;
      case 'livingChildren':
        return _countValue(data, 'parity') >= 1;
      case 'ageOfLastChild':
        return _countValue(data, 'livingChildren') >= 1;
      default:
        return null;
    }
  }

  /// Days since LMP (calendar days), or null when LMP is missing/unparseable.
  /// Mirrors Android `DateUtils.getDaysDifference(lmpMillis)`.
  static int? daysSinceLmp(CanonicalVisitData data, [DateTime? now]) {
    final raw = data.getValue('lmp')?.toString();
    if (raw == null || raw.isEmpty) return null;
    final lmp = DateTime.tryParse(raw);
    if (lmp == null) return null;
    return CalendarDay.daysBetween(lmp, now ?? DateTime.now());
  }

  /// True when LMP is set and fewer than [lmpThresholdDays] have elapsed.
  static bool isPregnancyTooEarly(CanonicalVisitData data, [DateTime? now]) {
    final days = daysSinceLmp(data, now);
    if (days == null) return false;
    return days < lmpThresholdDays;
  }

  /// True when [activeFormTypes] includes ANC but LMP on the live form is
  /// under the 6-week threshold — Step 2 must hide ANC until eligible.
  static bool isAncSuppressedForEarlyLmp({
    required List<String> activeFormTypes,
    required CanonicalVisitData data,
    DateTime? now,
  }) {
    return activeFormTypes.contains('anc') && isPregnancyTooEarly(data, now);
  }

  /// Programme form types actually rendered in Step 2 — drops `anc` while
  /// [isAncSuppressedForEarlyLmp] (mirrors Android: no ANC workflow before
  /// 6 weeks, even on a combined PW+ANC visit).
  static List<String> effectiveActiveFormTypes({
    required List<String> activeFormTypes,
    required CanonicalVisitData data,
    DateTime? now,
  }) {
    if (!isAncSuppressedForEarlyLmp(
      activeFormTypes: activeFormTypes,
      data: data,
      now: now,
    )) {
      return activeFormTypes;
    }
    return activeFormTypes.where((t) => t != 'anc').toList(growable: false);
  }

  /// Pregnancy form types the too-early rule withholds from saving.
  static const tooEarlyPregnancyFormTypes = {'pwProfile', 'anc'};

  /// Programme form types a submit may save, and the only list the save path
  /// (payloads, referral, NABA, pregnancy episode, enrolment, scheduling)
  /// may read.
  ///
  /// An LMP under 6 weeks is "too early to assess": Android shows the notice
  /// and saves nothing on the PW screen
  /// (AssessmentPregnantWomenRegistrationFragment.onFormSubmit), and the
  /// server would count any PW or ANC assessment as a pregnancy registration.
  /// So PW and ANC are left out — but only when one of them is on the visit;
  /// an LMP alone (e.g. left in the data from another form) changes nothing.
  ///
  /// Rendering keeps [effectiveActiveFormTypes], which still shows the PW
  /// section: the LMP field lives there and must stay editable.
  static List<String> savableFormTypes({
    required List<String> activeFormTypes,
    required CanonicalVisitData data,
    DateTime? now,
  }) {
    final hasPregnancyForm =
        activeFormTypes.any(tooEarlyPregnancyFormTypes.contains);
    if (!hasPregnancyForm || !isPregnancyTooEarly(data, now)) {
      return List.unmodifiable(activeFormTypes);
    }
    return List.unmodifiable(
      activeFormTypes.where((t) => !tooEarlyPregnancyFormTypes.contains(t)),
    );
  }

  /// Android AssessmentPregnantWomenRegistrationFragment LMP callback.
  ///
  /// Returns `null` when [fieldId] is not gated here (caller continues).
  static bool? _pwProfileLmpVisibility({
    required String fieldId,
    required CanonicalVisitData data,
  }) {
    if (fieldId == 'lmp') return true;

    final days = daysSinceLmp(data);
    final tooEarly = days != null && days < lmpThresholdDays;
    final lmpReady = days != null && !tooEarly;

    if (_pwTooEarlyFieldIds.contains(fieldId)) {
      return tooEarly;
    }

    if (_pwAfterThresholdFieldIds.contains(fieldId)) {
      return lmpReady;
    }

    if (fieldId == 'pregnancyTest') {
      // Android: show only when GA days ≤ 16 weeks (inclusive).
      if (!lmpReady) return false;
      return days <= pregnancyTestMaxGestationalDays;
    }

    if (_pwObstetricMemberIds.contains(fieldId)) {
      if (!lmpReady) return false;
      return _obstetricChainVisibility(fieldId, data);
    }

    return null;
  }

  /// Whether the PNC mother form shows its pregnancy-history card (parity,
  /// living children): PNC visit 1 for a mother with no ANC visit (Spice
  /// managePncFormBasedOnPregnancyDetail). Both numbers are 1-based, as
  /// the form passes them, so ANC number 1 means no ANC visit yet. The
  /// payload uses the same rule, so a hidden, pre-filled value is not sent.
  static bool isPncPregnancyHistoryShown({
    int? pncVisitNumber,
    int? ancVisitNumber,
  }) =>
      (pncVisitNumber ?? 1) <= 1 && (ancVisitNumber ?? 1) <= 1;

  /// Whether the ANC form shows [fieldId], for rules that read a field's
  /// value: a hidden field must not count (Spice reads only what is
  /// shown). Same decision the form makes; true for a field with no
  /// ANC gate.
  static bool isAncFieldShown(
    String fieldId,
    CanonicalVisitData data, {
    double? gestationalAgeWeeks,
    int? ancVisitNumber,
  }) =>
      _ancConditionalVisibility(
        fieldId: fieldId,
        data: data,
        gestationalAgeWeeks: gestationalAgeWeeks,
        ancVisitNumber: ancVisitNumber,
      ) ??
      true;

  /// Android SPICE ANC field gates. Returns `null` when [fieldId] is not an
  /// ANC-gated field (caller falls through to base visibility).
  ///
  /// [gestationalAgeWeeks] keeps the part week, as Spice does: 12w3d is
  /// past 12, so IFA/calcium show and folic acid hides. "≥ N" gates give
  /// the same answer either way; only "> N" / "≤ N" gates differ.
  static bool? _ancConditionalVisibility({
    required String fieldId,
    required CanonicalVisitData data,
    double? gestationalAgeWeeks,
    int? ancVisitNumber,
  }) {
    final visit = ancVisitNumber ?? 1;
    final ga = gestationalAgeWeeks;
    // Danger-sign groups use whole weeks ON PURPOSE — do not switch them
    // to part weeks for "Spice parity". Spice's groups (≤12, 13–27, 28–40)
    // on part weeks ask no danger signs at 12w1d–12w6d and 27w1d–27w6d.
    // Whole weeks close both holes. Known difference: at 40w1d–40w6d the
    // 28–40 group still shows here, while Spice shows none.
    final gaWhole = ga?.floor();
    final gravida = _countValue(data, 'gravida');

    switch (fieldId) {
      // Flutter-only alias of urinaryAlbumin — Android ANC has albumin only.
      case 'urineProtein':
        return false;

      // Android AssessmentRMNCHFragment: hide until an illness other than
      // "none" is selected; options are then the selected illnesses +
      // "Not taking any treatment" (built at render time).
      case 'pregnantWomanOnTreatment':
        return hasAncExistingIllnessForTreatment(data);

      case 'previousPregnancyComplications':
        return visit == 1 && gravida > 1;

      // Spice AssessmentRMNCHFragment: height only on ANC visit 1 when no
      // prior height is locked (priorHeightLocked is applied earlier). Visit
      // 2+ hides the field; the Flutter pair card still renders weight alone.
      case 'height':
        return visit == 1;

      case 'bmi':
        return visit == 1 && (ga == null || ga < _gaWeek12);

      case 'edema':
        return ga != null && ga >= _gaWeek12;

      case 'fundalHeight':
        return ga != null && ga >= _gaWeek24;

      case 'folicAcidTablets':
      case 'folicAcidTotalConsumed':
      case 'folicAcidProvided':
        // GA unknown → show (Android: null || <= 12).
        return ga == null || ga <= _gaWeek12;

      case 'ifaTablets':
      case 'ifaTotalConsumed':
      case 'ifaProvided':
      case 'ifaTabletsConsumed':
      case 'ifaTabletsProvided':
        // GA unknown → show (Android: null || > 12).
        return ga == null || ga > _gaWeek12;

      case 'calciumTablets':
      case 'calciumTotalConsumed':
      case 'calciumProvided':
      case 'calciumTabletsConsumed':
      case 'calciumTabletsProvided':
        return ga == null || ga > _gaWeek12;

      case 'dangerSignsExperienced12':
        return gaWhole == null || gaWhole <= _gaWeek12;

      case 'dangerSignsExperienced13To27':
        return gaWhole != null &&
            gaWhole >= _gaWeek13 &&
            gaWhole <= _gaWeek27;

      case 'dangerSignsExperienced28To40':
        return gaWhole != null &&
            gaWhole >= _gaWeek28 &&
            gaWhole <= _gaWeek40;

      case 'ultrasound':
      case 'ancFromMedicalDoctor':
        return ga != null && ga >= _gaWeek28;

      // Flutter-only vitals field (Spice uses danger-sign options). Show with
      // fundal height when fetal size is clinically assessable.
      case 'fetalMovement':
        return ga != null && ga >= _gaWeek24;

      default:
        return null;
    }
  }

  /// True when ANC existing-illness has at least one non-`none` selection.
  static bool hasAncExistingIllnessForTreatment(CanonicalVisitData data) {
    final raw = data.getValue('pregnantWomanExistingIllness');
    if (raw is! List || raw.isEmpty) return false;
    final ids = raw.map((e) => e.toString().toLowerCase()).toList();
    if (ids.any((id) => id == 'none')) return false;
    return ids.isNotEmpty;
  }

  /// Android on-treatment dialog options: selected illnesses + the static
  /// "Not taking any treatment" option from [onTreatmentField].
  static List<FieldOption> ancOnTreatmentOptions({
    required FieldDef illnessField,
    required FieldDef onTreatmentField,
    required CanonicalVisitData data,
  }) {
    final selected = data.getValue('pregnantWomanExistingIllness');
    final selectedIds = selected is List
        ? selected.map((e) => e.toString()).toSet()
        : <String>{};
    final illnessOpts = illnessField.options
        .where(
          (o) =>
              selectedIds.contains(o.id) ||
              selectedIds.contains(o.name) ||
              selectedIds.any((s) => s.toLowerCase() == o.id.toLowerCase()),
        )
        .where((o) => o.id.toLowerCase() != 'none')
        .toList();
    final noneOpts = onTreatmentField.options
        .where((o) => o.id.toLowerCase() == 'none')
        .toList();
    return [...illnessOpts, ...noneOpts];
  }
}
