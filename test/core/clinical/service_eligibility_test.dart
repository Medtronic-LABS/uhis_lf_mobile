import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/clinical/service_eligibility.dart';

void main() {
  group('hasAnyEligibleProgramme', () {
    test('unknown age fails open (does not block)', () {
      expect(hasAnyEligibleProgramme(ageYears: null), isTrue);
    });

    test('under-3 is eligible (vaccination/IMCI, conservative approximation of the 25-month cutoff)', () {
      expect(hasAnyEligibleProgramme(ageYears: 0), isTrue);
      expect(hasAnyEligibleProgramme(ageYears: 2), isTrue);
    });

    test('ages 3-14 are the eligibility gap', () {
      expect(hasAnyEligibleProgramme(ageYears: 3), isFalse);
      expect(hasAnyEligibleProgramme(ageYears: 10), isFalse);
      expect(hasAnyEligibleProgramme(ageYears: 14), isFalse);
    });

    test('15+ is eligible (ANC/PNC/FP/PW/NCD/TB)', () {
      expect(hasAnyEligibleProgramme(ageYears: 15), isTrue);
      expect(hasAnyEligibleProgramme(ageYears: 18), isTrue);
      expect(hasAnyEligibleProgramme(ageYears: 60), isTrue);
    });
  });

  group('startCheckupGate (LEAP-312 Communicable Diseases)', () {
    StartCheckupGate gate(
      int age, {
      bool visible = true,
      bool ticked = false,
    }) =>
        startCheckupGate(
          ageYears: age,
          communicableDiseasesVisible: visible,
          communicableDiseasesSelected: ticked,
        );

    test('a 3-year-old with Communicable Diseases ticked can start', () {
      expect(gate(3, ticked: true), StartCheckupGate.proceed);
      expect(gate(14, ticked: true), StartCheckupGate.proceed);
    });

    test('3–14 with the card shown but not ticked: select a service', () {
      expect(gate(3), StartCheckupGate.selectService);
      expect(gate(14), StartCheckupGate.selectService);
    });

    test('3–14 after a visit today (card hidden): no eligible programmes',
        () {
      expect(gate(5, visible: false), StartCheckupGate.noEligible);
    });

    test('other ages are unchanged', () {
      expect(gate(2), StartCheckupGate.proceed);
      expect(gate(15), StartCheckupGate.proceed);
      expect(gate(40, visible: false), StartCheckupGate.proceed);
    });
  });

  group('youngChildCta', () {
    YoungChildCta cta({bool v = false, bool ch = false, bool cd = false}) =>
        youngChildCta(
          vaccination: v,
          childHealth: ch,
          communicableDiseases: cd,
        );

    test('nothing selected: disabled', () {
      expect(cta(), YoungChildCta.disabled);
    });

    test('a 12-month-old with only Communicable Diseases can start', () {
      expect(cta(cd: true), YoungChildCta.checkup);
    });

    test('Vaccination with Communicable Diseases is not vaccination-only',
        () {
      expect(cta(v: true, cd: true), YoungChildCta.checkup);
    });

    test('vaccination and child health are unchanged', () {
      expect(cta(v: true), YoungChildCta.vaccination);
      expect(cta(ch: true), YoungChildCta.checkup);
      expect(cta(v: true, ch: true), YoungChildCta.checkup);
    });
  });

  group('canStartVisit (patient page)', () {
    test('a 3-year-old can start a visit for Communicable Diseases', () {
      expect(
        canStartVisit(ageYears: 3, communicableDiseasesDoneToday: false),
        isTrue,
      );
    });

    test('3–14 after a Communicable Diseases visit today: blocked', () {
      expect(
        canStartVisit(ageYears: 3, communicableDiseasesDoneToday: true),
        isFalse,
      );
    });

    test('other ages are unchanged', () {
      expect(
        canStartVisit(ageYears: 2, communicableDiseasesDoneToday: true),
        isTrue,
      );
      expect(
        canStartVisit(ageYears: 40, communicableDiseasesDoneToday: true),
        isTrue,
      );
    });
  });
}
