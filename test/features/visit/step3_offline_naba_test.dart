/// Step 3 widget tests for the offline NABA plan: which plan the screen shows
/// when the AI call fails, when a pack is or is not stored, and when the
/// Step 3 toggles or the build/server switches turn offline guidance off.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/api/frappe_client.dart';
import 'package:uhis_next/core/clinical/guidelines/guideline_models.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/core/preferences/ai_feature_toggles_notifier.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_repository.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/naba_plan_source.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_offline_naba_composer.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_pointer_selector.dart';
import 'package:uhis_next/features/visit/naba/offline/offline_naba_service.dart';
import 'package:uhis_next/features/visit/naba/widgets/guideline_visual_strip.dart';

import '../../helpers/step3_harness.dart';

class _Packs implements GuidelinePackRepository {
  _Packs(this.pack);
  final GuidelinePack? pack;

  @override
  Future<GuidelinePack?> packFor(String programme) async =>
      programme == 'ANC' ? pack : null;
}

void main() {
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
  final savedLanguage = AppLocale.current;

  setUp(() => AppLocale.current = AppLanguage.english);
  tearDown(() => AppLocale.current = savedLanguage);

  const down = FrappeException(FrappeErrorKind.network, 'down');
  late int onlineCalls;
  setUp(() => onlineCalls = 0);

  NabaResponse onlineResponse() => NabaResponse(
    requestId: 'v1',
    modelVersion: 'naba-spice-next-ai-1',
    generatedAt: 'now',
    rationale: const NabaRationale(
      guidelineIds: [],
      sourceObservations: [],
      modelVersion: 'naba-spice-next-ai-1',
      confidence: 0.9,
      humanReviewRequired: false,
    ),
    visitSummary: const NabaVisitSummary(
      title: 'Online title',
      summary: 'Online summary',
    ),
    counselling: const ['Online counselling line'],
    followUp: const [
      NabaFollowUpItem(activity: 'Online follow-up', timeline: 'In 1 week'),
    ],
    whatsappSummary: 'Online whatsapp',
  );

  NabaPlanSource source({
    GuidelinePack? stored,
    Object? online,
    bool buildFlag = true,
    bool serverSwitch = true,
  }) {
    final offline = OfflineNabaService(
      _Packs(stored),
      const [AncPointerSelector()],
      AncOfflineNabaComposer(),
      log: (_) {},
    );
    return NabaPlanSource(
      online: (_) async {
        onlineCalls++;
        if (online is NabaResponse) return online;
        throw online ?? down;
      },
      offline: offline.generate,
      offlineEnabled: buildFlag,
      serverOfflineEnabled: () async => serverSwitch,
    );
  }

  Future<void> pump(
    WidgetTester tester,
    NabaPlanSource planSource, {
    AiFeatureToggles? toggles,
  }) => pumpVisitFlowAtStep3(
    tester,
    planSource: planSource,
    toggles: toggles,
    gestationalWeeks: 20,
    confirmedProgrammes: {Programme.anc},
  );

  final p53 = pack.byId('ANC-5.3')!;
  final offlineBanner =
      '${ComposerStrings.offlineFallbackBannerText} · ${pack.packVersion}';
  final legacyBanner = ComposerStrings.offlineFallbackBannerText;

  // Step 3 shows the care plan as the family WhatsApp preview. The offline
  // plan writes it in Bangla, so its checklist line is the pointer's bn.
  Finder offlineLine() => find.textContaining(p53.bn!, skipOffstage: false);

  // Today's rule-based message (English here: translations are not loaded).
  Finder ruleBasedLine() => find.textContaining(
    VisitFlowStrings.whatsappAncBullet1,
    skipOffstage: false,
  );

  testWidgets('stored pack + failing AI call: the offline guideline plan', (
    tester,
  ) async {
    await pump(tester, source(stored: pack));

    expect(find.text(offlineBanner, skipOffstage: false), findsOneWidget);
    expect(offlineLine(), findsWidgets);
    // The strip hides itself when there are no visuals: it takes no space.
    final strip = find.byType(GuidelineVisualStrip, skipOffstage: false);
    expect(strip, findsOneWidget);
    expect(tester.getSize(strip), Size.zero);
    expect(ruleBasedLine(), findsNothing);
  });

  testWidgets('ANC + NCD: guideline ANC lines plus the NCD template', (
    tester,
  ) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: source(stored: pack),
      gestationalWeeks: 20,
      confirmedProgrammes: {Programme.anc, Programme.ncd},
    );

    expect(find.text(offlineBanner, skipOffstage: false), findsOneWidget);
    expect(offlineLine(), findsWidgets);
    expect(
      find.textContaining(
        VisitFlowStrings.whatsappNcdHeader,
        skipOffstage: false,
      ),
      findsWidgets,
    );
    // The guideline lines replace the template's ANC bullet.
    expect(ruleBasedLine(), findsNothing);
  });

  testWidgets('pregnancy outcome only: the template, no ANC guideline plan', (
    tester,
  ) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: source(stored: pack),
      gestationalWeeks: 20,
      confirmedProgrammes: {Programme.anc},
      nabaReferralAssessments: const [
        NabaReferralAssessment(
          assessmentType: 'PREGNANCYOUTCOME',
          referralInputs: {},
        ),
      ],
    );

    expect(find.text(offlineBanner, skipOffstage: false), findsNothing);
    expect(find.text(legacyBanner, skipOffstage: false), findsOneWidget);
    expect(offlineLine(), findsNothing);
    expect(ruleBasedLine(), findsNothing);
    expect(
      find.textContaining(
        VisitFlowStrings.whatsappRoutineBody,
        skipOffstage: false,
      ),
      findsWidgets,
    );
  });

  testWidgets('no stored pack: today\'s fallback banner and copy', (
    tester,
  ) async {
    await pump(tester, source());

    expect(find.text(legacyBanner, skipOffstage: false), findsOneWidget);
    expect(find.text(offlineBanner, skipOffstage: false), findsNothing);
    expect(offlineLine(), findsNothing);
    expect(ruleBasedLine(), findsOneWidget);
  });

  testWidgets('online success is unchanged: no banner, no offline lines', (
    tester,
  ) async {
    await pump(tester, source(stored: pack, online: onlineResponse()));

    expect(find.text('Online whatsapp', skipOffstage: false), findsOneWidget);
    expect(
      find.textContaining(legacyBanner, skipOffstage: false),
      findsNothing,
    );
    expect(offlineLine(), findsNothing);
    expect(onlineCalls, 1);
  });

  testWidgets('every Step 3 toggle off: the offline plan is kept, no network', (
    tester,
  ) async {
    final allOff = AiFeatureToggles.defaults().copyWith(
      step3SummaryEnabled: false,
      step3ReferralAlertEnabled: false,
      step3WhatsAppEnabled: false,
    );
    await pump(
      tester,
      source(stored: pack, online: onlineResponse()),
      toggles: allOff,
    );

    expect(onlineCalls, 0);
    expect(find.text(offlineBanner, skipOffstage: false), findsOneWidget);
    expect(offlineLine(), findsWidgets);
  });

  testWidgets('every toggle off and no pack: today\'s rule-based plan', (
    tester,
  ) async {
    final allOff = AiFeatureToggles.defaults().copyWith(
      step3SummaryEnabled: false,
      step3ReferralAlertEnabled: false,
      step3WhatsAppEnabled: false,
    );
    await pump(tester, source(online: onlineResponse()), toggles: allOff);

    expect(onlineCalls, 0);
    expect(ruleBasedLine(), findsOneWidget);
  });

  testWidgets('build flag off: today\'s fallback despite a stored pack', (
    tester,
  ) async {
    await pump(tester, source(stored: pack, buildFlag: false));

    expect(find.text(legacyBanner, skipOffstage: false), findsOneWidget);
    expect(offlineLine(), findsNothing);
    expect(ruleBasedLine(), findsOneWidget);
  });

  testWidgets('server switch off: today\'s fallback despite a stored pack', (
    tester,
  ) async {
    await pump(tester, source(stored: pack, serverSwitch: false));

    expect(find.text(legacyBanner, skipOffstage: false), findsOneWidget);
    expect(offlineLine(), findsNothing);
  });

  group('gestational age known only from the LMP (week 37)', () {
    // Registration visit: the weeks come from the PW profile's LMP, not from
    // the screen's own gestational-age field.
    final lmp = DateTime.now().subtract(const Duration(days: 37 * 7 + 1));
    final assessments = [
      NabaReferralAssessment(
        assessmentType: 'PWPROFILE',
        referralInputs: {'lmp': lmp.toIso8601String().substring(0, 10)},
      ),
    ];

    Future<void> pumpLmpOnly(WidgetTester tester, NabaPlanSource planSource) =>
        pumpVisitFlowAtStep3(
          tester,
          planSource: planSource,
          confirmedProgrammes: {Programme.anc},
          nabaReferralAssessments: assessments,
        );

    testWidgets('the template uses the resolved weeks', (tester) async {
      await pumpLmpOnly(tester, source());
      expect(
        find.textContaining(
          VisitFlowStrings.whatsappAncGestationalAge(37),
          skipOffstage: false,
        ),
        findsOneWidget,
      );
    });

    testWidgets('the offline plan uses the same weeks', (tester) async {
      await pumpLmpOnly(tester, source(stored: pack));
      final inBangla = AppLocale.runAs(
        AppLanguage.bangla,
        () => VisitFlowStrings.whatsappAncGestationalAge(37),
      );
      expect(
        find.textContaining(inBangla, skipOffstage: false),
        findsOneWidget,
      );
    });
  });
}
