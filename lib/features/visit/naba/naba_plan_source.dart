import 'package:flutter/foundation.dart';

import '../../../core/api/frappe_client.dart';
import '../../../core/config/app_config.dart';
import '../../../core/debug/console_log.dart';
import 'guidelines/guideline_pack_exceptions.dart';
import 'naba_models.dart';
import 'offline/offline_naba_plan_merger.dart';
import 'offline/offline_naba_service.dart';
import 'rule_based/rule_based_naba_builder.dart';

/// Where a Step 3 plan came from.
enum NabaPlanOrigin {
  /// The AI service answered.
  online,

  /// Composed on the device from the guideline packs.
  offline,

  /// Neither: the rule-based template.
  none,
}

/// What is reported for an unexpected offline failure: the original error's
/// type name only, so no patient or pack text can reach a crash report. The
/// stack travels separately.
class OfflinePlanFailure implements Exception {
  OfflinePlanFailure(Object cause) : causeType = '${cause.runtimeType}';

  final String causeType;

  @override
  String toString() => 'OfflinePlanFailure($causeType)';
}

class NabaPlan {
  const NabaPlan(this.origin, this.response, {this.offlineError = false});

  final NabaPlanOrigin origin;

  /// The plan to show. Raw for [NabaPlanOrigin.online] (the caller backfills
  /// sparse fields); finished for the offline (merged with the template for a
  /// mixed visit) and none (the template) origins.
  final NabaResponse response;

  /// The template stands in for an offline plan that failed unexpectedly (a
  /// bug, not missing or bad pack data); drives the `offline_error` analytics
  /// value.
  final bool offlineError;
}

/// Chooses the source of the Step 3 care plan: the AI service, or the offline
/// guideline plan when the service is unreachable or every Step 3 AI toggle is
/// off, and assembles the offline and template plans from the rule-based
/// builder the caller supplies. The screen only asks for the plan.
class NabaPlanSource {
  NabaPlanSource({
    required Future<NabaResponse> Function(NabaRequest req) online,
    required Future<OfflineNabaResult?> Function(NabaRequest req) offline,
    bool? offlineEnabled,
    required Future<bool> Function() serverOfflineEnabled,
    OfflineNabaPlanMerger merger = const OfflineNabaPlanMerger(),
  }) : _merger = merger,
       _online = online,
       _offline = offline,
       _offlineEnabled = offlineEnabled ?? AppConfig.offlineNabaEnabled,
       _serverOfflineEnabled = serverOfflineEnabled;

  final Future<NabaResponse> Function(NabaRequest) _online;
  final Future<OfflineNabaResult?> Function(NabaRequest) _offline;
  final OfflineNabaPlanMerger _merger;
  final bool _offlineEnabled;

  /// The server's offline switch (required: no default, so a missing wiring
  /// can never silently turn offline plans on), read at the moment offline is needed (one
  /// primary-key lookup per Step 3 fetch, so there is no cache to go stale).
  final Future<bool> Function() _serverOfflineEnabled;

  /// With [allToggleOff] the network is skipped entirely (saves the SK's
  /// data). A [FrappeException] from the service falls back to offline;
  /// anything else is a bug and propagates. [ruleBased] supplies the template
  /// builder, called only when the offline or template plan is needed.
  Future<NabaPlan> resolve(
    NabaRequest req, {
    required bool allToggleOff,
    required RuleBasedNabaBuilder Function() ruleBased,
  }) async {
    if (allToggleOff) return _offlinePlan(req, ruleBased);
    try {
      return NabaPlan(NabaPlanOrigin.online, await _online(req));
    } on FrappeException catch (e) {
      ConsoleLog.warn('[NABA] AI failed (${e.kind.name}) — offline plan');
      return _offlinePlan(req, ruleBased);
    }
  }

  NabaPlan _template(RuleBasedNabaBuilder Function() ruleBased) =>
      NabaPlan(NabaPlanOrigin.none, ruleBased().build());

  Future<NabaPlan> _offlinePlan(
    NabaRequest req,
    RuleBasedNabaBuilder Function() ruleBased,
  ) async {
    // Both the build flag and the server's switch must allow it.
    if (!_offlineEnabled) return _template(ruleBased);
    try {
      if (!await _serverOfflineEnabled()) return _template(ruleBased);
      final offline = await _offline(req);
      if (offline == null) return _template(ruleBased);
      // The offline plan is ANC from the guidelines; the merger adds every
      // other programme's template section (or the whole template when ANC is
      // not in the plan).
      return NabaPlan(
        NabaPlanOrigin.offline,
        _merger.merge(offline, ruleBased()),
      );
    } on GuidelinePackStorageException catch (e) {
      return _expectedFailure(e, ruleBased);
    } on Object catch (e, stack) {
      // Still degrades to the template in release so Step 3 never breaks, but
      // a programming error is made visible in debug and tests and flagged
      // for analytics. Only the error type is logged, never a payload.
      ConsoleLog.warn(
        '[NABA] offline plan failed unexpectedly (${e.runtimeType})',
      );
      if (kDebugMode) ConsoleLog.warn('[NABA] offline plan error detail: $e');
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: OfflinePlanFailure(e),
          stack: stack,
          library: 'naba_plan_source',
          silent: !kDebugMode,
        ),
      );
      return NabaPlan(
        NabaPlanOrigin.none,
        ruleBased().build(),
        offlineError: true,
      );
    }
  }

  /// Missing or unreadable pack data: the template is the designed fallback.
  NabaPlan _expectedFailure(
    Object e,
    RuleBasedNabaBuilder Function() ruleBased,
  ) {
    ConsoleLog.warn('[NABA] offline plan failed (${e.runtimeType})');
    return _template(ruleBased);
  }
}
