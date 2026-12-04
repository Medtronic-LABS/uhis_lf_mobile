import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/clinical/guidelines/guideline_models.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/immunisation/epi_visit_summary.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_repository.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_offline_naba_composer.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_pointer_selector.dart';
import 'package:uhis_next/features/visit/naba/offline/offline_naba_plan_merger.dart';
import 'package:uhis_next/features/visit/naba/offline/offline_naba_service.dart';
import 'package:uhis_next/features/visit/naba/rule_based/rule_based_naba_builder.dart';
import 'package:uhis_next/features/visit/naba/rule_based/rule_based_naba_input.dart';

class _FakePacks implements GuidelinePackRepository {
  _FakePacks(this.pack);
  final GuidelinePack pack;

  @override
  Future<GuidelinePack?> packFor(String programme) async => pack;
}

const _overdue = EpiVisitSummary(
  overdueCount: 1,
  overdueVaccineNames: ['Penta 1'],
  overdueVaccineCodes: ['penta1'],
  currentMilestoneLabel: '6 Weeks',
  currentMilestoneKey: '6w',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadTranslations);
  final golden =
      jsonDecode(
            File(
              'test/fixtures/naba/offline_golden_v1.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final pack = GuidelinePack.fromJson({
    ...(golden['pack'] as Map<String, dynamic>),
    'scopes': golden['scopes'],
  });
  final now = DateTime.utc(2026, 12, 1, 8);
  final savedLanguage = AppLocale.current;
  setUp(() => AppLocale.current = AppLanguage.english);
  tearDown(() => AppLocale.current = savedLanguage);

  Future<OfflineNabaResult> ancPlan({bool referred = false}) async =>
      (await OfflineNabaService(
        _FakePacks(pack),
        const [AncPointerSelector()],
        AncOfflineNabaComposer(now: () => now),
        log: (_) {},
      ).generate(
        NabaRequest(
          requestId: 'v1',
          patientId: 'p',
          appLanguage: 'en',
          gestationalWeeks: 20,
          activeProgrammes: const ['ANC'],
          isReferred: referred,
          referralReason: referred ? 'reason text' : null,
          assessments: const [
            NabaReferralAssessment(assessmentType: 'ANC', referralInputs: {}),
          ],
        ),
      ))!;

  RuleBasedNabaBuilder builder({
    Set<Programme> programmes = const {Programme.anc},
    List<String> types = const [],
    Programme primary = Programme.pw,
    EpiVisitSummary? epi,
    bool referral = false,
  }) => RuleBasedNabaBuilder(
    RuleBasedNabaInput(
      visitId: 'v1',
      confirmedProgrammes: programmes,
      primaryProgramme: primary,
      submittedAssessmentTypes: types,
      gestationalWeeks: 20,
      epiVisitSummary: epi,
      referralRecommended: referral,
      referralReason: 'reason text',
    ),
    now: () => now,
  );

  const merger = OfflineNabaPlanMerger();

  List<String> nonEmpty(String? t) => [
    for (final l in (t ?? '').split('\n'))
      if (l.trim().isNotEmpty) l.trim(),
  ];

  group('ANC only', () {
    test('the offline plan is returned unchanged', () async {
      final ancR = await ancPlan(referred: true);
      final anc = ancR.response;
      final r = merger.merge(ancR, builder(referral: true));
      expect(identical(r, anc), isTrue);
    });
  });

  group('ANC + NCD', () {
    test('ANC guideline lines first, then NCD template lines', () async {
      final ancR = await ancPlan();
      final anc = ancR.response;
      final r = merger.merge(
        ancR,
        builder(programmes: {Programme.anc, Programme.ncd}),
      );
      expect(r.nextActions.take(anc.nextActions.length).map((a) => a.action), [
        for (final a in anc.nextActions) a.action,
      ]);
      expect(
        r.nextActions.skip(anc.nextActions.length).map((a) => a.action),
        contains(VisitFlowStrings.ncdAction1),
      );
      expect(r.counselling.take(anc.counselling.length), anc.counselling);
      expect(r.counselling, contains(VisitFlowStrings.ncdCounselling1));
      expect(r.followUp.map((f) => f.programme), contains('NCD'));
      expect(r.followUp.length, anc.followUp.length + 1);
      expect(r.followUp.first.activity, anc.followUp.first.activity);
    });

    test('response-level fields come from the ANC guideline result', () async {
      final ancR = await ancPlan();
      final anc = ancR.response;
      final r = merger.merge(
        ancR,
        builder(programmes: {Programme.anc, Programme.ncd}),
      );
      expect(r.modelVersion, NabaModelVersion.offlineGuideline);
      expect(r.provisional, isTrue);
      expect(
        r.guidelinePacks.single.packVersion,
        anc.guidelinePacks.single.packVersion,
      );
      expect(
        r.trimesterChecklist?.pointerIds,
        anc.trimesterChecklist?.pointerIds,
      );
      expect(r.rationale.guidelineIds, anc.rationale.guidelineIds);
      expect(r.rationale.modelVersion, NabaModelVersion.offlineGuideline);
      expect(r.dangerSigns, anc.dangerSigns);
    });

    test(
      'citations are aligned per line; template lines cite nothing',
      () async {
        final ancR = await ancPlan();
        final anc = ancR.response;
        final r = merger.merge(
          ancR,
          builder(programmes: {Programme.anc, Programme.ncd}),
        );
        final c = r.citations;
        expect(c['next_actions']!.length, r.nextActions.length);
        expect(c['counselling']!.length, r.counselling.length);
        expect(c['follow_up']!.length, r.followUp.length);
        expect(
          c['whatsapp_summary']!.length,
          nonEmpty(r.whatsappSummary).length,
        );
        expect(
          c['next_actions']!.take(anc.nextActions.length),
          anc.citations['next_actions'],
        );
        expect(
          c['next_actions']!
              .skip(anc.nextActions.length)
              .every((e) => e.isEmpty),
          isTrue,
        );
        expect(
          c['counselling']!
              .skip(anc.counselling.length)
              .every((e) => e.isEmpty),
          isTrue,
        );
        expect(c['danger_signs'], anc.citations['danger_signs']);
        final ncdHeader = nonEmpty(r.whatsappSummary).indexOf(
          AppLocale.runAs(
            AppLanguage.bangla,
            () => VisitFlowStrings.whatsappNcdHeader,
          ),
        );
        expect(ncdHeader, greaterThan(0));
        expect(c['whatsapp_summary']![ncdHeader], isEmpty);
        expect(
          c['whatsapp_summary']!.any((e) => e.isNotEmpty),
          isTrue,
          reason: 'ANC guideline lines keep their citations',
        );
      },
    );

    test(
      'family message is entirely Bangla, whatever the app language',
      () async {
        final ancR = await ancPlan();
        final r = merger.merge(
          ancR,
          builder(programmes: {Programme.anc, Programme.ncd}),
        );
        final bn = AppLocale.runAs(
          AppLanguage.bangla,
          () => [
            VisitFlowStrings.whatsappGreeting,
            VisitFlowStrings.whatsappNcdHeader,
            VisitFlowStrings.whatsappNcdBullet1,
            VisitFlowStrings.whatsappClosing,
          ],
        );
        for (final l in bn) {
          expect(r.whatsappSummary, contains(l));
        }
        expect(
          r.whatsappSummary,
          isNot(contains(VisitFlowStrings.whatsappNcdHeader)),
        );
        expect(
          r.whatsappSummary,
          isNot(contains(VisitFlowStrings.whatsappGreeting)),
        );
        expect(AppLocale.current, AppLanguage.english);
      },
    );

    test('SK-facing template lines stay in the app language', () async {
      final r = merger.merge(
        await ancPlan(),
        builder(programmes: {Programme.anc, Programme.ncd}),
      );
      expect(r.counselling, contains(VisitFlowStrings.ncdCounselling1));
    });

    test('the no-actions fallback is not added', () async {
      final r = merger.merge(
        await ancPlan(),
        builder(programmes: {Programme.anc, Programme.ncd}),
      );
      expect(
        r.nextActions.map((a) => a.action),
        isNot(contains(VisitFlowStrings.noActionsFallback)),
      );
    });

    test('referral keeps the guideline id and the Step 2 reason', () async {
      final ancR = await ancPlan(referred: true);
      final anc = ancR.response;
      final r = merger.merge(
        ancR,
        builder(programmes: {Programme.anc, Programme.ncd}, referral: true),
      );
      expect(r.referralRecommendation, same(anc.referralRecommendation));
    });
  });

  test(
    'the ANC family-message lines survive the merge, cited as before',
    () async {
      final ancR = await ancPlan(referred: true);
      final anc = ancR.response;
      final r = merger.merge(
        ancR,
        builder(programmes: {Programme.anc, Programme.ncd}, referral: true),
      );
      final ancLines = nonEmpty(anc.whatsappSummary);
      final merged = nonEmpty(r.whatsappSummary);
      final cited = anc.citations['whatsapp_summary']!;
      // Greeting + ANC block (everything before the referral warning and closing).
      final frameTail = AppLocale.runAs(
        AppLanguage.bangla,
        () =>
            nonEmpty(VisitFlowStrings.whatsappReferralWarning).length +
            nonEmpty(VisitFlowStrings.whatsappClosing).length,
      );
      final head = ancLines.length - frameTail;
      expect(merged.take(head), ancLines.take(head));
      expect(r.citations['whatsapp_summary']!.take(head), cited.take(head));
      expect(
        merged
            .where(
              (l) =>
                  l ==
                  nonEmpty(
                    AppLocale.runAs(
                      AppLanguage.bangla,
                      () => VisitFlowStrings.whatsappReferralWarning,
                    ),
                  ).first,
            )
            .length,
        1,
      );
    },
  );

  group('mixed visit framing and citations', () {
    final mixed = {Programme.anc, Programme.ncd};

    List<String> bn(List<String> Function() read) =>
        AppLocale.runAs(AppLanguage.bangla, read);

    for (final referred in [false, true]) {
      test('referred=$referred: greeting and closing appear once', () async {
        final r = merger.merge(
          await ancPlan(referred: referred),
          builder(programmes: mixed, referral: referred),
        );
        final lines = nonEmpty(r.whatsappSummary);
        final greeting = bn(() => nonEmpty(VisitFlowStrings.whatsappGreeting));
        final closing = bn(() => nonEmpty(VisitFlowStrings.whatsappClosing));
        expect(lines.take(greeting.length), greeting);
        expect(lines.skip(lines.length - closing.length), closing);
        for (final l in [...greeting, ...closing]) {
          expect(lines.where((x) => x == l).length, 1, reason: l);
        }
      });

      test(
        'referred=$referred: one citation row per line, every field',
        () async {
          final r = merger.merge(
            await ancPlan(referred: referred),
            builder(programmes: mixed, referral: referred),
          );
          final c = r.citations;
          expect(c['next_actions']!.length, r.nextActions.length);
          expect(c['counselling']!.length, r.counselling.length);
          expect(c['follow_up']!.length, r.followUp.length);
          expect(
            c['whatsapp_summary']!.length,
            nonEmpty(r.whatsappSummary).length,
          );
          expect(c['danger_signs']!.length, r.dangerSigns.length);
          expect(
            c['referral_recommendation']!.length,
            r.referralRecommendation == null ? 0 : 1,
          );
        },
      );
    }

    test(
      'a not-referred visit keeps the ANC block content and cites',
      () async {
        final anc = await ancPlan();
        final r = merger.merge(anc, builder(programmes: mixed));
        final merged = nonEmpty(r.whatsappSummary);
        final block = [
          for (final l in anc.ancSection.familyLines)
            if (l.value.isNotEmpty) l,
        ];
        expect(block, isNotEmpty);
        final start = merged.indexOf(block.first.value);
        expect(start, greaterThan(0));
        expect(merged.skip(start).take(block.length), [
          for (final l in block) l.value,
        ]);
        expect(
          r.citations['whatsapp_summary']!.skip(start).take(block.length),
          [for (final l in block) l.ids],
        );
        expect(
          merged,
          isNot(
            contains(
              bn(
                () => nonEmpty(VisitFlowStrings.whatsappReferralWarning),
              ).first,
            ),
          ),
        );
      },
    );

    test('a template-only referral has no guideline citation', () async {
      final anc = await ancPlan();
      expect(anc.response.referralRecommendation, isNull);
      final r = merger.merge(anc, builder(programmes: mixed, referral: true));
      expect(r.referralRecommendation, isNotNull);
      expect(r.citations['referral_recommendation'], [isEmpty]);
    });
  });

  test('ANC + EPI adds the EPI section', () async {
    final r = merger.merge(
      await ancPlan(),
      builder(programmes: {Programme.anc, Programme.epi}, epi: _overdue),
    );
    expect(r.nextActions.map((a) => a.programme), containsAll(['ANC', 'EPI']));
    expect(r.followUp.map((f) => f.programme), contains('EPI'));
  });

  test('ANC + PNC (child) adds the PNC section', () async {
    final r = merger.merge(
      await ancPlan(),
      builder(programmes: {Programme.anc, Programme.pnc}),
    );
    expect(r.nextActions.map((a) => a.programme), containsAll(['ANC', 'PNC']));
  });

  group('template only, no ANC content', () {
    test('pregnancy-outcome-only visit', () async {
      final b = builder(types: ['PREGNANCYOUTCOME']);
      final r = merger.merge(await ancPlan(), b);
      expect(r.modelVersion, NabaModelVersion.ruleBasedFallback);
      expect(r.guidelinePacks, isEmpty);
      expect(r.citations, isEmpty);
      expect(r.whatsappSummary, b.build().whatsappSummary);
      expect(
        r.whatsappSummary,
        isNot(contains(VisitFlowStrings.whatsappAncHeader)),
      );
      expect(r.nextActions.map((a) => a.programme), isNot(contains('ANC')));
    });

    test('pregnancy outcome + PNC mother gets the PNC template', () async {
      final r = merger.merge(
        await ancPlan(),
        builder(types: ['PREGNANCYOUTCOME', 'PNC_MOTHER']),
      );
      expect(r.modelVersion, NabaModelVersion.ruleBasedFallback);
      expect(r.nextActions.map((a) => a.programme), contains('PNC'));
      expect(r.nextActions.map((a) => a.programme), isNot(contains('ANC')));
    });

    test('NCD-only visit', () async {
      final b = builder(programmes: {Programme.ncd});
      final r = merger.merge(await ancPlan(), b);
      expect(r.modelVersion, NabaModelVersion.ruleBasedFallback);
      expect(r.nextActions.map((a) => a.action), [
        for (final a in b.build().nextActions) a.action,
      ]);
    });
  });
}
