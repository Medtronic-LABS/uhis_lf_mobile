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

    test('Cataract and Eye Care signs together keep both reasons', () {
      // gradual_vision_loss is a Cataract sign, reduced_vision an Eye Care
      // one: one Eye Care entry that lists both.
      final eye = PathwayEngine.activate(
        {'gradual_vision_loss', 'reduced_vision'},
        ctx,
      ).where((a) => a.programme == Programme.eyeCare);
      expect(eye, hasLength(1));
      expect(
        eye.single.triggerSymptoms,
        containsAll(['gradual_vision_loss', 'reduced_vision']),
      );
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

  test('symptom tags: TB and Nutrition tags select nothing', () {
    expect(
      ProgrammeGridSync.catalogProgrammesFor(
        {Programme.tb, Programme.nutrition, Programme.ncd},
        isChildVisitEligible: false,
      ),
      {Programme.ncd},
    );
  });

  test('cataract-only enrolment pre-selects Eye Care', () {
    expect(
      ProgrammeGridSync.applicableEnrolledSeed(
        enrolled: {Programme.cataract},
        isPregnant: false,
        isPostpartum: false,
      ),
      {Programme.eyeCare},
    );
  });

  test('TB / Nutrition enrolment pre-selects nothing', () {
    expect(
      ProgrammeGridSync.applicableEnrolledSeed(
        enrolled: {Programme.tb, Programme.nutrition, Programme.ncd},
        isPregnant: false,
        isPostpartum: false,
      ),
      {Programme.ncd},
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

  test('resolver turns cataract into Eye Care, drops TB, however they got in',
      () {
    final result = ServiceSelectionResolver.finalize(
      selected: {Programme.cataract, Programme.tb, Programme.ncd},
      pwRegistrationBlocked: false,
      isPostpartum: false,
      ancRevisitBlocked: false,
    );
    expect(result.programmes, {Programme.eyeCare, Programme.ncd});
  });
}
