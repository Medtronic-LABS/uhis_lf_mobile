import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/triage/patient_context_builder.dart';
import 'package:uhis_next/features/visit/triage/symptom_picker_screen.dart';

/// LEAP-331: a service whose card is hidden for the member is never
/// selected, so it cannot reach Step 2.
PatientContext _ctx(int ageMonths, {Sex sex = Sex.female}) => PatientContext(
      patientId: 'p',
      ageMonths: ageMonths,
      sex: sex,
      isPregnant: false,
    );

void main() {
  test('Eye Care enrolment under 35 is dropped (the reported case)', () {
    // Nafeesha: 401 months, enrolled in ANC, PW, NCD and Eye Care.
    expect(
      withoutHiddenCards(
        {Programme.anc, Programme.pw, Programme.ncd, Programme.eyeCare},
        _ctx(401),
      ),
      {Programme.anc, Programme.pw, Programme.ncd},
    );
  });

  test('Eye Care stays from 35', () {
    expect(
      withoutHiddenCards({Programme.eyeCare}, _ctx(420)),
      {Programme.eyeCare},
    );
  });

  test('NCD is dropped under 18', () {
    expect(withoutHiddenCards({Programme.ncd}, _ctx(215)), isEmpty);
    expect(withoutHiddenCards({Programme.ncd}, _ctx(216)), {Programme.ncd});
  });

  test('maternal cards are dropped for a man', () {
    expect(
      withoutHiddenCards(
        {Programme.anc, Programme.familyPlanning, Programme.ncd},
        _ctx(400, sex: Sex.male),
      ),
      {Programme.ncd},
    );
  });

  test('a young child keeps only Child Health', () {
    expect(
      withoutHiddenCards({Programme.imci, Programme.ncd}, _ctx(12)),
      {Programme.imci},
    );
  });

  test('Child Health is left as on develop, even when its card is hidden',
      () {
    // 30 months: card hidden (under 25 months only), but sync marks
    // under-5s as enrolled; the selection is not changed.
    expect(withoutHiddenCards({Programme.imci}, _ctx(30)), {Programme.imci});
  });

  test('services without a card of their own keep their own rules', () {
    expect(
      withoutHiddenCards({Programme.pw, Programme.epi}, _ctx(12)),
      {Programme.pw, Programme.epi},
    );
  });

  test('the grid uses the same rule', () {
    expect(programmeCardVisible(Programme.eyeCare, _ctx(401)), isFalse);
    expect(programmeCardVisible(Programme.eyeCare, _ctx(420)), isTrue);
  });
}
