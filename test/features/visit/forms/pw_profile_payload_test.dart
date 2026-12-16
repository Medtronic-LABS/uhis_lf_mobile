import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';

/// PW registration (`PWPROFILE`) against Spice's
/// AssessmentPregnantWomenRegistrationFragment / pregnancy_woman_profile.json
/// and the UHIS fixtures 02 / 14 / 15 (LEAP-281).
void main() {
  ProgrammePayload pw(Map<String, dynamic> values) =>
      UnifiedPayloadMapper.decompose(CanonicalVisitData(values), {
        'pwProfile',
      }).single;

  group('assessmentDetails', () {
    test('uses DatePicker dates and Double counts', () {
      final p = pw({
        'lmp': '2026-10-01',
        'pregnancyTest': 'Positive',
        'gravida': '3',
        'parity': 2,
        'livingChildren': '1',
        'ageOfLastChild': '2025-03-10',
      });

      expect(p.assessmentType, 'PWPROFILE');
      expect(p.details, {
        'lmp': '2026-10-01T00:00:00+00:00',
        'pregnancyTest': 'Positive',
        'gravida': 3.0,
        'parity': 2.0,
        'livingChildren': 1.0,
        'ageOfLastChild': '2025-03-10T00:00:00+00:00',
      });
    });

    test('an age typed in years becomes 1 January of that birth year', () {
      final details = pw({
        'lmp': '2026-10-01',
        'gravida': 2,
        'parity': 1,
        'livingChildren': 1,
        'ageOfLastChild': '3',
      }).details;
      expect(
        details['ageOfLastChild'],
        '${DateTime.now().year - 3}-01-01T00:00:00+00:00',
      );
    });

    test('hidden (unanswered) fields are left out, as Gson does', () {
      final details = pw({'lmp': '2026-07-05', 'gravida': 1}).details;
      expect(details, {'lmp': '2026-07-05T00:00:00+00:00', 'gravida': 1.0});
    });
  });

  group('LMP under 6 weeks ("too early")', () {
    test('drops the PW registration and ANC, keeps other programmes', () {
      const payloads = [
        ProgrammePayload(assessmentType: 'PWPROFILE', details: {}),
        ProgrammePayload(assessmentType: 'ANC', details: {}),
        ProgrammePayload(assessmentType: 'NCD', details: {}),
      ];
      expect(
        UnifiedFormNotifier.withoutTooEarlyPregnancy(
          payloads,
        ).map((p) => p.assessmentType),
        ['NCD'],
      );
    });
  });

  group('wire assessment', () {
    LocalAssessmentEntity entity({bool referred = false}) =>
        LocalAssessmentEntity(
          id: 'a1',
          referenceId: 328323,
          householdMemberLocalId: 1,
          memberId: '959762',
          householdId: '959768',
          patientId: '1',
          villageId: '204',
          assessmentType: 'PWPROFILE',
          // Stored flat, as the mapper produces it.
          assessmentDetails: jsonEncode({
            'lmp': '2026-03-29T00:00:00+00:00',
            'gravida': 1.0,
          }),
          isReferred: referred,
          referralStatus: referred ? 'Referred' : 'Recovered',
          customStatus: jsonEncode(['NORMAL_PREGNANCY']),
          pregnancyEpisodeId: 'd9bf5a20-62a5-4d39-8d1c-ab8bdd0466a5',
          createdAt: DateTime.utc(2026, 12, 15, 6, 51, 36),
        );

    test(
      'matches fixture 02: wrapped, not referred, Recovered, episode, no visit no',
      () {
        final request = entity().toApiRequest(provenance: null);
        final encounter = request['encounter'] as Map;

        expect(request['assessmentType'], 'PWPROFILE');
        expect(request['patientStatus'], 'Recovered');
        expect(request['villageId'], '204');
        expect(encounter['referred'], false);
        expect(encounter['customStatus'], ['NORMAL_PREGNANCY']);
        expect(
          encounter['pregnancyEpisodeId'],
          'd9bf5a20-62a5-4d39-8d1c-ab8bdd0466a5',
        );
        expect(encounter.containsKey('visitNumber'), isFalse);
        expect(request['assessmentDetails'], {
          'pwProfile': {
            'pregnancyDetailsAndHistory': {
              'lmp': '2026-03-29T00:00:00+00:00',
              'gravida': 1.0,
            },
          },
        });
      },
    );
  });

  test('age of last child is mandatory on the PW layout, as on Spice', () {
    final layouts =
        jsonDecode(
              File('assets/forms/layout_manifests.json').readAsStringSync(),
            )
            as List;
    final pwLayout = layouts.cast<Map>().firstWhere(
      (l) => l['formType'] == 'pwProfile',
    );
    final ref = [
      for (final s in pwLayout['sections'] as List)
        for (final r in (s as Map)['fieldRefs'] as List)
          if (r is Map && r['id'] == 'ageOfLastChild') r,
    ].single;
    expect(ref['isMandatory'], isTrue);
  });
}
