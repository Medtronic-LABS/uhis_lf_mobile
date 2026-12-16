import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/i18n/app_date_format.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';
import 'package:uhis_next/features/visit/forms/unified_section_rules.dart';

import '../../../helpers/fake_form_deps.dart';

/// PW registration (`PWPROFILE`) against Spice's
/// AssessmentPregnantWomenRegistrationFragment / pregnancy_woman_profile.json
/// and the UHIS fixtures 02 / 14 / 15 (LEAP-281).
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // An LMP change formats the EDD with the app's date formats.
    await AppDateFormat.ensureInitialised();
  });

  String daysAgo(int days) => DateTime.now()
      .subtract(Duration(days: days))
      .toIso8601String()
      .substring(0, 10);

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
    List<String> savable(List<String> active, String? lmp) =>
        FieldVisibilityRules.savableFormTypes(
          activeFormTypes: active,
          data: CanonicalVisitData({'lmp': ?lmp}),
        );

    test('PW and ANC are not saved; other programmes are', () {
      expect(savable(['pwProfile', 'anc', 'ncd'], daysAgo(21)), ['ncd']);
    });

    test('an LMP of 6 weeks or more saves everything', () {
      expect(
        savable(['pwProfile', 'anc', 'ncd'], daysAgo(42)),
        ['pwProfile', 'anc', 'ncd'],
      );
    });

    test('an LMP only matters when PW or ANC is on the visit', () {
      // Review: the old flag was set from any LMP in the data.
      expect(savable(['ncd'], daysAgo(21)), ['ncd']);
      expect(savable(['pwProfile', 'anc'], null), ['pwProfile', 'anc']);
    });

    test('the PW section is still drawn so the LMP stays editable', () {
      expect(
        FieldVisibilityRules.effectiveActiveFormTypes(
          activeFormTypes: const ['pwProfile', 'anc'],
          data: CanonicalVisitData({'lmp': daysAgo(21)}),
        ),
        contains('pwProfile'),
      );
    });

    // High enough for ANC (and NCD) to refer on its own.
    void severeBp(dynamic n) => n
      ..updateField('systolic', 165)
      ..updateField('diastolic', 112);

    test('a too-early ANC raises no referral (Step 3, other assessments)', () {
      // Review #1: LMP 3 weeks + high BP used to refer via ANC although
      // ANC was never saved, and FP went out referred with ANC's reasons.
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['pwProfile', 'anc', 'family_planning'],
      );
      n.updateField('lmp', daysAgo(21));
      severeBp(n);

      final (referred, reasons, referredBy) = n.computeReferralForTesting();
      expect(referred, isFalse);
      expect(reasons, isEmpty);
      expect(referredBy, isEmpty);
    });

    test('with a valid LMP the same visit refers, owned by ANC', () {
      // Review #6: the local referral is filed under the programme that
      // raised it, not the first assessment saved (e.g. FAMILY_PLANNING).
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['pwProfile', 'anc', 'family_planning'],
      );
      n.updateField('lmp', daysAgo(14 * 7));
      severeBp(n);

      final (referred, _, referredBy) = n.computeReferralForTesting();
      expect(referred, isTrue);
      expect(referredBy, {'ANC'});
    });

    test('NABA gets no PW or ANC for a too-early pregnancy', () {
      // Review #2: the AI recommendation and counselling were written for
      // a pregnancy that was never registered.
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['pwProfile', 'anc', 'ncd'],
      );
      n.updateField('lmp', daysAgo(21));
      severeBp(n);

      final types = n
          .buildNabaReferralAssessmentsForTesting(isNcdFollowUp: false)
          .map((a) => a.assessmentType);
      expect(types, isNot(contains('PWPROFILE')));
      expect(types, isNot(contains('ANC')));
      expect(types, contains('NCD'));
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
