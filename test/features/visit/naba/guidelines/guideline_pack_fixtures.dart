import 'dart:convert';
import 'dart:io';

import 'package:uhis_next/core/api/frappe_client.dart';
import 'package:uhis_next/features/visit/naba/guidelines/guideline_pack_remote_source.dart';

/// Wire entry for a pack: the golden ANC pack (fake guideline content) with
/// the endpoint's `changed` flag and `scopes`.
Map<String, dynamic> ancWireEntry({
  bool changed = true,
  String? hash,
  String? version,
}) {
  final golden =
      jsonDecode(
            File(
              'test/fixtures/naba/offline_golden_v1.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final pack = Map<String, dynamic>.from(golden['pack'] as Map);
  return {
    ...pack,
    'packHash': ?hash,
    'packVersion': ?version,
    'changed': changed,
    'scopes': golden['scopes'],
    if (!changed) 'pointers': <Object?>[],
  };
}

GuidelinePackDownload download(
  List<Map<String, dynamic>> packs, {
  int schemaVersion = 1,
  List<String> unavailable = const [],
  bool? offlineEnabled,
  int? refreshAfterSeconds,
}) => GuidelinePackDownload(
  schemaVersion: schemaVersion,
  packs: packs,
  unavailable: unavailable,
  offlineEnabled: offlineEnabled,
  refreshAfterSeconds: refreshAfterSeconds,
);

/// Scripted remote source: returns or throws the next queued outcome, records
/// the known hashes of every request, and can be held open to test overlap.
class FakeGuidelinePackRemoteSource implements GuidelinePackRemoteSource {
  FakeGuidelinePackRemoteSource(this._outcomes);

  final List<Object> _outcomes; // GuidelinePackDownload or an exception
  final List<Set<String>> requests = [];
  Future<void>? gate;

  int get callCount => requests.length;

  @override
  Future<GuidelinePackDownload> fetch({
    required Iterable<String> knownHashes,
  }) async {
    requests.add(knownHashes.toSet());
    await gate;
    final index = requests.length <= _outcomes.length
        ? requests.length - 1
        : _outcomes.length - 1;
    final outcome = _outcomes[index];
    if (outcome is GuidelinePackDownload) return outcome;
    throw outcome;
  }
}

FrappeException frappeError(FrappeErrorKind kind, {Duration? retryAfter}) =>
    FrappeException(kind, 'boom ${kind.name}', retryAfter: retryAfter);
