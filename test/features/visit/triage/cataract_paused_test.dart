import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/pathway/pathway_engine.dart';
import 'package:uhis_next/features/visit/triage/patient_context_builder.dart';
import 'package:uhis_next/features/visit/triage/programme_grid_sync.dart';
import 'package:uhis_next/features/visit/triage/service_selection_resolver.dart';

/// LEAP-308: the SK cannot start a Cataract visit. Cataract findings go
/// to Eye Care instead, so those patients still get an eye visit.
void main() {
  // Old enough for the eye care / cataract gate (35 years).
  const ctx = PatientContext(
    patientId: 'eye-1',
    ageMonths: 60 * 12,
    sex: Sex.male,
    isPregnant: false,
  );

  Set<Programme> activate(Set<String> symptoms) =>
      PathwayEngine.activate(symptoms, ctx).map((a) => a.programme).toSet();

  test('cataract is paused, eye care is not', () {
    expect(Programme.cataract.isPaused, isTrue);
    expect(Programme.eyeCare.isPaused, isFalse);
    expect(
      ServiceSelectionResolver.excludedFromSelection,
      Programme.kPausedProgrammes,
    );
  });

  test('withoutPaused sends cataract to eye care, drops tb', () {
    expect(Programme.withoutPaused({Programme.cataract}), {Programme.eyeCare});
    expect(
      Programme.withoutPaused({Programme.tb, Programme.ncd}),
      {Programme.ncd},
    );
  });

  group('pathway engine', () {
    test('shared eye signs give Eye Care, not nothing', () {
      // Before: cataract matched, suppressed Eye Care, then the resolver
      // dropped cataract, leaving no eye service.
      // (blurred vision also matches NCD, which is unrelated here.)
      final programmes = activate({'blurred_vision', 'eye_pain'});
      expect(programmes, contains(Programme.eyeCare));
      expect(programmes, isNot(contains(Programme.cataract)));
    });

    test('cataract-only sign gives Eye Care with its own rationale', () {
      final activated =
          PathwayEngine.activate({'gradual_vision_loss'}, ctx);
      expect(activated.map((a) => a.programme), [Programme.eyeCare]);
      expect(activated.single.rationaleKey, 'pathwayEyeCareRationale');
      expect(activated.single.triggerSymptoms, contains('gradual_vision_loss'));
    });

    test('never activates cataract', () {
      for (final s in ['blurred_vision', 'eye_pain', 'gradual_vision_loss']) {
        expect(activate({s}), isNot(contains(Programme.cataract)), reason: s);
      }
    });
  });

  test('symptom tags: cataract-only tag selects Eye Care', () {
    expect(
      ProgrammeGridSync.catalogProgrammesFor(
        {Programme.cataract},
        isChildVisitEligible: false,
      ),
      {Programme.eyeCare},
    );
  });

  test('cataract enrolment is not pre-selected; eye care is', () {
    expect(
      ProgrammeGridSync.applicableEnrolledSeed(
        enrolled: {Programme.cataract, Programme.eyeCare},
        isPregnant: false,
        isPostpartum: false,
      ),
      {Programme.eyeCare},
    );
  });

  test('resolver drops cataract however it got in', () {
    final result = ServiceSelectionResolver.finalize(
      selected: {Programme.cataract, Programme.ncd},
      pwRegistrationBlocked: false,
      isPostpartum: false,
      ancRevisitBlocked: false,
    );
    expect(result.programmes, {Programme.ncd});
  });
}
