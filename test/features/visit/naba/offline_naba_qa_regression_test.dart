/// QA regression and negative cases for offline NABA (#783), run end to end
/// from the real `guideline_packs` table (in-memory SQLite) through the pack
/// repository, the offline service and `NabaPlanSource`. Unit behaviour of each
/// layer is covered next to it; these tests pin how the layers behave together
/// when stored data is corrupt, empty, renamed, wiped or switched off.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:uhis_next/core/api/frappe_client.dart';
import 'package:uhis_next/core/clinical/anc_conditions.dart';
import 'package:uhis_next/core/clinical/guidelines/guideline_engine.dart';
import 'package:uhis_next/core/clinical/guidelines/guideline_models.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/guideline_pack_dao.dart';
import 'package:uhis_next/core/db/sync_meta_dao.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_exceptions.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_remote_source.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_repository.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_sync_service.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_sync_state.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/naba_plan_source.dart';
import '../../../helpers/rule_based_builder.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_offline_naba_composer.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_pointer_selector.dart';
import 'package:uhis_next/features/visit/naba/offline/offline_naba_service.dart';

import '../../../helpers/step3_harness.dart';
import 'guidelines/guideline_pack_fixtures.dart' hide download;
import 'guidelines/guideline_pack_fixtures.dart' as fixtures show download;

class _Preloaded implements GuidelinePackRepository {
  _Preloaded(this.pack);
  final GuidelinePack? pack;

  @override
  Future<GuidelinePack?> packFor(String programme) async =>
      programme == 'ANC' ? pack : null;
}

/// A valid server response: it always carries the switch, and absence stores
/// off, so these tests default it to on.
GuidelinePackDownload download(
  List<Map<String, dynamic>> packs, {
  int schemaVersion = 1,
  List<String> unavailable = const [],
  bool? offlineEnabled = true,
}) => fixtures.download(
  packs,
  schemaVersion: schemaVersion,
  unavailable: unavailable,
  offlineEnabled: offlineEnabled,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await loadTranslations();
  });

  late AppDatabase db;
  late GuidelinePackDao dao;
  late LocalGuidelinePackRepository repo;
  late GuidelinePackSyncState state;
  late List<String> logs;
  var now = DateTime.utc(2026, 12, 1, 8);
  final savedLanguage = AppLocale.current;

  setUp(() async {
    final raw = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
      ),
    );
    db = AppDatabase.forTesting(raw);
    dao = GuidelinePackDao(db);
    repo = LocalGuidelinePackRepository(dao);
    state = GuidelinePackSyncState(SyncMetaDao(db));
    logs = [];
    now = DateTime.utc(2026, 12, 1, 8);
    AppLocale.current = AppLanguage.english;
  });

  tearDown(() async {
    AppLocale.current = savedLanguage;
    await db.close();
  });

  GuidelinePackSyncService syncWith(List<Object> outcomes) =>
      GuidelinePackSyncService(
        remote: FakeGuidelinePackRemoteSource(outcomes),
        dao: dao,
        state: state,
        now: () => now,
      );

  OfflineNabaService offlineService() => OfflineNabaService(
    repo,
    const [AncPointerSelector()],
    AncOfflineNabaComposer(now: () => now),
    log: logs.add,
  );

  NabaPlanSource planSource({bool buildFlag = true, bool useSwitch = true}) =>
      NabaPlanSource(
        online: (_) async =>
            throw const FrappeException(FrappeErrorKind.network, 'down'),
        offline: offlineService().generate,
        offlineEnabled: buildFlag,
        serverOfflineEnabled: useSwitch
            ? state.offlineEnabled
            : () async => true,
      );

  NabaRequest req({
    int? weeks = 20,
    List<String> programmes = const ['ANC'],
    String language = 'en',
    List<String> reasons = const [],
  }) => NabaRequest(
    requestId: 'visit-1',
    patientId: 'patient-1',
    appLanguage: language,
    gestationalWeeks: weeks,
    activeProgrammes: programmes,
    referredReasons: reasons,
    isReferred: false,
    assessments: [
      for (final p in programmes)
        NabaReferralAssessment(assessmentType: p, referralInputs: const {}),
    ],
  );

  Future<NabaPlan> resolveOffline({
    int? weeks = 20,
    List<String> reasons = const [],
  }) => planSource().resolve(
    req(weeks: weeks, reasons: reasons),
    allToggleOff: false,
    ruleBased: ancRuleBasedBuilder,
  );

  Future<void> storeRaw(String payload, {int schemaVersion = 1}) =>
      dao.upsertAll([
        GuidelinePackRow(
          programme: 'ANC',
          packVersion: 'v',
          packHash: 'a' * 64,
          schemaVersion: schemaVersion,
          pointerCount: 1,
          payloadJson: payload,
          fetchedAt: DateTime.fromMillisecondsSinceEpoch(1),
        ),
      ]);

  Future<void> syncGolden() async {
    final r = await syncWith([
      download([ancWireEntry()], offlineEnabled: true),
    ]).refresh(force: true);
    expect(r.updated, ['ANC']);
  }

  group('corrupt stored payload_json', () {
    for (final payload in ['{not json', '{"programme":"ANC"}', '[1,2]', '']) {
      test('"$payload" falls back to no offline plan, no throw', () async {
        await storeRaw(payload);

        final plan = await resolveOffline();

        expect(plan.origin, NabaPlanOrigin.none);
        expect(plan.response.modelVersion, NabaModelVersion.ruleBasedFallback);
      });
    }

    test(
      'a row corrupted after a good sync degrades, then a sync heals it',
      () async {
        await syncGolden();
        expect((await resolveOffline()).origin, NabaPlanOrigin.offline);

        // Same hash as the good pack, so the repository's parse cache must not
        // hide the corruption: the row hash changes with the damaged write.
        await dao.upsertAll([
          GuidelinePackRow(
            programme: 'ANC',
            packVersion: 'v',
            packHash: 'b' * 64,
            schemaVersion: 1,
            pointerCount: 1,
            payloadJson: '{broken',
            fetchedAt: DateTime.fromMillisecondsSinceEpoch(2),
          ),
        ]);
        expect((await resolveOffline()).origin, NabaPlanOrigin.none);

        // The sync treats the corrupt row as not stored, so it asks for the pack
        // without claiming a known hash, and replaces it.
        final remote = FakeGuidelinePackRemoteSource([
          download([ancWireEntry()]),
        ]);
        final heal = GuidelinePackSyncService(
          remote: remote,
          dao: dao,
          state: state,
          now: () => now,
        );
        await heal.refresh(force: true);
        expect(remote.requests.single, isEmpty);
        expect((await resolveOffline()).origin, NabaPlanOrigin.offline);
      },
    );

    test('the log names the programme and kind, never the payload', () async {
      await storeRaw('{"secret-marker": 1');
      await resolveOffline();
      // parseStoredPack logs through ConsoleLog; the service log must be quiet
      // and hold no payload text either way.
      expect(logs.join(), isNot(contains('secret-marker')));
    });

    testWidgets('Step 3 shows the template when the stored pack is corrupt', (
      tester,
    ) async {
      await tester.runAsync(() => storeRaw('{not json'));
      final pack = await tester.runAsync(() => repo.packFor('ANC'));
      expect(pack, isNull);

      final offline = OfflineNabaService(
        _Preloaded(pack),
        const [AncPointerSelector()],
        AncOfflineNabaComposer(),
        log: (_) {},
      );
      await pumpVisitFlowAtStep3(
        tester,
        planSource: NabaPlanSource(
          online: (_) async =>
              throw const FrappeException(FrappeErrorKind.network, 'down'),
          offline: offline.generate,
          offlineEnabled: true,
          serverOfflineEnabled: () async => true,
        ),
        gestationalWeeks: 20,
        confirmedProgrammes: {Programme.anc},
      );

      expect(
        find.text(
          ComposerStrings.offlineFallbackBannerText,
          skipOffstage: false,
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          VisitFlowStrings.whatsappAncBullet1,
          skipOffstage: false,
        ),
        findsOneWidget,
      );
    });
  });

  group('empty or hollow pack from the server', () {
    Map<String, dynamic> hollow({List<Object?>? pointers}) => {
      ...ancWireEntry(),
      'pointers': pointers ?? <Object?>[],
      'pointerCount': (pointers ?? const []).length,
    };

    test(
      'an empty pack with changed:true is rejected, none is stored',
      () async {
        final r = await syncWith([
          download([hollow()]),
        ]).refresh(force: true);

        expect(r.failed, ['ANC']);
        expect(r.updated, isEmpty);
        expect(await dao.count(), 0);
        expect((await resolveOffline()).origin, NabaPlanOrigin.none);
      },
    );

    test('an empty pack never replaces a good stored pack', () async {
      await syncGolden();
      final before = (await dao.get('ANC'))!;
      now = now.add(const Duration(hours: 7));

      final r = await syncWith([
        download([
          {...hollow(), 'packHash': 'd' * 64},
        ]),
      ]).refresh();

      expect(r.failed, ['ANC']);
      final after = (await dao.get('ANC'))!;
      expect(after.packHash, before.packHash);
      expect(after.payloadJson, before.payloadJson);
      expect((await resolveOffline()).origin, NabaPlanOrigin.offline);
    });

    test(
      'an empty pack that declares the real count is still rejected',
      () async {
        final r = await syncWith([
          download([
            {...hollow(), 'pointerCount': 66},
          ]),
        ]).refresh(force: true);

        expect(r.failed, ['ANC']);
        expect(await dao.count(), 0);
      },
    );

    test(
      'a stored row with an empty pointer list gives no offline plan',
      () async {
        await storeRaw(
          '{"programme":"ANC","packVersion":"v","packHash":"${'a' * 64}",'
          '"source":"s","scopes":{},"pointers":[]}',
        );

        final plan = await resolveOffline();

        // Defence in depth: should an empty pack ever reach the table, Step 3
        // must not present a plan with nothing behind it as a guideline plan.
        expect(plan.origin, NabaPlanOrigin.none);
      },
    );
  });

  group('pointer id renamed in a newer pack', () {
    Map<String, dynamic> renamedEntry({required String hash}) {
      final entry = ancWireEntry(hash: hash, version: 'v2');
      final pointers = [
        for (final p in entry['pointers'] as List)
          {
            ...(p as Map<String, dynamic>),
            if (p['id'] == 'ANC-7.9') 'id': 'ANC-7.9-renamed',
          },
      ];
      return {...entry, 'pointers': pointers};
    }

    const danger = [AncConditions.dangerSigns];

    Future<void> upgradeToRenamed() async {
      await syncGolden();
      now = now.add(const Duration(hours: 7));
      await syncWith([
        download([renamedEntry(hash: 'e' * 64)]),
      ]).refresh();
    }

    test('the next sync replaces the pack and the plan stays valid', () async {
      await syncGolden();
      final before = await resolveOffline(reasons: danger);
      expect(before.origin, NabaPlanOrigin.offline);
      expect(before.response.rationale.guidelineIds, contains('ANC-7.9'));
      expect(before.response.dangerSigns, isNotEmpty);

      now = now.add(const Duration(hours: 7));
      await syncWith([
        download([renamedEntry(hash: 'e' * 64)]),
      ]).refresh();

      final plan = await resolveOffline(reasons: danger);
      expect(plan.origin, NabaPlanOrigin.offline, reason: 'nothing crashes');
      final n = plan.response;
      expect(n.guidelinePacks.single.packHash, 'e' * 64);
      expect(n.rationale.guidelineIds, isNot(contains('ANC-7.9')));
      // Every id the plan cites exists in the new pack.
      final stored = (await repo.packFor('ANC'))!;
      expect(stored.missingIds(n.rationale.guidelineIds.toSet()), isEmpty);
      expect(n.counselling, isNotEmpty);
      expect(n.whatsappSummary, isNotEmpty);
    });

    test('the old id is reported as missing, by id only', () async {
      await upgradeToRenamed();

      await resolveOffline(reasons: danger);

      final missing = logs.where((l) => l.contains('missing')).join('\n');
      expect(missing, contains('ANC-7.9'));
      expect(missing, isNot(contains('patient-1')));
    });

    test('the danger-sign action stays, uncited', () async {
      await upgradeToRenamed();

      final n = (await resolveOffline(reasons: danger)).response;

      expect(n.nextActions, isNotEmpty);
      for (final rows in n.citations.values) {
        for (final ids in rows) {
          expect(ids, isNot(contains('ANC-7.9')));
        }
      }
    });

    test('a visit with no danger sign is unaffected by the rename', () async {
      await upgradeToRenamed();

      final plan = await resolveOffline();

      expect(plan.origin, NabaPlanOrigin.offline);
      expect(logs.where((l) => l.contains('missing')), isEmpty);
    });
  });

  group('different-SK wipe', () {
    test(
      'Step 3 before the next sync gets the template, not a stale plan',
      () async {
        await syncGolden();
        expect((await resolveOffline()).origin, NabaPlanOrigin.offline);

        await db.wipeAllData();

        final plan = await resolveOffline();
        expect(plan.origin, NabaPlanOrigin.none);
        expect(
          await repo.packFor('ANC'),
          isNull,
          reason: 'parse cache dropped',
        );
      },
    );

    test('the server switch returns to off after a wipe', () async {
      await syncWith([
        download([ancWireEntry()]),
      ]).refresh(force: true);
      expect(await state.offlineEnabled(), isTrue);

      await db.wipeAllData();

      expect(await state.offlineEnabled(), isFalse);
    });

    test(
      'the first forced sync after a wipe downloads the packs again',
      () async {
        await syncGolden();
        await db.wipeAllData();

        final remote = FakeGuidelinePackRemoteSource([
          download([ancWireEntry()]),
        ]);
        final r = await GuidelinePackSyncService(
          remote: remote,
          dao: dao,
          state: state,
          now: () => now,
        ).refresh();

        expect(remote.requests.single, isEmpty, reason: 'no known hashes');
        expect(r.updated, ['ANC']);
        expect((await resolveOffline()).origin, NabaPlanOrigin.offline);
      },
    );
  });

  group('server offline switch between visits', () {
    test(
      'on, then off, then on again follows the latest valid response',
      () async {
        await syncGolden();
        expect((await resolveOffline()).origin, NabaPlanOrigin.offline);

        now = now.add(const Duration(hours: 7));
        final off = await syncWith([
          download([ancWireEntry(changed: false)], offlineEnabled: false),
        ]).refresh();
        expect(off.unchanged, ['ANC']);
        expect(
          (await resolveOffline()).origin,
          NabaPlanOrigin.none,
          reason: 'the pack is still stored but the server switched it off',
        );
        expect(await repo.packFor('ANC'), isNotNull);

        now = now.add(const Duration(hours: 7));
        await syncWith([
          download([ancWireEntry(changed: false)], offlineEnabled: true),
        ]).refresh();
        expect((await resolveOffline()).origin, NabaPlanOrigin.offline);
      },
    );

    test('a failed sync leaves the switch where it was', () async {
      await syncWith([
        download([ancWireEntry()], offlineEnabled: false),
      ]).refresh(force: true);
      now = now.add(const Duration(hours: 7));

      await syncWith([frappeError(FrappeErrorKind.network)]).refresh();

      expect((await resolveOffline()).origin, NabaPlanOrigin.none);
    });

    test('a response without the field stores off', () async {
      await syncWith([
        download([ancWireEntry()], offlineEnabled: true),
      ]).refresh(force: true);
      now = now.add(const Duration(hours: 7));

      await syncWith([
        download([ancWireEntry(changed: false)], offlineEnabled: null),
      ]).refresh();

      expect((await resolveOffline()).origin, NabaPlanOrigin.none);
    });

    test(
      'too-new schema with offlineEnabled:false: off, old pack kept',
      () async {
        await syncGolden();
        now = now.add(const Duration(hours: 7));

        final r = await syncWith([
          download(
            [ancWireEntry(hash: 'f' * 64)],
            schemaVersion: 2,
            offlineEnabled: false,
          ),
        ]).refresh();

        expect(r.requestError, GuidelinePackSyncError.schemaTooNew);
        expect((await dao.get('ANC'))!.packHash, isNot('f' * 64));
        expect((await resolveOffline()).origin, NabaPlanOrigin.none);
      },
    );

    test('the build flag still wins over a server switch that is on', () async {
      await syncGolden();

      final plan = await planSource(
        buildFlag: false,
      ).resolve(req(), allToggleOff: false, ruleBased: ancRuleBasedBuilder);

      expect(plan.origin, NabaPlanOrigin.none);
    });

    test('all Step 3 toggles off still honours a server off', () async {
      await syncWith([
        download([ancWireEntry()], offlineEnabled: false),
      ]).refresh(force: true);

      final plan = await planSource().resolve(
        req(),
        allToggleOff: true,
        ruleBased: ancRuleBasedBuilder,
      );

      expect(plan.origin, NabaPlanOrigin.none);
    });
  });

  group('trimester boundaries through the whole service', () {
    // Fixture pointers: ANC-5.1 is T1 only, ANC-2.7 is T2 only, ANC-2.6 is T3
    // only, ANC-10.1 is week 35+.
    const t1Only = 'ANC-5.1';
    const t2Only = 'ANC-2.7';
    const t3Only = 'ANC-2.6';
    const w35 = 'ANC-10.1';

    Future<NabaResponse> planAt(int weeks) async {
      await syncGolden();
      return (await resolveOffline(weeks: weeks)).response;
    }

    final expected = <int, ({int trimester, Set<String> has, Set<String> not})>{
      12: (trimester: 1, has: {t1Only}, not: {t2Only, t3Only, w35}),
      13: (trimester: 2, has: {t2Only}, not: {t1Only, t3Only, w35}),
      28: (trimester: 2, has: {t2Only}, not: {t1Only, t3Only, w35}),
      29: (trimester: 3, has: {t3Only}, not: {t1Only, t2Only, w35}),
      34: (trimester: 3, has: {t3Only}, not: {w35}),
      35: (trimester: 3, has: {t3Only, w35}, not: {t1Only, t2Only}),
    };

    expected.forEach((weeks, want) {
      test('week $weeks is trimester ${want.trimester}', () async {
        final n = await planAt(weeks);
        final ids = n.trimesterChecklist!.pointerIds;

        expect(n.trimesterChecklist!.trimester, want.trimester);
        expect(n.trimesterChecklist!.gestationalWeeks, weeks);
        expect(ids, containsAll(want.has));
        for (final id in want.not) {
          expect(ids, isNot(contains(id)), reason: id);
        }
        final pack = (await repo.packFor('ANC'))!;
        expect(ids, [
          for (final p in GuidelineEngine.trimesterChecklist([pack], weeks))
            if (ids.contains(p.id)) p.id,
        ], reason: 'the plan checklist agrees with the engine');
      });
    });

    test(
      'week 0 and a missing week have no checklist and still plan',
      () async {
        await syncGolden();
        for (final w in <int?>[0, null]) {
          final n = (await resolveOffline(weeks: w)).response;
          expect(n.trimesterChecklist, isNull, reason: '$w');
          expect(n.counselling, isNotEmpty, reason: '$w');
        }
      },
    );
  });

  group('WhatsApp language at week 35+', () {
    test('stays Bangla with the app and the request in English', () async {
      await syncGolden();
      final n = (await resolveOffline(weeks: 36)).response;
      final text = n.whatsappSummary!;

      expect(text, contains('হ্যালো!'));
      expect(text, isNot(contains('Hello!')));
      final pack = (await repo.packFor('ANC'))!;
      for (final id in n.trimesterChecklist!.pointerIds) {
        final p = pack.byId(id)!;
        expect(
          text,
          contains(GuidelineEngine.checklistLine(p, true)),
          reason: id,
        );
        if (p.bn != null) {
          expect(text, isNot(contains(p.text)), reason: '$id English text');
        }
      }
      expect(AppLocale.current, AppLanguage.english, reason: 'locale restored');
    });

    test('a failing compose restores the locale', () async {
      await syncGolden();
      final pack = (await repo.packFor('ANC'))!;
      final broken = OfflineNabaService(
        _Preloaded(pack),
        const [AncPointerSelector()],
        AncOfflineNabaComposer(now: () => throw StateError('clock')),
        log: (_) {},
      );

      await expectLater(broken.generate(req(weeks: 36)), throwsStateError);

      expect(AppLocale.current, AppLanguage.english);
    });
  });

  group('registration-only (PWPROFILE)', () {
    test(
      'a synced pack without scope data gives no plan, not the whole pack',
      () async {
        await syncWith([
          download([
            {...ancWireEntry(), 'scopes': <String, Object?>{}},
          ]),
        ]).refresh(force: true);

        final plan = await planSource().resolve(
          req(programmes: const ['PWPROFILE'], weeks: 10),
          allToggleOff: false,
          ruleBased: ancRuleBasedBuilder,
        );

        expect(plan.origin, NabaPlanOrigin.none);
      },
    );

    test('with scope data it plans from the scoped ids only', () async {
      await syncGolden();

      final plan = await planSource().resolve(
        req(programmes: const ['PWPROFILE'], weeks: 10),
        allToggleOff: false,
        ruleBased: ancRuleBasedBuilder,
      );

      expect(plan.origin, NabaPlanOrigin.offline);
      expect(plan.response.rationale.guidelineIds, [
        'ANC-3.3',
        'ANC-3.5',
        'ANC-3.6',
      ]);
    });
  });
}
