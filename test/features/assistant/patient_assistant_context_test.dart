import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/assistant/patient_assistant_context.dart';
import 'package:uhis_next/features/patient/member_detail_repository.dart';
import 'package:uhis_next/features/visit/immunisation/epi_schedule_engine.dart';

/// The patient assistant answers only from what this builder sends, so a
/// field missing here reads to the SK as "not enough information".
void main() {
  MemberAssessment visit(
    String type,
    DateTime date, [
    Map<String, dynamic> raw = const {},
  ]) =>
      MemberAssessment(id: '$type-$date', type: type, date: date, rawJson: raw);

  /// The `{kind, raw}` envelope AssessmentDao rows arrive in.
  Map<String, dynamic> envelope(String kind, Map<String, dynamic> details) =>
      {'kind': kind, 'raw': jsonEncode(details)};

  group('encounterSummary', () {
    test('keeps the existing vitals and NCD fields', () {
      final s = PatientAssistantContext.encounterSummary(visit(
        'NCD',
        DateTime(2026, 3, 4),
        {'observations': {'bp': '150/95', 'bg': '7.2', 'bgType': 'FBS'}},
      ));
      expect(s['date'], '2026-03-04');
      expect(s['type'], 'NCD');
      expect(s['bp'], '150/95');
      expect(s['bloodGlucose'], '7.2');
      expect(s['glucoseType'], 'FBS');
    });

    test('sends the NCD history conditions shown on the visit sheet', () {
      // A synced NCD enrollment row: the sheet shows these as Yes / No.
      final s = PatientAssistantContext.encounterSummary(visit(
        'ENROLLMENT',
        DateTime(2026, 12, 28),
        {
          'observations': {
            'heartAttack': 'Yes',
            'stroke': 'Yes',
            'kidneyDisease': 'Yes',
            'copd': 'No',
            'ncdSymptomsMedication': 'Yes',
            'cvdRisk': '12',
          },
        },
      ));
      expect(s['heartAttack'], 'Yes');
      expect(s['stroke'], 'Yes');
      expect(s['kidneyDisease'], 'Yes');
      expect(s['copd'], 'No');
      expect(s['takingNcdMedication'], 'Yes');
      expect(s['cvdRisk'], '12');
    });

    test('sends height alongside weight', () {
      final s = PatientAssistantContext.encounterSummary(visit(
        'ANC',
        DateTime(2026, 12, 21),
        envelope('ANC', {'weight': 46, 'height': 152}),
      ));
      expect(s['weight'], '46');
      expect(s['height'], '152');
    });

    test('reads a stored pregnancy profile row', () {
      // The shape LocalAssessmentDao stores for a PWPROFILE visit.
      final s = PatientAssistantContext.encounterSummary(visit(
        'PWPROFILE',
        DateTime(2026, 11, 18),
        envelope('PWPROFILE', {
          'pwProfile': {
            'pregnancyDetailsAndHistory': {
              'lmp': '2026-08-01T00:00:00+00:00',
              'gravida': 2.0,
              'parity': 1.0,
              'livingChildren': 1.0,
            },
          },
        }),
      ));
      expect(s['lmp'], '2026-08-01');
      expect(s['gravida'], '2.0');
      expect(s['parity'], '1.0');
      expect(s['livingChildren'], '1.0');
    });

    test('reads a synced pregnancy profile from history observations', () {
      final s = PatientAssistantContext.encounterSummary(visit(
        'PWPROFILE',
        DateTime(2026, 11, 18),
        {
          'observations': {
            'lastMenstrualPeriod': '2026-08-01',
            'estimatedDeliveryDate': '2027-05-08',
            'gestationalAge': '15',
            'gravida': '2',
            'parity': '1',
            'numberOfLivingChildren': '1',
          },
        },
      ));
      expect(s['lmp'], '2026-08-01');
      expect(s['edd'], '2027-05-08');
      expect(s['gestationalWeeks'], '15');
      expect(s['gravida'], '2');
      expect(s['parity'], '1');
      expect(s['livingChildren'], '1');
    });

    test('reads gestational age from an ANC visit', () {
      final stored = PatientAssistantContext.encounterSummary(visit(
        'ANC',
        DateTime(2026, 12, 21),
        envelope('ANC', {'gestationalWeeks': 20}),
      ));
      final synced = PatientAssistantContext.encounterSummary(visit(
        'ANC',
        DateTime(2026, 12, 21),
        {'observations': {'gestationalAge': '20'}},
      ));
      expect(stored['gestationalWeeks'], '20');
      expect(synced['gestationalWeeks'], '20');
    });

    test('turns an epoch-millisecond LMP into a date', () {
      final lmp = DateTime(2026, 8, 1).millisecondsSinceEpoch;
      final s = PatientAssistantContext.encounterSummary(visit(
        'PWPROFILE',
        DateTime(2026, 11, 18),
        {'observations': {'lastMenstrualPeriod': lmp}},
      ));
      expect(s['lmp'], '2026-08-01');
    });

    test('reads eye-care fields from the nested eyeCare group', () {
      final s = PatientAssistantContext.encounterSummary(visit(
        'EYE_CARE',
        DateTime(2026, 5, 1),
        envelope('EYE_CARE', {
          'eyeCare': {
            'eyeTestOutcomes': ['nearVision', 'distanceVision'],
            'glassPower': '+1.5',
            'haveTheGlassesBeenSold': 'Yes',
            'typeOfGlass': 'reading',
            'referPlace': 'Upazila clinic',
          },
          'generalInformation': <String, dynamic>{},
        }),
      ));
      expect(s['glassPower'], '+1.5');
      expect(s['glassesSold'], 'Yes');
      expect(s['typeOfGlass'], 'reading');
      expect(s['eyeTestOutcome'], 'nearVision, distanceVision');
      expect(s['referredTo'], 'Upazila clinic');
    });

    test('reads cataract fields from the nested cataract group', () {
      final s = PatientAssistantContext.encounterSummary(visit(
        'CATARACT',
        DateTime(2026, 5, 2),
        {
          'assessmentDetails': {
            'cataract': {
              'glassPower': '-2.0',
              'patientReferredForOperation': 'Yes',
              'operationName': ['phaco'],
            },
          },
        },
      ));
      expect(s['glassPower'], '-2.0');
      expect(s['referredForOperation'], 'Yes');
      expect(s['operationName'], 'phaco');
    });

    test('reads delivery details and outcome status from a wrapped outcome', () {
      final s = PatientAssistantContext.encounterSummary(visit(
        'PREGNANCY_OUTCOME',
        DateTime(2026, 6, 10),
        envelope('PREGNANCY_OUTCOME', {
          'pregnancyOutcome': {
            'deliveryOutcomes': {
              'deliveryOutcome': 'delivery',
              'modeOfDelivery': 'cesareanSection',
              'dateOfDelivery': '2026-06-09',
              'placeOfDelivery': 'facility',
              'liveBirthNumbers': 1,
              'stillbirthNumbers': 0,
            },
            'newbornDetails': [
              {'isBabyAlive': 'Yes'},
            ],
          },
        }),
      ));
      expect(s['modeOfDelivery'], 'cesareanSection');
      expect(s['dateOfDelivery'], '2026-06-09');
      expect(s['placeOfDelivery'], 'facility');
      expect(s['liveBirths'], '1');
      expect(s['stillbirths'], '0');
      expect(s['pregnancyOutcome'], 'delivery');
      expect(s['deliveryOutcomeStatus'], ['C_SECTION', 'LIVE_BIRTH']);
    });

    test('reads mode of delivery from flat history observations', () {
      final s = PatientAssistantContext.encounterSummary(visit(
        'PNC_MOTHER',
        DateTime(2026, 6, 20),
        {'observations': {'modeOfDelivery': 'Normal', 'pncVisitNumber': '1'}},
      ));
      expect(s['modeOfDelivery'], 'Normal');
      expect(s['pncVisitNumber'], '1');
      expect(s.containsKey('deliveryOutcomeStatus'), isFalse);
    });

    test('a null abortion key is not reported as an abortion', () {
      final s = PatientAssistantContext.encounterSummary(visit(
        'PREGNANCY_OUTCOME',
        DateTime(2026, 6, 10),
        {
          'deliveryOutcomes': {'modeOfDelivery': 'normalDelivery'},
          'abortion': null,
        },
      ));
      expect(s['deliveryOutcomeStatus'], ['NORMAL_DELIVERY']);
    });

    test('omits empty values', () {
      final s = PatientAssistantContext.encounterSummary(visit(
        'NCD',
        DateTime(2026, 1, 1),
        {'observations': {'bp': ' ', 'glassPower': null}},
      ));
      expect(s.keys, unorderedEquals(['date', 'type']));
    });
  });

  group('selectEncounters', () {
    test('keeps the newest five plus the newest visit of each older type', () {
      final newestFirst = [
        for (var i = 0; i < 6; i++) visit('NCD', DateTime(2026, 12, 20 - i)),
        visit('EYE_CARE', DateTime(2026, 6, 1)),
        visit('Eye Care', DateTime(2026, 5, 1)),
        visit('PREGNANCY_OUTCOME', DateTime(2026, 4, 1)),
      ];
      final picked = PatientAssistantContext.selectEncounters(newestFirst);
      expect(picked.map((a) => a.type), [
        'NCD', 'NCD', 'NCD', 'NCD', 'NCD', // newest five
        'EYE_CARE', // newest eye-care; the older one is the same type
        'PREGNANCY_OUTCOME',
      ]);
    });

    test('returns every visit when there are five or fewer', () {
      final few = [
        visit('ANC', DateTime(2026, 3, 1)),
        visit('ANC', DateTime(2026, 2, 1)),
      ];
      expect(PatientAssistantContext.selectEncounters(few), few);
    });
  });

  group('immunisations', () {
    VaccineEntry dose(
      String display,
      VaccineStatus status, {
      DateTime? given,
      String? missedReason,
    }) =>
        VaccineEntry(
          code: display.toUpperCase(),
          display: display,
          category: '',
          description: '',
          route: '',
          cardGroup: 0,
          scheduledDate: DateTime(2026, 2, 1),
          givenDate: given,
          status: status,
          missedReason: missedReason,
        );

    test('lists given, missed and pending doses with their dates', () {
      final list = PatientAssistantContext.immunisations([
        VaccineMilestone(
          label: '6 Weeks',
          scheduledDate: DateTime(2026, 2, 1),
          offsetType: 'week',
          offsetValue: 6,
          vaccines: [
            dose('Penta-1', VaccineStatus.completed, given: DateTime(2026, 2, 3)),
            dose('OPV-1', VaccineStatus.missed, missedReason: 'Child sick'),
            dose('PCV-1', VaccineStatus.notYetDue),
          ],
        ),
      ]);
      expect(list, [
        {
          'vaccine': 'Penta-1',
          'status': 'completed',
          'scheduledDate': '2026-02-01',
          'givenDate': '2026-02-03',
        },
        {
          'vaccine': 'OPV-1',
          'status': 'missed',
          'scheduledDate': '2026-02-01',
          'missedReason': 'Child sick',
        },
        {
          'vaccine': 'PCV-1',
          'status': 'notYetDue',
          'scheduledDate': '2026-02-01',
        },
      ]);
    });

    test('flags a past-due dose as overdue', () {
      final list = PatientAssistantContext.immunisations([
        VaccineMilestone(
          label: 'Birth',
          scheduledDate: DateTime(2020, 1, 1),
          offsetType: 'day',
          offsetValue: 0,
          vaccines: [
            VaccineEntry(
              code: 'BCG',
              display: 'BCG',
              category: '',
              description: '',
              route: '',
              cardGroup: 0,
              scheduledDate: DateTime(2020, 1, 1),
              status: VaccineStatus.dueNow,
            ),
          ],
        ),
      ]);
      expect(list.single['overdue'], isTrue);
    });
  });
}
