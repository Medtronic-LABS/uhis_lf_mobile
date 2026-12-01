import '../../../../core/api/endpoints.dart';
import '../../../../core/api/frappe_client.dart';
import '../../../../core/debug/console_log.dart';
import 'guideline_pack_exceptions.dart';
import 'guideline_pack_limits.dart';

/// The response of `get_guideline_packs`, shape-checked at the top level only.
/// Each pack entry is parsed (or rejected) on its own by the sync service, so
/// one bad pack cannot fail the others.
class GuidelinePackDownload {
  const GuidelinePackDownload({
    required this.schemaVersion,
    required this.packs,
    required this.unavailable,
    this.offlineEnabled,
    this.refreshAfterSeconds,
  });

  final int schemaVersion;
  final List<Map<String, dynamic>> packs;
  final List<String> unavailable;

  /// The server's switch for offline care plans: null when the field is
  /// absent (keep the stored value), the value when it is a bool, and false
  /// when it is present but not a bool (the safe state: the template).
  final bool? offlineEnabled;

  /// How long the server wants the device to wait between refreshes: null
  /// when the field is absent or not a non-negative whole number (older
  /// servers omit it).
  final int? refreshAfterSeconds;
}

abstract interface class GuidelinePackRemoteSource {
  /// Throws [FrappeException] on transport or auth errors and
  /// [GuidelinePackEnvelopeException] (a [FormatException]) when the envelope
  /// is malformed.
  Future<GuidelinePackDownload> fetch({required Iterable<String> knownHashes});
}

class FrappeGuidelinePackRemoteSource implements GuidelinePackRemoteSource {
  const FrappeGuidelinePackRemoteSource(this._client);

  final FrappeClient _client;

  @override
  Future<GuidelinePackDownload> fetch({
    required Iterable<String> knownHashes,
  }) async {
    final hashes = knownHashes.toList();
    final message = await _client.getJson(
      Endpoints.nabaGuidelinePacksFrappe,
      queryParameters: hashes.isEmpty
          ? null
          : {'knownHashes': hashes.join(',')},
      maxResponseBytes: GuidelinePackLimits.maxResponseBytes,
    );
    // Read first: the switch must survive a reshaped envelope.
    final offlineEnabled = _offlineEnabled(message);
    final refreshAfterSeconds = _refreshAfterSeconds(message);
    final schemaVersion = message['schemaVersion'];
    final packs = message['packs'];
    final unavailable = message['unavailable'];
    if (schemaVersion is! int ||
        packs is! List ||
        packs.any((p) => p is! Map<String, dynamic>) ||
        unavailable is! List ||
        unavailable.any((u) => u is! String)) {
      throw GuidelinePackEnvelopeException(
        'guideline packs: malformed response',
        offlineEnabled: offlineEnabled,
        refreshAfterSeconds: refreshAfterSeconds,
      );
    }
    return GuidelinePackDownload(
      schemaVersion: schemaVersion,
      packs: packs.cast<Map<String, dynamic>>(),
      unavailable: unavailable.cast<String>(),
      offlineEnabled: offlineEnabled,
      refreshAfterSeconds: refreshAfterSeconds,
    );
  }

  static bool? _offlineEnabled(Map<String, dynamic> message) {
    if (!message.containsKey('offlineEnabled')) return null;
    final raw = message['offlineEnabled'];
    if (raw is bool) return raw;
    ConsoleLog.warn('[GuidelinePacks] offlineEnabled: notBool, treated as off');
    return false;
  }

  static int? _refreshAfterSeconds(Map<String, dynamic> message) {
    if (!message.containsKey('refreshAfterSeconds')) return null;
    final raw = message['refreshAfterSeconds'];
    if (raw is int && raw >= 0) return raw;
    if (raw is double && raw >= 0 && raw.isFinite && raw == raw.truncate()) {
      return raw.toInt();
    }
    ConsoleLog.warn(
      '[GuidelinePacks] refreshAfterSeconds: '
      '${raw == null ? 'null' : raw.runtimeType}, treated as absent',
    );
    return null;
  }
}
