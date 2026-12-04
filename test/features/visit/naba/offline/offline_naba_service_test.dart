import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/clinical/anc_conditions.dart';
import 'package:uhis_next/core/clinical/guidelines/guideline_engine.dart';
import 'package:uhis_next/core/clinical/guidelines/guideline_models.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_repository.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_offline_contract.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_offline_naba_composer.dart';
import 'package:uhis_next/features/visit/naba/offline/danger_sign_labels.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_pointer_selector.dart';
import 'package:uhis_next/features/visit/naba/offline/offline_naba_service.dart';

class _FakePacks implements GuidelinePackRepository {
  _FakePacks(this.packs);
  final Map<String, GuidelinePack> packs;

  @override
  Future<GuidelinePack?> packFor(String programme) async => packs[programme];
}

class _FakeLabels implements DangerSignLabels {
  const _FakeLabels({this.skip = const {}});
  final Set<String> skip;

  @override
  String? labelFor(String optionName, {required bool bangla}) =>
      skip.contains(optionName) ? null : '${bangla ? 'bn' : 'en'}:$optionName';
}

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
  final packJson = {
    ...(golden['pack'] as Map<String, dynamic>),
    'scopes': golden['scopes'],
  };
  final pack = GuidelinePack.fromJson(packJson);
  final fixedNow = DateTime.utc(2026, 12, 1, 8);
  late List<String> logs;
  final savedLanguage = AppLocale.current;

  setUp(() => logs = []);
  tearDown(() => AppLocale.current = savedLanguage);

  OfflineNabaService serviceFor(
    GuidelinePack? p, {
    Map<String, GuidelinePack>? packs,
  }) => OfflineNabaService(
    _FakePacks(packs ?? {'ANC': ?p}),
    const [AncPointerSelector()],
    AncOfflineNabaComposer(now: () => fixedNow),
    log: logs.add,
  );

  NabaRequest req({
    int? weeks = 20,
    List<String> programmes = const ['ANC'],
    List<String> reasons = const [],
    Map<String, dynamic> inputs = const {},
    String language = 'bn',
    bool referred = false,
    String? referralReason,
    NabaVitalSnapshot? vitals,
    List<NabaLabResult> labs = const [],
    List<NabaReferralAssessment> extra = const [],
  }) => NabaRequest(
    requestId: 'visit-1',
    patientId: 'patient-secret-id',
    appLanguage: language,
    gestationalWeeks: weeks,
    activeProgrammes: programmes,
    referredReasons: reasons,
    isReferred: referred,
    referralReason: referralReason,
    currentVitals: vitals,
    labResults: labs,
    assessments: [
      if (programmes.contains('ANC'))
        NabaReferralAssessment(assessmentType: 'ANC', referralInputs: inputs),
      ...extra,
    ],
  );

  Future<NabaResponse> generate(NabaRequest r, {GuidelinePack? with_}) async =>
      (await serviceFor(with_ ?? pack).generate(r))!.response;

  test('the ANC section is the data the response was framed from', () async {
    final result = (await serviceFor(pack).generate(req(weeks: 20)))!;
    final section = result.ancSection;
    final r = result.response;
    expect(section.nextActions.map((a) => a.value.action), [
      for (final a in r.nextActions) a.action,
    ]);
    expect(section.nextActions.map((a) => a.ids), r.citations['next_actions']);
    expect(section.counselling.map((c) => c.value), r.counselling);
    expect(section.counselling.map((c) => c.ids), r.citations['counselling']);
    expect(section.followUp.map((f) => f.ids), r.citations['follow_up']);
    final lines = [
      for (final l in section.familyLines)
        if (l.value.isNotEmpty) l,
    ];
    final whatsapp = [
      for (final l in (r.whatsappSummary ?? '').split('\n'))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    // Greeting first, closing last, the section's lines in between.
    expect(whatsapp.skip(1).take(lines.length), [
      for (final l in lines) l.value,
    ]);
    expect(r.citations['whatsapp_summary']!.skip(1).take(lines.length), [
      for (final l in lines) l.ids,
    ]);
  });

  List<String> whatsappLines(NabaResponse n) => [
    for (final l in (n.whatsappSummary ?? '').split('\n'))
      if (l.trim().isNotEmpty) l.trim(),
  ];

  group('service', () {
    test('null when no pack is stored', () async {
      expect(await serviceFor(null).generate(req()), isNull);
    });

    test('null for a programme with no selector', () async {
      expect(
        await serviceFor(pack).generate(req(programmes: const ['NCD'])),
        isNull,
      );
    });

    test('null for PWPROFILE when the pack carries no scope data', () async {
      final noScopes = GuidelinePack.fromJson({...packJson, 'scopes': {}});
      final r = await serviceFor(
        noScopes,
      ).generate(req(programmes: const ['PWPROFILE']));
      expect(r, isNull, reason: 'a missing scope must not mean the whole pack');
      expect(logs.join(), contains('ANC'));
    });

    test(
      'PWPROFILE only, with scope data, grounds in the scoped ids',
      () async {
        final n = await generate(
          req(programmes: const ['PWPROFILE'], weeks: 10),
        );
        expect(n.trimesterChecklist, isNull);
        expect(n.rationale.guidelineIds, ['ANC-3.3', 'ANC-3.5', 'ANC-3.6']);
        expect(n.guidelinePacks.single.pointerCount, 3);
        expect(n.guidelinePacks.single.fullPointerCount, 66);
      },
    );

    GuidelinePack withPointers(
      GuidelinePointer Function(GuidelinePointer p)? change, {
      String? drop,
    }) => GuidelinePack(
      programme: pack.programme,
      packVersion: pack.packVersion,
      packHash: pack.packHash,
      source: pack.source,
      pointers: [
        for (final p in pack.pointers)
          if (p.id != drop) change == null ? p : change(p),
      ],
      scopes: pack.scopes,
    );

    test(
      'a pack missing a contract id is not composed; logged once by kind',
      () async {
        final r = await serviceFor(
          withPointers(null, drop: 'ANC-7.9'),
        ).generate(req(reasons: const [AncConditions.dangerSigns]));
        expect(r, isNull);
        expect(
          logs.where((l) => l.contains('does not match the offline rules')),
          ['[OfflineNaba] ANC: pack does not match the offline rules'],
        );
        expect(logs.join(), isNot(contains('visit-1')));
      },
    );

    test(
      'a renumbered pack (id moved to another section) is not composed',
      () async {
        final renumbered = withPointers(
          (p) => p.id == 'ANC-4.3'
              ? GuidelinePointer(
                  id: p.id,
                  text: p.text,
                  section: 'ANC-7 - Danger signs',
                  bn: p.bn,
                  trimesters: p.trimesters,
                  minWeeks: p.minWeeks,
                )
              : p,
        );
        expect(await serviceFor(renumbered).generate(req()), isNull);
        expect(
          logs,
          contains('[OfflineNaba] ANC: pack does not match the offline rules'),
        );
      },
    );

    test(
      'a pack that shifts the sections (7.x under a new ANC-8) is not composed',
      () async {
        GuidelinePointer moved(GuidelinePointer p, String section) =>
            GuidelinePointer(
              id: p.id,
              text: p.text,
              section: section,
              bn: p.bn,
              trimesters: p.trimesters,
              minWeeks: p.minWeeks,
            );
        final shifted = withPointers((p) {
          final key = AncOfflineContract.sectionKey(p.section);
          if (p.id.startsWith('ANC-7.')) {
            return moved(p, 'ANC-8 - Danger signs');
          }
          if (key == 'ANC-8') return moved(p, 'ANC-9 - Birth plan');
          return p;
        });
        expect(await serviceFor(shifted).generate(req()), isNull);
        expect(
          logs,
          contains('[OfflineNaba] ANC: pack does not match the offline rules'),
        );
      },
    );

    test(
      'a new section inserted before the newborn sections is not composed',
      () async {
        final shifted = withPointers((p) {
          final key = AncOfflineContract.sectionKey(p.section);
          final n = int.tryParse(key.replaceFirst('ANC-', ''));
          if (n == null || n < 10) return p;
          return GuidelinePointer(
            id: p.id,
            text: p.text,
            section: p.section.replaceFirst(key, 'ANC-${n + 1}'),
            bn: p.bn,
            trimesters: p.trimesters,
            minWeeks: p.minWeeks,
          );
        });
        expect(await serviceFor(shifted).generate(req()), isNull);
        expect(
          logs.where((l) => l.contains('does not match the offline rules')),
          ['[OfflineNaba] ANC: pack does not match the offline rules'],
        );
      },
    );

    // An author inserts a section at [at] and renumbers ids with the headings
    // (as anc.md is written by hand), so every key and id stays coherent.
    GuidelinePack withInsertedSection(int at) {
      String shift(String text, String prefix, int n) =>
          text.replaceFirst('$prefix$n', '$prefix${n + 1}');
      GuidelinePointer renumbered(GuidelinePointer p) {
        final n = int.parse(
          AncOfflineContract.sectionKey(p.section).replaceFirst('ANC-', ''),
        );
        if (n < at) return p;
        return GuidelinePointer(
          id: shift(p.id, 'ANC-', n),
          text: p.text,
          section: shift(p.section, 'ANC-', n),
          bn: p.bn,
          trimesters: p.trimesters,
          minWeeks: p.minWeeks,
        );
      }

      final inserted = [
        // More lines than any pinned section holds, so every contract id
        // still resolves after the shift and only the heading check can
        // refuse the pack.
        for (var i = 1; i <= 12; i++)
          GuidelinePointer(
            id: 'ANC-$at.$i',
            text: 'Health-worker only line $i',
            section: 'ANC-$at \u2014 Health-worker block',
            minWeeks: at >= 10 ? 35 : null,
          ),
      ];
      final shifted = [for (final p in pack.pointers) renumbered(p)];
      final firstMoved = shifted.indexWhere(
        (p) => p.section.startsWith('ANC-${at + 1} '),
      );
      return GuidelinePack(
        programme: pack.programme,
        packVersion: pack.packVersion,
        packHash: pack.packHash,
        source: pack.source,
        pointers: [
          ...shifted.take(firstMoved),
          ...inserted,
          ...shifted.skip(firstMoved),
        ],
        scopes: pack.scopes,
      );
    }

    for (final at in [10, 2]) {
      test(
        'a coherent insert of a new ANC-$at section (ids renumbered with the '
        'headings) is refused',
        () async {
          final inserted = withInsertedSection(at);
          if (at == 10) {
            // Every contract id and anchor still resolves, so only the
            // pinned headings can refuse this pack. (Shifting from ANC-2 on
            // also drops cited ids, which is refused for that reason.)
            for (final id in [
              ...AncOfflineContract.sectionById.keys,
              ...AncOfflineContract.checklistAnchors.keys,
            ]) {
              expect(inserted.byId(id), isNotNull, reason: id);
            }
          }
          expect(await serviceFor(inserted).generate(req()), isNull);
          expect(
            logs.where((l) => l.contains('does not match the offline rules')),
            ['[OfflineNaba] ANC: pack does not match the offline rules'],
          );
        },
      );
    }

    test('the golden pack matches the contract', () async {
      expect(await serviceFor(pack).generate(req()), isNotNull);
      expect(logs.where((l) => l.contains('does not match')), isEmpty);
    });

    test(
      'scope ids absent from the pack are logged before the scope applies',
      () async {
        final noThreeSix = GuidelinePack(
          programme: pack.programme,
          packVersion: pack.packVersion,
          packHash: pack.packHash,
          source: pack.source,
          pointers: [
            for (final p in pack.pointers)
              if (p.id != 'ANC-3.6') p,
          ],
          scopes: pack.scopes,
        );
        await serviceFor(
          noThreeSix,
        ).generate(req(programmes: const ['PWPROFILE']));
        expect(logs.join(), contains('ANC-3.6'));
      },
    );
  });

  group('response stamp', () {
    test(
      'offline version, provisional, empty visuals, review required',
      () async {
        final n = await generate(req());
        expect(n.modelVersion, NabaModelVersion.offlineGuideline);
        expect(n.isOffline, isTrue);
        expect(n.provisional, isTrue);
        expect(n.visuals, isEmpty);
        expect(n.rationale.modelVersion, NabaModelVersion.offlineGuideline);
        expect(n.rationale.humanReviewRequired, isTrue);
        expect(n.rationale.confidence, 0.7);
        expect(n.requestId, 'visit-1');
        expect(n.generatedAt, fixedNow.toIso8601String());
        expect(n.clinicalFindings, isEmpty);
        expect(n.familyCounselling, isEmpty);
        expect(n.medicationAdvice, isEmpty);
        expect(n.doctorHandover, isNull);
      },
    );

    test('guidelinePacks come from packSummary of the visit pack', () async {
      final n = await generate(req(weeks: 10));
      final expected = GuidelineEngine.packSummary([
        pack.forGestation(10),
      ]).single;
      final ref = n.guidelinePacks.single;
      expect(ref.programme, expected['programme']);
      expect(ref.packVersion, expected['packVersion']);
      expect(ref.packHash, expected['packHash']);
      expect(ref.pointerCount, expected['pointerCount']);
      expect(ref.fullPointerCount, expected['fullPointerCount']);
    });

    test('the pack ref carries the pack download time', () async {
      final downloaded = DateTime.utc(2026, 11, 20, 9);
      final n = await generate(
        req(weeks: 10),
        with_: pack.withFetchedAt(downloaded),
      );
      expect(n.guidelinePacks.single.fetchedAt, downloaded);
      expect(
        (await generate(req(weeks: 10))).guidelinePacks.single.fetchedAt,
        isNull,
      );
    });

    test('trimesterChecklist for a known stage, null when unknown', () async {
      final n = await generate(req(weeks: 20));
      expect(n.trimesterChecklist!.trimester, 2);
      expect(n.trimesterChecklist!.gestationalWeeks, 20);
      expect(n.trimesterChecklist!.pointerIds.first, 'ANC-2.7');
      expect(n.trimesterChecklist!.backfilledCounselling, isEmpty);
      expect((await generate(req(weeks: null))).trimesterChecklist, isNull);
    });

    test('rationale lists every cited id once', () async {
      final n = await generate(
        req(
          weeks: 24,
          reasons: const [
            AncConditions.dangerSigns,
            AncConditions.severeAnaemia,
          ],
        ),
      );
      final cited = {
        for (final rows in n.citations.values)
          for (final row in rows) ...row,
      };
      expect(n.rationale.guidelineIds.toSet(), cited);
      expect(
        n.rationale.guidelineIds.toSet(),
        hasLength(n.rationale.guidelineIds.length),
      );
    });
  });

  group('citation alignment', () {
    NabaResponse? last;
    Future<void> check(NabaRequest r) async {
      final n = await generate(r);
      last = n;
      final c = n.citations;
      expect(c['counselling']!.length, n.counselling.length);
      expect(c['next_actions']!.length, n.nextActions.length);
      expect(c['danger_signs']!.length, n.dangerSigns.length);
      expect(c['follow_up']!.length, n.followUp.length);
      expect(c['visit_summary']!.length, 1);
      expect(c['whatsapp_summary']!.length, whatsappLines(n).length);
      expect(
        c['referral_recommendation']!.length,
        n.referralRecommendation == null ? 0 : 1,
      );
    }

    test('plain visit', () async => check(req()));
    test('unknown stage', () async => check(req(weeks: null)));
    test('week 38 with gaps, danger signs and referral', () async {
      await check(
        req(
          weeks: 38,
          referred: true,
          reasons: const [
            AncConditions.dangerSigns,
            AncConditions.highBloodPressure,
          ],
          inputs: {
            'dangerSignsExperienced28To40': ['Vaginal bleeding'],
            'ancVisitNumber': 1,
            'facilityIdentifiedForDelivery': 'homeDelivery',
          },
          vitals: const NabaVitalSnapshot(
            bloodPressureSystolic: 150,
            bloodPressureDiastolic: 95,
            weight: 61.2,
          ),
        ),
      );
    });

    test(
      'cited lines carry their pointer id; generic lines carry none',
      () async {
        await check(req(weeks: 20));
        final n = last!;
        expect(n.citations['counselling']!.first, [
          n.trimesterChecklist!.pointerIds.first,
        ]);
        expect(
          n.citations['follow_up']!.single,
          isEmpty,
          reason: "today's follow-up copy cites nothing",
        );
        expect(n.citations['visit_summary']!.single, isEmpty);
      },
    );

    test('measurements line is cited as empty', () async {
      await check(req(vitals: const NabaVitalSnapshot(weight: 60)));
      final n = last!;
      final lines = whatsappLines(n);
      final i = lines.indexWhere((l) => l.startsWith('আজকের পরিমাপ:'));
      expect(i, isNonNegative);
      expect(n.citations['whatsapp_summary']![i], isEmpty);
    });
  });

  group('counselling language', () {
    String line(GuidelinePointer p, bool bn) =>
        GuidelineEngine.checklistLine(p, bn);

    test(
      'Bangla app: approved Bangla with English where none exists',
      () async {
        final n = await generate(req(weeks: 30, language: 'bn'));
        final p25 = pack.byId('ANC-2.5')!;
        final p55 = pack.byId('ANC-5.5')!;
        expect(n.counselling, contains(line(p25, true)));
        expect(n.counselling, contains(line(p55, true)));
        expect(line(p55, true), contains(p55.text), reason: 'no bn: English');
      },
    );

    test('English app: the English text', () async {
      final n = await generate(req(weeks: 30, language: 'en'));
      expect(n.counselling, contains(line(pack.byId('ANC-2.5')!, false)));
      expect(n.counselling, isNot(contains(line(pack.byId('ANC-2.5')!, true))));
    });
  });

  group('WhatsApp message', () {
    test('is Bangla even when the app is English', () async {
      AppLocale.current = AppLanguage.english;
      final n = await generate(req(weeks: 20, language: 'en', referred: true));
      final text = n.whatsappSummary!;
      expect(text, contains('হ্যালো!'));
      expect(text, isNot(contains('Hello!')));
      expect(text, contains(pack.byId('ANC-5.3')!.bn!));
      expect(text, isNot(contains(pack.byId('ANC-5.3')!.text)));
      expect(text, contains('গর্ভাবস্থা (ANC)'));
      expect(text, contains('উপজেলা স্বাস্থ্য কমপ্লেক্স'));
      expect(text, contains('পরবর্তী প্রসবপূর্ব সেবা ভিজিট'));
      expect(AppLocale.current, AppLanguage.english, reason: 'locale restored');
    });

    test('digits follow Bangla in the gestational line', () async {
      AppLocale.current = AppLanguage.english;
      final n = await generate(req(weeks: 20, language: 'en'));
      expect(n.whatsappSummary, contains('২০'));
    });

    test('measurements line comes from vitals, labs and ANC inputs', () async {
      final n = await generate(
        req(
          vitals: const NabaVitalSnapshot(weight: 58.4),
          labs: const [
            NabaLabResult(name: 'Hemoglobin', value: '11.8', unit: 'g/dL'),
          ],
          inputs: {'bloodPressureSystolic': 112, 'bloodPressureDiastolic': 72},
        ),
      );
      expect(
        n.whatsappSummary,
        contains(
          'আজকের পরিমাপ: রক্তচাপ 112/72 mmHg, ওজন 58.4 কেজি, হিমোগ্লোবিন 11.8 g/dL',
        ),
      );
    });

    test('no measurements, no measurements line', () async {
      expect(
        (await generate(req())).whatsappSummary,
        isNot(contains('আজকের পরিমাপ')),
      );
    });

    test('currentVitals wins over the ANC input', () async {
      final n = await generate(
        req(
          vitals: const NabaVitalSnapshot(weight: 60),
          inputs: {'weight': 99},
        ),
      );
      expect(n.whatsappSummary, contains('ওজন 60.0 কেজি'));
      expect(n.whatsappSummary, isNot(contains('99')));
    });
  });

  group('family-facing WhatsApp sections', () {
    String bnLine(String id) =>
        GuidelineEngine.checklistLine(pack.byId(id)!, true);

    test(
      'registration-only: counselling keeps ANC-3, WhatsApp omits it',
      () async {
        final n = await generate(
          req(programmes: const ['PWPROFILE'], weeks: 10),
        );
        for (final id in ['ANC-3.3', 'ANC-3.5', 'ANC-3.6']) {
          expect(n.counselling, contains(bnLine(id)), reason: id);
          expect(n.whatsappSummary, isNot(contains(bnLine(id))), reason: id);
        }
        expect(
          n.citations['whatsapp_summary']!.every((r) => r.isEmpty),
          isTrue,
        );
      },
    );

    test(
      'high BP: ANC-4.3 stays out of WhatsApp, 7.3 and 7.9 stay in',
      () async {
        final n = await generate(
          req(reasons: const [AncConditions.highBloodPressure]),
        );
        expect(n.whatsappSummary, isNot(contains(bnLine('ANC-4.3'))));
        expect(n.whatsappSummary, contains(bnLine('ANC-7.3')));
        expect(n.whatsappSummary, contains(bnLine('ANC-7.9')));
        expect(
          n.dangerSigns,
          contains(GuidelineEngine.pointerText(pack.byId('ANC-4.3')!, true)),
          reason: "the SK's own list still has 4.3",
        );
      },
    );

    test(
      'ANC-5 to ANC-8 findings go to the family; ANC-4 and ANC-3 do not',
      () async {
        final n = await generate(
          req(
            weeks: 24,
            reasons: const [
              AncConditions.abnormalFundalHeight,
              AncConditions.severeAnaemia,
            ],
            inputs: {'facilityIdentifiedForDelivery': 'homeDelivery'},
          ),
        );
        final text = n.whatsappSummary!;
        expect(n.counselling, contains(bnLine('ANC-4.5')));
        expect(text, isNot(contains(bnLine('ANC-4.5'))));
        expect(n.counselling, contains(bnLine('ANC-6.3')));
        expect(text, contains(bnLine('ANC-6.3')));
      },
    );

    test('citations stay aligned per non-empty line', () async {
      final n = await generate(
        req(reasons: const [AncConditions.highBloodPressure], referred: true),
      );
      expect(n.citations['whatsapp_summary']!.length, whatsappLines(n).length);
    });
  });

  group('trimester checklist sections', () {
    test(
      'a staged ANC-4 line stays in the SK counselling, not the family message',
      () async {
        final staged = GuidelinePack(
          programme: pack.programme,
          packVersion: pack.packVersion,
          packHash: pack.packHash,
          source: pack.source,
          pointers: [
            for (final p in pack.pointers)
              p.id == 'ANC-4.3'
                  ? GuidelinePointer(
                      id: p.id,
                      text: p.text,
                      section: p.section,
                      bn: p.bn,
                      trimesters: const {1, 2, 3},
                    )
                  : p,
          ],
          scopes: pack.scopes,
        );
        final n = await generate(req(weeks: 20), with_: staged);
        final line = GuidelineEngine.checklistLine(
          staged.byId('ANC-4.3')!,
          true,
        );
        expect(n.trimesterChecklist!.pointerIds, contains('ANC-4.3'));
        expect(n.counselling, contains(line));
        expect(n.whatsappSummary, isNot(contains(line)));
        expect(
          n.citations['whatsapp_summary']!.expand((ids) => ids),
          isNot(contains('ANC-4.3')),
        );
      },
    );
  });

  group('week 35+', () {
    test('all 21 checklist items are in counselling and WhatsApp', () async {
      final n = await generate(req(weeks: 36));
      final ids = n.trimesterChecklist!.pointerIds;
      expect(ids, hasLength(21));
      for (final id in ids) {
        final p = pack.byId(id)!;
        expect(
          n.counselling,
          contains(GuidelineEngine.checklistLine(p, true)),
          reason: id,
        );
        expect(
          n.whatsappSummary,
          contains(GuidelineEngine.checklistLine(p, true)),
          reason: id,
        );
      }
    });
  });

  group('next actions', () {
    test('the existing ANC copy is kept, in urgency order', () async {
      final n = await generate(req(weeks: 38));
      final texts = n.nextActions.map((a) => a.action).toList();
      expect(texts, contains(VisitFlowStrings.ancActionNearTerm));
      expect(texts, contains(VisitFlowStrings.ancAction1));
      expect(texts, contains(VisitFlowStrings.ancAction4));
      final rank = {'Now': 0, 'Today': 1, 'This week': 2};
      final ranks = [for (final a in n.nextActions) rank[a.urgency]!];
      expect([...ranks]..sort(), ranks);
      expect([
        for (var i = 0; i < n.nextActions.length; i++) i + 1,
      ], n.nextActions.map((a) => a.priority).toList());
      expect(n.nextActions.every((a) => a.programme == 'ANC'), isTrue);
    });

    test(
      'pointer-backed actions use the pointer text in the app language',
      () async {
        final n = await generate(
          req(
            weeks: 20,
            language: 'bn',
            reasons: const [AncConditions.dangerSigns],
          ),
        );
        final p = pack.byId('ANC-7.9')!;
        final a = n.nextActions.firstWhere(
          (a) => a.action == GuidelineEngine.pointerText(p, true),
        );
        expect(a.urgency, 'Now');
        final idx = n.nextActions.indexOf(a);
        expect(n.citations['next_actions']![idx], ['ANC-7.9']);
      },
    );

    test('an uncited action still renders its trigger label', () async {
      final n = await generate(req(weeks: 30, inputs: {'ttTdCompleted': 'no'}));
      final label = VisitFlowStrings.reasonGapsInAntenatalCare;
      final i = n.nextActions.indexWhere((a) => a.action == label);
      expect(i, isNonNegative);
      expect(n.nextActions[i].urgency, 'This week');
      expect(n.citations['next_actions']![i], isEmpty);
    });
  });

  group('other fields', () {
    test('danger signs are the cited pointer text', () async {
      final n = await generate(
        req(
          weeks: 24,
          inputs: {
            'dangerSignsExperienced13To27': ['Vaginal bleeding'],
          },
        ),
      );
      expect(n.dangerSigns, [
        GuidelineEngine.pointerText(pack.byId('ANC-7.1')!, true),
        GuidelineEngine.pointerText(pack.byId('ANC-7.9')!, true),
      ]);
      expect(n.citations['danger_signs'], [
        ['ANC-7.1'],
        ['ANC-7.9'],
      ]);
    });

    group('ticked signs with no pointer', () {
      Future<NabaResponse> withLabels(
        DangerSignLabels? labels, {
        String language = 'bn',
      }) async =>
          (await OfflineNabaService(
                _FakePacks({'ANC': pack}),
                const [AncPointerSelector()],
                AncOfflineNabaComposer(
                  now: () => fixedNow,
                  dangerSignLabels: labels,
                ),
                log: logs.add,
              ).generate(
                req(
                  weeks: 24,
                  language: language,
                  inputs: {
                    'dangerSignsExperienced13To27': [
                      'Vaginal bleeding',
                      'Severe abdominal pain',
                      'Leaking of fluid from vagina',
                    ],
                  },
                ),
              ))!
              .response;

      test('show their own label first, uncited', () async {
        final n = await withLabels(const _FakeLabels());
        expect(n.dangerSigns, [
          'bn:Severe abdominal pain',
          'bn:Leaking of fluid from vagina',
          GuidelineEngine.pointerText(pack.byId('ANC-7.1')!, true),
          GuidelineEngine.pointerText(pack.byId('ANC-7.9')!, true),
        ]);
        expect(n.citations['danger_signs'], [
          isEmpty,
          isEmpty,
          ['ANC-7.1'],
          ['ANC-7.9'],
        ]);
        final without = await withLabels(null);
        expect(n.rationale.guidelineIds, without.rationale.guidelineIds);
      });

      test('use the app language for the label', () async {
        final n = await withLabels(const _FakeLabels(), language: 'en');
        expect(n.dangerSigns.first, 'en:Severe abdominal pain');
      });

      test('a sign with no translated label is skipped', () async {
        final n = await withLabels(
          const _FakeLabels(skip: {'Severe abdominal pain'}),
        );
        expect(n.dangerSigns.take(2), [
          'bn:Leaking of fluid from vagina',
          GuidelineEngine.pointerText(pack.byId('ANC-7.1')!, true),
        ]);
        expect(n.citations['danger_signs']!.length, n.dangerSigns.length);
      });

      test('without labels the plan is as before', () async {
        final n = await withLabels(null);
        expect(n.dangerSigns, [
          GuidelineEngine.pointerText(pack.byId('ANC-7.1')!, true),
          GuidelineEngine.pointerText(pack.byId('ANC-7.9')!, true),
        ]);
      });

      test('are not in the family WhatsApp message', () async {
        final n = await withLabels(const _FakeLabels());
        expect(n.whatsappSummary, isNot(contains('Severe abdominal pain')));
      });
    });

    test('follow-up is the existing ANC four-week copy', () async {
      final n = await generate(req());
      expect(n.followUp.single.activity, VisitFlowStrings.ancFollowUpActivity);
      expect(
        n.followUp.single.timeline,
        VisitFlowStrings.followUpTimelineFourWeeks,
      );
      expect(n.followUp.single.programme, 'ANC');
    });

    test('visit summary is the ANC title and vitals summary', () async {
      final n = await generate(req());
      expect(n.visitSummary.title, VisitFlowStrings.summaryTitleAnc);
      expect(n.visitSummary.summary, VisitFlowStrings.ancVitalsNoData);
    });

    test(
      'referral verdict is Step 2 unchanged, plus the guideline id',
      () async {
        final n = await generate(
          req(
            referred: true,
            referralReason: 'Danger signs present',
            reasons: const [AncConditions.dangerSigns],
          ),
        );
        final r = n.referralRecommendation!;
        expect(r.required_, isTrue);
        expect(r.reason, 'Danger signs present');
        expect(r.guidelineId, 'ANC-7.9');
        expect(
          r.destination,
          VisitFlowStrings.referralDestinationUpazilaHealthComplex,
        );
        expect(n.citations['referral_recommendation'], [
          ['ANC-7.9'],
        ]);
      },
    );

    test(
      'reason falls back to the joined reasons, then the generic text',
      () async {
        final a = await generate(
          req(
            referred: true,
            reasons: const [
              AncConditions.highBloodPressure,
              AncConditions.mildFever,
            ],
          ),
        );
        expect(
          a.referralRecommendation!.reason,
          '${AncConditions.highBloodPressure}\n${AncConditions.mildFever}',
        );
        final b = await generate(req(referred: true));
        expect(
          b.referralRecommendation!.reason,
          VisitFlowStrings.referralRecommendedFallback,
        );
      },
    );

    test('no referral, no recommendation', () async {
      expect((await generate(req())).referralRecommendation, isNull);
    });
  });
}
