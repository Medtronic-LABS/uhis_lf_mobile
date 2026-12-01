import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/api/frappe_client.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/naba/cited_item.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_exceptions.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/naba_plan_source.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_offline_section.dart';
import 'package:uhis_next/features/visit/naba/offline/offline_naba_plan_merger.dart';
import 'package:uhis_next/features/visit/naba/offline/offline_naba_service.dart';
import 'package:uhis_next/features/visit/naba/rule_based/rule_based_naba_builder.dart';
import 'package:uhis_next/features/visit/naba/rule_based/rule_based_naba_input.dart';
import '../../../helpers/rule_based_builder.dart';

NabaResponse _naba(String version) => NabaResponse(
  requestId: 'v',
  modelVersion: version,
  generatedAt: 'now',
  rationale: NabaRationale(
    guidelineIds: const [],
    sourceObservations: const [],
    modelVersion: version,
    confidence: 0.7,
    humanReviewRequired: true,
  ),
  visitSummary: const NabaVisitSummary(title: 't', summary: 's'),
);

const _emptySection = AncOfflineSection(
  nextActions: [],
  counselling: [],
  followUp: [],
  familyLines: [],
);

Future<bool> _serverOn() async => true;

class _ThrowingMerger extends OfflineNabaPlanMerger {
  const _ThrowingMerger();

  @override
  NabaResponse merge(OfflineNabaResult offline, RuleBasedNabaBuilder builder) =>
      throw StateError('merge bug');
}

RuleBasedNabaBuilder _ancNcdBuilder() => RuleBasedNabaBuilder(
  const RuleBasedNabaInput(
    visitId: 'v',
    confirmedProgrammes: {Programme.anc, Programme.ncd},
    primaryProgramme: Programme.pw,
    submittedAssessmentTypes: [],
    referralRecommended: false,
    referralReason: '',
  ),
);

const _req = NabaRequest(requestId: 'v', patientId: 'p');

void main() {
  late int onlineCalls;
  late int offlineCalls;

  setUp(() {
    onlineCalls = 0;
    offlineCalls = 0;
  });

  NabaPlanSource source({
    Object? online, // NabaResponse or exception
    NabaResponse? offline,
    bool enabled = true,
    Future<bool> Function() server = _serverOn,
  }) => NabaPlanSource(
    online: (_) async {
      onlineCalls++;
      if (online is NabaResponse) return online;
      throw online!;
    },
    offline: (_) async {
      offlineCalls++;
      return offline == null ? null : OfflineNabaResult(offline, _emptySection);
    },
    offlineEnabled: enabled,
    serverOfflineEnabled: server,
  );

  final online = _naba('naba-spice-next-ai-1');
  final offline = _naba(NabaModelVersion.offlineGuideline);
  final frappeDown = const FrappeException(FrappeErrorKind.network, 'down');

  test(
    'online success is returned untouched; offline is not consulted',
    () async {
      final plan = await source(
        online: online,
        offline: offline,
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.online);
      expect(plan.response, same(online));
      expect(offlineCalls, 0);
    },
  );

  test('a Frappe failure with a pack gives the offline plan', () async {
    final plan = await source(
      online: frappeDown,
      offline: offline,
    ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
    expect(plan.origin, NabaPlanOrigin.offline);
    expect(plan.response, same(offline)); // ANC only: merger returns it as is
    expect(onlineCalls, 1);
  });

  test('a Frappe failure without a pack gives none (rule-based)', () async {
    final plan = await source(
      online: frappeDown,
    ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
    expect(plan.origin, NabaPlanOrigin.none);
    expect(plan.response.modelVersion, NabaModelVersion.ruleBasedFallback);
  });

  test('every toggle off: the network is skipped, offline is used', () async {
    final plan = await source(
      online: online,
      offline: offline,
    ).resolve(_req, allToggleOff: true, ruleBased: ancRuleBasedBuilder);
    expect(onlineCalls, 0);
    expect(plan.origin, NabaPlanOrigin.offline);
  });

  test('every toggle off without a pack gives none', () async {
    final plan = await source(
      online: online,
    ).resolve(_req, allToggleOff: true, ruleBased: ancRuleBasedBuilder);
    expect(onlineCalls, 0);
    expect(plan.origin, NabaPlanOrigin.none);
  });

  group('kill switch off behaves exactly as before', () {
    test('Frappe failure: none, offline never asked', () async {
      final plan = await source(
        online: frappeDown,
        offline: offline,
        enabled: false,
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.none);
      expect(offlineCalls, 0);
    });

    test('all toggles off: none, no network, offline never asked', () async {
      final plan = await source(
        online: online,
        offline: offline,
        enabled: false,
      ).resolve(_req, allToggleOff: true, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.none);
      expect(onlineCalls, 0);
      expect(offlineCalls, 0);
    });

    test('online success is unchanged', () async {
      final plan = await source(
        online: online,
        enabled: false,
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.online);
    });
  });

  group('an offline service that throws degrades to none', () {
    NabaPlanSource throwing(Object error) => NabaPlanSource(
      online: (_) async => throw frappeDown,
      offline: (_) async => throw error,
      offlineEnabled: true,
      serverOfflineEnabled: _serverOn,
    );

    test('after a Frappe failure', () async {
      final plan = await throwing(
        StateError('bug'),
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.none);
      expect(plan.response.modelVersion, NabaModelVersion.ruleBasedFallback);
    });

    test('with every toggle off', () async {
      final plan = await throwing(
        const FormatException('bad'),
      ).resolve(_req, allToggleOff: true, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.none);
    });

    test('a null-check bug in the composer is contained too', () async {
      final plan = await NabaPlanSource(
        online: (_) async => online,
        offline: (_) async {
          Object? missing;
          return missing! as OfflineNabaResult;
        },
        offlineEnabled: true,
        serverOfflineEnabled: _serverOn,
      ).resolve(_req, allToggleOff: true, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.none);
    });
  });

  group('unexpected offline errors are surfaced, expected ones are not', () {
    NabaPlanSource failing(Object error) => NabaPlanSource(
      online: (_) async => throw frappeDown,
      offline: (_) async => throw error,
      offlineEnabled: true,
      serverOfflineEnabled: _serverOn,
    );

    test(
      'an expected exception degrades to the template, no offlineError',
      () async {
        for (final e in [const GuidelinePackStorageException()]) {
          final plan = await failing(
            e,
          ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
          expect(plan.origin, NabaPlanOrigin.none);
          expect(plan.offlineError, isFalse);
        }
      },
    );

    test(
      'an unexpected error degrades, flags offlineError and is reported',
      () async {
        final reported = <FlutterErrorDetails>[];
        final saved = FlutterError.onError;
        FlutterError.onError = reported.add;
        addTearDown(() => FlutterError.onError = saved);
        final plan = await failing(
          StateError('bug'),
        ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
        expect(plan.origin, NabaPlanOrigin.none);
        expect(plan.response.modelVersion, NabaModelVersion.ruleBasedFallback);
        expect(plan.offlineError, isTrue);
        expect(reported.single.exception, isA<OfflinePlanFailure>());
      },
    );

    test('a FormatException from the read path is a bug: unexpected', () async {
      final saved = FlutterError.onError;
      FlutterError.onError = (_) {};
      addTearDown(() => FlutterError.onError = saved);
      final plan = await failing(
        const FormatException('bug'),
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.offlineError, isTrue);
    });

    test(
      'the report carries the type name, never the raw error text',
      () async {
        final reported = <FlutterErrorDetails>[];
        final saved = FlutterError.onError;
        FlutterError.onError = reported.add;
        addTearDown(() => FlutterError.onError = saved);
        await failing(
          StateError('patient-secret-text'),
        ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
        final text = reported.single.exception.toString();
        expect(text, contains('StateError'));
        expect(text, isNot(contains('patient-secret-text')));
        expect(reported.single.stack, isNotNull);
      },
    );
  });

  test('a merger that throws degrades to none (rule-based)', () async {
    final plan = await NabaPlanSource(
      online: (_) async => throw frappeDown,
      offline: (_) async => OfflineNabaResult(offline, _emptySection),
      offlineEnabled: true,
      serverOfflineEnabled: _serverOn,
      merger: const _ThrowingMerger(),
    ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
    expect(plan.origin, NabaPlanOrigin.none);
    expect(plan.response.modelVersion, NabaModelVersion.ruleBasedFallback);
  });

  test('a mixed visit resolves to the offline plan with the template '
      'sections merged in', () async {
    const familyLine = 'cited family line';
    const section = AncOfflineSection(
      nextActions: [],
      counselling: [],
      followUp: [],
      familyLines: [
        CitedItem('', []),
        CitedItem(familyLine, ['ANC-7.1']),
      ],
    );
    final plan = await NabaPlanSource(
      online: (_) async => throw frappeDown,
      offline: (_) async => OfflineNabaResult(offline, section),
      offlineEnabled: true,
      serverOfflineEnabled: _serverOn,
    ).resolve(_req, allToggleOff: false, ruleBased: _ancNcdBuilder);
    expect(plan.origin, NabaPlanOrigin.offline);
    expect(plan.response.modelVersion, NabaModelVersion.offlineGuideline);
    expect(
      plan.response.counselling,
      contains(VisitFlowStrings.ncdCounselling1),
    );
    final lines = plan.response.whatsappSummary!
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .toList();
    final citations = plan.response.citations['whatsapp_summary']!;
    expect(citations.length, lines.length);
    expect(citations[lines.indexOf(familyLine)], ['ANC-7.1']);
  });

  group('server offline switch', () {
    test('off: a Frappe failure gives none', () async {
      final plan = await source(
        online: frappeDown,
        offline: offline,
        server: () async => false,
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.none);
      expect(offlineCalls, 0);
    });

    test('off: all toggles off gives none, no network', () async {
      final plan = await source(
        online: online,
        offline: offline,
        server: () async => false,
      ).resolve(_req, allToggleOff: true, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.none);
      expect(onlineCalls, 0);
      expect(offlineCalls, 0);
    });

    test('on: offline as before', () async {
      final plan = await source(
        online: frappeDown,
        offline: offline,
        server: () async => true,
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.offline);
    });

    test('no reader given (never synced): on', () async {
      final plan = await source(
        online: frappeDown,
        offline: offline,
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.offline);
    });

    test('both the build flag and the server value must be on', () async {
      final plan = await source(
        online: frappeDown,
        offline: offline,
        enabled: false,
        server: () async => true,
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.none);
    });

    test('the server value is not read when the build flag is off', () async {
      var reads = 0;
      await source(
        online: frappeDown,
        enabled: false,
        server: () async {
          reads++;
          return true;
        },
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(reads, 0);
    });

    test('a reader that throws degrades to none', () async {
      final plan = await source(
        online: frappeDown,
        offline: offline,
        server: () async => throw StateError('db'),
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder);
      expect(plan.origin, NabaPlanOrigin.none);
    });
  });

  test('errors other than FrappeException still propagate', () async {
    await expectLater(
      source(
        online: StateError('bug'),
        offline: offline,
      ).resolve(_req, allToggleOff: false, ruleBased: ancRuleBasedBuilder),
      throwsStateError,
    );
  });
}
