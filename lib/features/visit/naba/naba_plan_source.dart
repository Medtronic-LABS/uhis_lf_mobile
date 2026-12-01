import '../../../core/api/frappe_client.dart';
import '../../../core/config/app_config.dart';
import '../../../core/debug/console_log.dart';
import 'naba_models.dart';

/// Where a Step 3 plan came from.
enum NabaPlanOrigin {
  /// The AI service answered.
  online,

  /// Composed on the device from the guideline packs.
  offline,

  /// Neither: the caller falls back to the rule-based plan.
  none,
}

class NabaPlan {
  const NabaPlan(this.origin, [this.response]);

  final NabaPlanOrigin origin;

  /// Null only for [NabaPlanOrigin.none].
  final NabaResponse? response;
}

/// Chooses the source of the Step 3 care plan: the AI service, or the offline
/// guideline plan when the service is unreachable or every Step 3 AI toggle is
/// off. Holds no clinical logic; the screen keeps only the choice.
class NabaPlanSource {
  NabaPlanSource({
    required Future<NabaResponse> Function(NabaRequest req) online,
    required Future<NabaResponse?> Function(NabaRequest req) offline,
    bool? offlineEnabled,
    required Future<bool> Function() serverOfflineEnabled,
  }) : _online = online,
       _offline = offline,
       _offlineEnabled = offlineEnabled ?? AppConfig.offlineNabaEnabled,
       _serverOfflineEnabled = serverOfflineEnabled;

  final Future<NabaResponse> Function(NabaRequest) _online;
  final Future<NabaResponse?> Function(NabaRequest) _offline;
  final bool _offlineEnabled;

  /// The server's offline switch (required: no default, so a missing wiring
  /// can never silently turn offline plans on), read at the moment offline is needed (one
  /// primary-key lookup per Step 3 fetch, so there is no cache to go stale).
  final Future<bool> Function() _serverOfflineEnabled;

  /// With [allToggleOff] the network is skipped entirely (saves the SK's
  /// data). A [FrappeException] from the service falls back to offline;
  /// anything else is a bug and propagates.
  Future<NabaPlan> resolve(
    NabaRequest req, {
    required bool allToggleOff,
  }) async {
    if (allToggleOff) return _offlinePlan(req);
    try {
      return NabaPlan(NabaPlanOrigin.online, await _online(req));
    } on FrappeException catch (e) {
      ConsoleLog.warn('[NABA] AI failed (${e.kind.name}) — offline plan');
      return _offlinePlan(req);
    }
  }

  Future<NabaPlan> _offlinePlan(NabaRequest req) async {
    // Both the build flag and the server's switch must allow it.
    if (!_offlineEnabled) return const NabaPlan(NabaPlanOrigin.none);
    try {
      if (!await _serverOfflineEnabled()) {
        return const NabaPlan(NabaPlanOrigin.none);
      }
      final plan = await _offline(req);
      return plan == null
          ? const NabaPlan(NabaPlanOrigin.none)
          : NabaPlan(NabaPlanOrigin.offline, plan);
    } on Object catch (e) {
      // Deliberately broad: the offline plan is a best-effort upgrade over the
      // rule-based plan, so ANY failure (pack storage, a selector or composer
      // bug) must degrade to that plan rather than break Step 3. Only the
      // error type is logged, never a payload.
      ConsoleLog.warn('[NABA] offline plan failed (${e.runtimeType})');
      return const NabaPlan(NabaPlanOrigin.none);
    }
  }
}
