import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/pregnancy_snapshot_dao.dart';
import 'package:uhis_next/core/mission/mission_pregnancy_facts.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/triage/programme_grid_sync.dart';

void main() {
  group('ProgrammeGridSync.additionsFromPathways', () {
    test('adds newly activated programmes not already selected', () {
      final adds = ProgrammeGridSync.additionsFromPathways(
        activated: {Programme.ncd, Programme.anc},
        selected: {Programme.anc},
        dismissedBySk: const {},
      );
      expect(adds, {Programme.ncd});
    });

    test('does not re-add a programme the SK deselected', () {
      final adds = ProgrammeGridSync.additionsFromPathways(
        activated: {Programme.ncd, Programme.anc},
        selected: {Programme.anc},
        dismissedBySk: {Programme.ncd},
      );
      expect(adds, isEmpty);
    });

    test('empty when selection already covers activations', () {
      final adds = ProgrammeGridSync.additionsFromPathways(
        activated: {Programme.ncd},
        selected: {Programme.ncd},
        dismissedBySk: const {},
      );
      expect(adds, isEmpty);
    });
  });

  group('ProgrammeGridSync.applicableEnrolledSeed', () {
    test('pregnant visit keeps ANC/PW, drops historical PNC', () {
      final seeded = ProgrammeGridSync.applicableEnrolledSeed(
        enrolled: {Programme.anc, Programme.pnc, Programme.pw, Programme.ncd},
        isPregnant: true,
        isPostpartum: false,
      );
      expect(seeded, {Programme.anc, Programme.pw, Programme.ncd});
    });

    test('postpartum visit keeps PNC, drops ANC/PW', () {
      final seeded = ProgrammeGridSync.applicableEnrolledSeed(
        enrolled: {Programme.anc, Programme.pnc, Programme.pw},
        isPregnant: false,
        isPostpartum: true,
      );
      expect(seeded, {Programme.pnc});
    });

    test('never seeds tb or nutrition even when enrolled (paused pending form alignment)',
        () {
      final seeded = ProgrammeGridSync.applicableEnrolledSeed(
        enrolled: {Programme.ncd, Programme.tb, Programme.nutrition},
        isPregnant: false,
        isPostpartum: false,
      );
      expect(seeded, {Programme.ncd});
    });

    test('male never seeds ANC/PW/PNC/FP even when pregnant flags are set', () {
      final seeded = ProgrammeGridSync.applicableEnrolledSeed(
        enrolled: {
          Programme.anc,
          Programme.pw,
          Programme.pnc,
          Programme.familyPlanning,
          Programme.ncd,
        },
        isPregnant: true,
        isPostpartum: true,
        isMale: true,
      );
      expect(seeded, {Programme.ncd});
    });
  });

  group('ProgrammeGridSync.catalogProgrammesFor', () {
    test('drops imci/epi for a symptom cross-tagged with them when not under-5', () {
      final result = ProgrammeGridSync.catalogProgrammesFor(
        {Programme.imci, Programme.anc, Programme.ncd},
        isChildVisitEligible: false,
      );
      expect(result, {Programme.anc, Programme.ncd});
    });

    test('keeps imci/epi for the same tag set when the patient is under-5', () {
      final result = ProgrammeGridSync.catalogProgrammesFor(
        {Programme.imci, Programme.anc, Programme.ncd},
        isChildVisitEligible: true,
      );
      expect(result, {Programme.imci, Programme.anc, Programme.ncd});
    });

    test('unaffected when the symptom carries no imci/epi tag', () {
      final result = ProgrammeGridSync.catalogProgrammesFor(
        {Programme.ncd},
        isChildVisitEligible: false,
      );
      expect(result, {Programme.ncd});
    });

    test('male drops maternal tags but keeps NCD from a shared symptom', () {
      final result = ProgrammeGridSync.catalogProgrammesFor(
        {Programme.anc, Programme.ncd, Programme.eyeCare},
        isChildVisitEligible: false,
        isMale: true,
      );
      expect(result, {Programme.ncd, Programme.eyeCare});
    });

    test('female keeps maternal tags from the same symptom', () {
      final result = ProgrammeGridSync.catalogProgrammesFor(
        {Programme.anc, Programme.ncd},
        isChildVisitEligible: false,
        isMale: false,
      );
      expect(result, {Programme.anc, Programme.ncd});
    });
  });

  group('ProgrammeGridSync.withoutMaternalIfMale', () {
    test('strips ANC/PNC/PW/FP for males only', () {
      final input = {
        Programme.anc,
        Programme.pnc,
        Programme.pw,
        Programme.familyPlanning,
        Programme.ncd,
      };
      expect(
        ProgrammeGridSync.withoutMaternalIfMale(input, isMale: true),
        {Programme.ncd},
      );
      expect(
        ProgrammeGridSync.withoutMaternalIfMale(input, isMale: false),
        input,
      );
    });
  });

  group('ProgrammeGridSync.applyDeliverySelected', () {
    test('clears only ANC and PW; keeps NCD and optional PNC', () {
      final next = ProgrammeGridSync.applyDeliverySelected(
        selected: {Programme.anc, Programme.pw, Programme.ncd, Programme.pnc},
        dismissedBySk: const {},
      );
      expect(next.selected, {Programme.ncd, Programme.pnc});
      expect(next.dismissedBySk, {Programme.anc, Programme.pw});
    });
  });

  group('ProgrammeGridSync.withoutPncUnlessPostpartum', () {
    test('keeps PNC when postpartum', () {
      expect(
        ProgrammeGridSync.withoutPncUnlessPostpartum(
          {Programme.pnc, Programme.ncd},
          isPostpartum: true,
        ),
        {Programme.pnc, Programme.ncd},
      );
    });

    test('keeps PNC on a delivery visit', () {
      expect(
        ProgrammeGridSync.withoutPncUnlessPostpartum(
          {Programme.pnc},
          isPostpartum: false,
          isDeliveryVisit: true,
        ),
        {Programme.pnc},
      );
    });

    test('keeps PNC when PO can be recorded (symptom path)', () {
      expect(
        ProgrammeGridSync.withoutPncUnlessPostpartum(
          {Programme.pnc, Programme.anc},
          isPostpartum: false,
          pncEligibleForActivation: true,
        ),
        {Programme.pnc, Programme.anc},
      );
    });

    test('strips PNC when not postpartum and PO not recordable', () {
      expect(
        ProgrammeGridSync.withoutPncUnlessPostpartum(
          {Programme.pnc, Programme.ncd},
          isPostpartum: false,
        ),
        {Programme.ncd},
      );
    });
  });

  group('ProgrammeGridSync.shouldAutoEnableDeliveryForPnc', () {
    test('true when PNC selected and not postpartum', () {
      expect(
        ProgrammeGridSync.shouldAutoEnableDeliveryForPnc(
          hasPnc: true,
          isPostpartum: false,
        ),
        isTrue,
      );
    });

    test('false when postpartum (PO already on record)', () {
      expect(
        ProgrammeGridSync.shouldAutoEnableDeliveryForPnc(
          hasPnc: true,
          isPostpartum: true,
        ),
        isFalse,
      );
    });
  });

  // ===========================================================================
  // Regression: when an open pregnancy episode DOES exist, Pregnancy Outcome
  // must not be selectable based on the legacy `isPregnant` flag alone.
  // Previously the card's lock only checked that flag (derived from synced
  // pregnancyFacts / enrolled programmes / a raw JSON flag — see
  // PatientContextBuilder), independent of PregnancyEpisodeDao's own
  // open-episode row. A patient could be flagged pregnant by a stale legacy
  // signal with no actual PW registration, and Pregnancy Outcome would still
  // show as available — offering to record the outcome of a pregnancy that
  // was never formally registered. Found via manual device testing: "Patient
  // P1 is not registered for PW, still Pregnancy Outcome is showing."
  //
  // Deliberately narrower than the original fix: when NO episode exists at
  // all, Outcome is now allowed regardless of `isPregnant` — direct entry for
  // an SK reaching a household after the child is already born, with no
  // prior PW/ANC visit. See the two tests below with `hasOpenPregnancyEpisode:
  // false` — they now expect `isFalse`, not a regression of the bug above.
  // ===========================================================================
  group('ProgrammeGridSync.isPregnancyOutcomeLocked', () {
    test('unlocked when no relevant obstetric row (Spice direct entry)', () {
      expect(
        ProgrammeGridSync.isPregnancyOutcomeLocked(
          isPostpartumFromContext: false,
          relevantObstetric: null,
        ),
        isFalse,
      );
    });

    test('unlocked during active relevant pregnancy', () {
      final now = DateTime(2026, 6, 15);
      final row = PregnancySnapshotRow(
        patientId: 'p1',
        facts: PregnancyFacts.empty,
        lmpDate: now.subtract(const Duration(days: 100)).millisecondsSinceEpoch,
        eddDate: now.add(const Duration(days: 100)).millisecondsSinceEpoch,
      );
      expect(
        ProgrammeGridSync.isPregnancyOutcomeLocked(
          isPostpartumFromContext: false,
          relevantObstetric: row,
          now: now,
        ),
        isFalse,
      );
    });

    test('locked when postpartum from patient context', () {
      expect(
        ProgrammeGridSync.isPregnancyOutcomeLocked(
          isPostpartumFromContext: true,
          relevantObstetric: null,
        ),
        isTrue,
      );
    });
  });

  group('ProgrammeGridSync.isAncGridLocked', () {
    test('locked when postpartum regardless of PW gate or revisit', () {
      expect(
        ProgrammeGridSync.isAncGridLocked(
          isPostpartum: true,
          isPwGateOpen: true,
          isDeliveryVisit: false,
          ancRevisitTooSoon: false,
        ),
        isTrue,
      );
    });

    test('unlocked when pregnant, PW gate open, and revisit elapsed', () {
      expect(
        ProgrammeGridSync.isAncGridLocked(
          isPostpartum: false,
          isPwGateOpen: true,
          isDeliveryVisit: false,
          ancRevisitTooSoon: false,
        ),
        isFalse,
      );
    });

    test('locked when PW gate not open', () {
      expect(
        ProgrammeGridSync.isAncGridLocked(
          isPostpartum: false,
          isPwGateOpen: false,
          isDeliveryVisit: false,
          ancRevisitTooSoon: false,
        ),
        isTrue,
      );
    });

    test('locked when stored LMP is under the 6-week threshold', () {
      expect(
        ProgrammeGridSync.isAncGridLocked(
          isPostpartum: false,
          isPwGateOpen: true,
          isDeliveryVisit: false,
          ancRevisitTooSoon: false,
          ancEarlyLmpBlocked: true,
        ),
        isTrue,
      );
    });

    test('locked on delivery visit or within revisit interval', () {
      expect(
        ProgrammeGridSync.isAncGridLocked(
          isPostpartum: false,
          isPwGateOpen: true,
          isDeliveryVisit: true,
          ancRevisitTooSoon: false,
        ),
        isTrue,
      );
      expect(
        ProgrammeGridSync.isAncGridLocked(
          isPostpartum: false,
          isPwGateOpen: true,
          isDeliveryVisit: false,
          ancRevisitTooSoon: true,
        ),
        isTrue,
      );
    });
  });
}
