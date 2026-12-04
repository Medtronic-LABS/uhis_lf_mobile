import 'dart:convert';

import 'package:flutter/foundation.dart'
    show FlutterError, FlutterErrorDetails, kDebugMode;
import 'package:sqflite/sqflite.dart' show DatabaseException;

import '../../../../core/api/frappe_client.dart';
import '../../../../core/clinical/guidelines/guideline_engine.dart';
import '../../../../core/clinical/guidelines/guideline_models.dart';
import '../../../../core/db/guideline_pack_dao.dart';
import '../../../../core/debug/console_log.dart';
import 'guideline_pack_exceptions.dart';
import 'guideline_pack_limits.dart';
import 'guideline_pack_remote_source.dart';
import 'guideline_pack_repository.dart';
import 'guideline_pack_sync_state.dart';

/// Outcome of one refresh, by programme. Never carries pack content; names
/// are truncated because they come from the server.
class GuidelinePackSyncResult {
  const GuidelinePackSyncResult({
    this.updated = const [],
    this.unchanged = const [],
    this.failed = const [],
    this.requestError,
    this.skipped = false,
  });

  final List<String> updated;
  final List<String> unchanged;

  /// Programmes whose pack was rejected or reported unavailable; the stored
  /// copy is kept.
  final List<String> failed;

  /// Set when the whole request failed (nothing was fetched or stored).
  final GuidelinePackSyncError? requestError;

  /// True when the throttle, a backoff or a Retry-After skipped the call.
  final bool skipped;

  bool get hasFailures => failed.isNotEmpty || requestError != null;
}

/// Keeps the on-device guideline packs current. Does not throw for the
/// failures it knows (transport, malformed or too-new responses, storage);
/// they keep whatever is stored and are logged by programme and kind only.
/// Packs are only added or replaced, never deleted.
///
/// Pacing, persisted in [GuidelinePackSyncState] so it survives restarts:
/// a valid response starts a throttle (the server's interval, clamped to
/// 1-24 h, default 6 h; not applied while no usable pack
/// is stored); request errors back off 5 min doubling to 6 h; a server
/// `Retry-After` is honoured. `force` (login) bypasses the throttle and the
/// backoff, but not a `Retry-After`.
class GuidelinePackSyncService {
  GuidelinePackSyncService({
    required GuidelinePackRemoteSource remote,
    required GuidelinePackDao dao,
    required GuidelinePackSyncState state,
    DateTime Function()? now,
    this.loginRetryDelay = GuidelinePackLimits.loginRetryDelay,
  }) : _remote = remote,
       _dao = dao,
       _state = state,
       _now = now ?? DateTime.now;

  final GuidelinePackRemoteSource _remote;
  final GuidelinePackDao _dao;
  final GuidelinePackSyncState _state;
  final DateTime Function() _now;
  final Duration loginRetryDelay;

  Future<GuidelinePackSyncResult>? _inFlight;
  bool _inFlightForced = false;

  /// Single-flight: a call made while one is running shares its result. A
  /// forced call joining a plain one that was skipped or failed runs its own
  /// pass afterwards, since force promises a real attempt.
  Future<GuidelinePackSyncResult> refresh({bool force = false}) {
    final running = _inFlight;
    if (running == null) return _start(force);
    if (!force || _inFlightForced) return running;
    return running.then(
      (r) => r.skipped || r.hasFailures ? refresh(force: true) : r,
    );
  }

  Future<GuidelinePackSyncResult> _start(bool force) {
    _inFlightForced = force;
    return _inFlight = _run(force: force).whenComplete(() {
      _inFlight = null;
    });
  }

  /// Forced refresh for login, retried once after a short delay on failure.
  /// Safe to fire and forget.
  Future<GuidelinePackSyncResult> refreshForLogin() async {
    final first = await refresh(force: true);
    // Retry only a failed request; a pack the server lists as unavailable (or
    // one that was rejected) will not change in seconds.
    if (first.requestError == null) return first;
    await Future<void>.delayed(loginRetryDelay);
    return refresh(force: true);
  }

  Future<GuidelinePackSyncResult> _run({required bool force}) async {
    var snapshot = const GuidelinePackSyncSnapshot();
    try {
      snapshot = await _state.load(_now());
      if (await _shouldSkip(snapshot, force: force)) {
        return const GuidelinePackSyncResult(skipped: true);
      }
      // Only now, with a fetch certain, are the stored packs read and parsed.
      final stored = await _dao.getAll();
      final usable = {
        for (final row in stored)
          if (parseStoredPack(row) != null) row.programme: row,
      };
      final hashes = usable.values
          .map((r) => r.packHash)
          .take(GuidelinePackLimits.maxKnownHashes);
      await _state.markAttempt(_now());
      final download = await _remote.fetch(knownHashes: hashes);
      // The switch travels with the envelope: store it before the schema or
      // the packs are judged and before any pack is written, so a rejected
      // response still delivers it and a crash cannot leave new packs with a
      // stale switch.
      // The server always sends it with the packs; absence on a valid
      // response means an old or rolled-back server, so it stores off.
      await _state.saveOfflineEnabled(download.offlineEnabled ?? false);
      // A valid response without the interval means an older server (6 h):
      // forget the stored one rather than keep it.
      final refreshAfter = download.refreshAfterSeconds;
      if (refreshAfter != null) {
        await _state.saveRefreshAfterSeconds(refreshAfter);
      } else {
        await _state.clearRefreshAfter();
      }
      if (download.schemaVersion > GuidelineEngine.supportedSchemaVersion) {
        throw GuidelinePackSchemaException(download.schemaVersion);
      }
      final result = await _store(download, {
        for (final r in stored) r.programme,
      });
      await _state.recordValidResponse(
        _now(),
        failuresSoFar: snapshot.failures,
        storedNothing: result.updated.isEmpty && usable.isEmpty,
      );
      ConsoleLog.step(
        '[GuidelinePacks] refresh: updated=${result.updated.length} '
        'unchanged=${result.unchanged.length} failed=${result.failed.length}',
      );
      return result;
    } on FrappeException catch (e) {
      return _requestFailed(
        _errorOf(e.kind),
        snapshot,
        retryAfter: _capped(e.retryAfter),
      );
    } on GuidelinePackEnvelopeException catch (e) {
      // A reshaped envelope still delivers the server's switch.
      final switchValue = e.offlineEnabled;
      final refreshAfter = e.refreshAfterSeconds;
      try {
        if (switchValue != null) await _state.saveOfflineEnabled(switchValue);
      } on DatabaseException {
        ConsoleLog.warn('[GuidelinePacks] refresh: switchNotSaved');
      }
      try {
        if (refreshAfter != null) {
          await _state.saveRefreshAfterSeconds(refreshAfter);
        }
      } on DatabaseException {
        ConsoleLog.warn('[GuidelinePacks] refresh: refreshAfterNotSaved');
      }
      return _requestFailed(GuidelinePackSyncError.badResponse, snapshot);
    } on FormatException {
      return _requestFailed(GuidelinePackSyncError.badResponse, snapshot);
    } on GuidelinePackSchemaException {
      return _requestFailed(GuidelinePackSyncError.schemaTooNew, snapshot);
    } on DatabaseException {
      return _requestFailed(GuidelinePackSyncError.storage, snapshot);
    } catch (e, stack) {
      // Deliberately catch-all: an odd pack entry can raise a TypeError or
      // StateError, and the fire-and-forget triggers should not see those.
      // Every case is a failed request (so it backs off); in debug it is also
      // reported so a programming bug is visible. Only the error type is
      // logged, never the payload.
      ConsoleLog.warn('[GuidelinePacks] refresh: unexpected ${e.runtimeType}');
      if (kDebugMode) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: StateError('guideline pack refresh: ${e.runtimeType}'),
            stack: stack,
            library: 'guideline_pack_sync_service',
          ),
        );
      }
      return _requestFailed(GuidelinePackSyncError.badResponse, snapshot);
    }
  }

  static Duration? _capped(Duration? retryAfter) =>
      retryAfter != null && retryAfter > GuidelinePackLimits.retryAfterMax
      ? GuidelinePackLimits.retryAfterMax
      : retryAfter;

  Future<bool> _shouldSkip(
    GuidelinePackSyncSnapshot s, {
    required bool force,
  }) async {
    final now = _now();
    final retryAfter = s.retryAfterUntil;
    if (retryAfter != null && now.isBefore(retryAfter)) return true;
    if (force) return false;
    final backoff = s.backoffUntil;
    if (backoff != null && now.isBefore(backoff)) return true;
    final last = s.lastValidAt;
    final stored = await _state.refreshAfterSeconds();
    final interval = stored == null
        ? GuidelinePackLimits.throttle
        : GuidelinePackLimits.clampRefresh(stored);
    if (last == null || now.difference(last) >= interval) {
      return false;
    }
    // Throttled only while a pack is stored; a cheap count, nothing parsed.
    return await _dao.count() > 0;
  }

  Future<GuidelinePackSyncResult> _store(
    GuidelinePackDownload download,
    Set<String> storedProgrammes,
  ) async {
    final updated = <String>[];
    final unchanged = <String>[];
    final failed = <String>[];
    final rows = <GuidelinePackRow>[];
    final programmes = {...storedProgrammes};
    for (final name in download.unavailable) {
      final shown = GuidelinePackLimits.logName(name);
      ConsoleLog.warn('[GuidelinePacks] $shown: unavailableOnServer');
      failed.add(shown);
    }
    for (final entry in download.packs) {
      final programme = entry['programme'];
      if (programme is! String) {
        ConsoleLog.warn('[GuidelinePacks] ?: malformedEntry');
        continue;
      }
      final shown = GuidelinePackLimits.logName(programme);
      if (entry['changed'] == false) {
        unchanged.add(shown);
        continue;
      }
      final row = _validated(programme, entry, download.schemaVersion);
      if (row == null) {
        failed.add(shown);
      } else if (programmes.length >= GuidelinePackLimits.maxProgrammes &&
          !programmes.contains(row.programme)) {
        ConsoleLog.warn('[GuidelinePacks] $shown: programmeCapReached');
        failed.add(shown);
      } else {
        programmes.add(row.programme);
        rows.add(row);
        updated.add(shown);
      }
    }
    if (rows.isNotEmpty) await _dao.upsertAll(rows);
    return GuidelinePackSyncResult(
      updated: updated,
      unchanged: unchanged,
      failed: failed,
    );
  }

  /// A storable row for a changed pack entry, or null when it is malformed or
  /// out of bounds. Only the parsed fields are re-serialised; nothing else
  /// from the response is stored.
  GuidelinePackRow? _validated(
    String programme,
    Map<String, dynamic> entry,
    int schemaVersion,
  ) {
    final shown = GuidelinePackLimits.logName(programme);
    try {
      final pack = GuidelinePack.fromJson(entry);
      final declared = entry['pointerCount'];
      if (!pack.hasContent || declared != pack.pointers.length) {
        throw const FormatException('guideline pack: pointer count mismatch');
      }
      final reason = _outOfBounds(pack);
      if (reason != null) {
        ConsoleLog.warn('[GuidelinePacks] $shown: $reason');
        return null;
      }
      final payload = jsonEncode(pack.toJson());
      if (utf8.encode(payload).length > GuidelinePackLimits.maxPackBytes) {
        ConsoleLog.warn('[GuidelinePacks] $shown: tooLarge');
        return null;
      }
      return GuidelinePackRow(
        programme: pack.programme,
        packVersion: pack.packVersion,
        packHash: pack.packHash,
        schemaVersion: schemaVersion,
        pointerCount: pack.pointers.length,
        payloadJson: payload,
        fetchedAt: _now(),
      );
    } on FormatException {
      ConsoleLog.warn('[GuidelinePacks] $shown: malformedPack');
      return null;
    }
  }

  /// The kind of bound [pack] breaks, or null when it is within all of them.
  static String? _outOfBounds(GuidelinePack pack) {
    if (!GuidelinePackLimits.programmePattern.hasMatch(pack.programme)) {
      return 'badProgrammeName';
    }
    if (!GuidelinePackLimits.hashPattern.hasMatch(pack.packHash)) {
      return 'badPackHash';
    }
    if (pack.pointers.length > GuidelinePackLimits.maxPointers) {
      return 'tooManyPointers';
    }
    for (final p in pack.pointers) {
      if (p.text.length > GuidelinePackLimits.maxTextLength ||
          (p.bn?.length ?? 0) > GuidelinePackLimits.maxTextLength) {
        return 'textTooLong';
      }
    }
    return null;
  }

  Future<GuidelinePackSyncResult> _requestFailed(
    GuidelinePackSyncError error,
    GuidelinePackSyncSnapshot before, {
    Duration? retryAfter,
  }) async {
    ConsoleLog.warn('[GuidelinePacks] refresh: ${error.name}');
    try {
      await _state.recordFailure(
        _now(),
        failuresSoFar: before.failures,
        retryAfter: retryAfter,
      );
    } on DatabaseException {
      ConsoleLog.warn('[GuidelinePacks] refresh: backoffNotSaved');
    }
    return GuidelinePackSyncResult(requestError: error);
  }

  static GuidelinePackSyncError _errorOf(FrappeErrorKind kind) =>
      switch (kind) {
        FrappeErrorKind.unauthorized => GuidelinePackSyncError.unauthorized,
        FrappeErrorKind.rateLimited => GuidelinePackSyncError.rateLimited,
        FrappeErrorKind.network => GuidelinePackSyncError.network,
        FrappeErrorKind.unavailable ||
        FrappeErrorKind.notFound => GuidelinePackSyncError.unavailable,
        FrappeErrorKind.badResponse => GuidelinePackSyncError.badResponse,
      };
}
