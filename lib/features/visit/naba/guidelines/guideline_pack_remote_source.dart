import '../../../../core/api/endpoints.dart';
import '../../../../core/api/frappe_client.dart';
import 'guideline_pack_limits.dart';

/// The response of `get_guideline_packs`, shape-checked at the top level only.
/// Each pack entry is parsed (or rejected) on its own by the sync service, so
/// one bad pack cannot fail the others.
class GuidelinePackDownload {
  const GuidelinePackDownload({
    required this.schemaVersion,
    required this.packs,
    required this.unavailable,
  });

  final int schemaVersion;
  final List<Map<String, dynamic>> packs;
  final List<String> unavailable;
}

abstract interface class GuidelinePackRemoteSource {
  /// Throws [FrappeException] on transport or auth errors and
  /// [FormatException] when the envelope is malformed.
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
    final schemaVersion = message['schemaVersion'];
    final packs = message['packs'];
    final unavailable = message['unavailable'];
    if (schemaVersion is! int ||
        packs is! List ||
        packs.any((p) => p is! Map<String, dynamic>) ||
        unavailable is! List ||
        unavailable.any((u) => u is! String)) {
      throw const FormatException('guideline packs: malformed response');
    }
    return GuidelinePackDownload(
      schemaVersion: schemaVersion,
      packs: packs.cast<Map<String, dynamic>>(),
      unavailable: unavailable.cast<String>(),
    );
  }
}
