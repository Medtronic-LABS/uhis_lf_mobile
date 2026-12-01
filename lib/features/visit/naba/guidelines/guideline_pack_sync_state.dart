import 'package:sqflite/sqflite.dart' show DatabaseException;

import '../../../../core/db/sync_meta_dao.dart';
import 'guideline_pack_exceptions.dart';
import 'guideline_pack_limits.dart';

/// What the sync service remembers between runs and restarts.
class GuidelinePackSyncSnapshot {
  const GuidelinePackSyncSnapshot({
    this.lastValidAt,
    this.backoffUntil,
    this.retryAfterUntil,
    this.attemptStartedAt,
    this.failures = 0,
  });

  /// When the server last gave a valid response (whatever its packs held).
  final DateTime? lastValidAt;

  /// Do not call again (unless forced) before this: exponential backoff.
  final DateTime? backoffUntil;

  /// Do not call again, even forced, before this: the server's `Retry-After`.
  final DateTime? retryAfterUntil;

  /// Set while a request is in flight. Still set on the next load means the
  /// app died mid-request.
  final DateTime? attemptStartedAt;

  /// Consecutive request errors since the last valid response.
  final int failures;
}

/// Persists [GuidelinePackSyncSnapshot] in `sync_meta` (so a different-SK
/// wipe clears it with everything else), one row per value, reusing the
/// columns: `lastSyncTime` holds the timestamp, `cursor` the failure count
/// (for the offline switch row, 1 or 0; for the refresh-interval row, the
/// server's interval in seconds).
///
/// A device clock that jumps cannot lock refresh out: a stamp beyond its
/// legitimate horizon (last valid in the future, a backoff or Retry-After
/// further ahead than its cap) is dropped on [load].
class GuidelinePackSyncState {
  GuidelinePackSyncState(this._meta);

  final SyncMetaDao _meta;

  static const String _validEntity = 'guidelinePacks';
  static const String _backoffEntity = 'guidelinePacks.backoff';
  static const String _retryAfterEntity = 'guidelinePacks.retryAfter';
  static const String _attemptEntity = 'guidelinePacks.attempt';

  /// The server's offline switch, kept in `cursor` as 1 (on) or 0 (off).
  static const String _offlineEnabledEntity = 'guidelinePacks.offlineEnabled';

  /// The server's refresh interval in seconds, kept in `cursor`.
  static const String _refreshAfterEntity = 'guidelinePacks.refreshAfter';

  /// The saved state as of [now], with impossible stamps dropped and a crashed
  /// attempt counted as a failure (both written back).
  Future<GuidelinePackSyncSnapshot> load(DateTime now) async {
    var lastValid = _time((await _meta.read(_validEntity))?.lastSyncTime);
    final backoffRow = await _meta.read(_backoffEntity);
    var backoffUntil = _time(backoffRow?.lastSyncTime);
    var failures = backoffRow?.cursor ?? 0;
    var retryAfter = _time((await _meta.read(_retryAfterEntity))?.lastSyncTime);
    var attempt = _time((await _meta.read(_attemptEntity))?.lastSyncTime);
    final writes = <SyncMetaRow>[];

    if (lastValid != null && lastValid.isAfter(now)) {
      lastValid = null;
      writes.add(_row(_validEntity));
    }
    if (backoffUntil != null &&
        backoffUntil.isAfter(now.add(GuidelinePackLimits.backoffMax))) {
      backoffUntil = null;
      failures = 0;
      writes.add(_backoffClear());
    }
    if (retryAfter != null &&
        retryAfter.isAfter(now.add(GuidelinePackLimits.retryAfterMax))) {
      retryAfter = null;
      writes.add(_row(_retryAfterEntity));
    }
    if (attempt != null) {
      failures += 1;
      backoffUntil = now.add(backoffFor(failures));
      attempt = null;
      writes
        ..add(_backoffStep(now, failures))
        ..add(_row(_attemptEntity));
    }
    if (writes.isNotEmpty) await _meta.upsertAll(writes);
    return GuidelinePackSyncSnapshot(
      lastValidAt: lastValid,
      backoffUntil: backoffUntil,
      retryAfterUntil: retryAfter,
      attemptStartedAt: attempt,
      failures: failures,
    );
  }

  /// The server's switch for offline care plans from the last valid response.
  /// Fails closed: off when never synced or the row is missing; only a stored
  /// 1 is on. A database failure is a [GuidelinePackStorageException].
  Future<bool> offlineEnabled() async {
    try {
      return (await _meta.read(_offlineEnabledEntity))?.cursor == 1;
    } on DatabaseException {
      throw const GuidelinePackStorageException();
    }
  }

  /// Stores the server's switch. Called as soon as a response envelope
  /// parses, before its schema or packs are judged, so a rejected response
  /// still delivers it. For a malformed envelope it is only called when the
  /// field is present; a valid response without it stores off.
  Future<void> saveOfflineEnabled(bool enabled) => _meta.upsert(
    SyncMetaRow(entity: _offlineEnabledEntity, cursor: enabled ? 1 : 0),
  );

  /// The server's refresh interval in raw seconds from the last valid
  /// response that carried one, or null when none is stored (fresh install,
  /// or the last valid response omitted it). Unclamped: the service applies
  /// [GuidelinePackLimits.clampRefresh].
  Future<int?> refreshAfterSeconds() async =>
      (await _meta.read(_refreshAfterEntity))?.cursor;

  /// Stores the server's refresh interval, alongside the switch.
  Future<void> saveRefreshAfterSeconds(int seconds) =>
      _meta.upsert(SyncMetaRow(entity: _refreshAfterEntity, cursor: seconds));

  /// Forgets the stored interval, so the default throttle applies. Called
  /// when a valid response omits the field (an older server: 6 h).
  Future<void> clearRefreshAfter() =>
      _meta.upsert(const SyncMetaRow(entity: _refreshAfterEntity));

  /// Marks a request as in flight. If it is not cleared by a recorded result
  /// (a crash, or any unexpected exception that escapes the service), the
  /// next [load] counts it as one failure.
  Future<void> markAttempt(DateTime now) => _meta.upsert(
    SyncMetaRow(
      entity: _attemptEntity,
      lastSyncTime: now.millisecondsSinceEpoch,
    ),
  );

  /// A valid response, recorded in one transaction after its packs were
  /// written. When it stored nothing and no pack exists ([storedNothing]) the
  /// backoff takes a step instead of clearing, so a device without packs is
  /// not retried at full speed through a server outage.
  Future<void> recordValidResponse(
    DateTime now, {
    required int failuresSoFar,
    required bool storedNothing,
  }) => _meta.upsertAll([
    SyncMetaRow(entity: _validEntity, lastSyncTime: now.millisecondsSinceEpoch),
    _row(_retryAfterEntity),
    _row(_attemptEntity),
    storedNothing ? _backoffStep(now, failuresSoFar + 1) : _backoffClear(),
  ]);

  /// A request error. With a server [retryAfter] that is honoured; otherwise
  /// the failure count grows and the backoff doubles (5 min up to 6 h).
  Future<void> recordFailure(
    DateTime now, {
    required int failuresSoFar,
    Duration? retryAfter,
  }) => _meta.upsertAll([
    _row(_attemptEntity),
    if (retryAfter != null)
      SyncMetaRow(
        entity: _retryAfterEntity,
        lastSyncTime: now.add(retryAfter).millisecondsSinceEpoch,
      )
    else
      _backoffStep(now, failuresSoFar + 1),
  ]);

  /// 5 min for the first failure, doubling, capped at 6 h.
  static Duration backoffFor(int failures) {
    var delay = GuidelinePackLimits.backoffBase;
    for (var i = 1; i < failures; i++) {
      delay *= 2;
      if (delay >= GuidelinePackLimits.backoffMax) {
        return GuidelinePackLimits.backoffMax;
      }
    }
    return delay;
  }

  static SyncMetaRow _row(String entity) => SyncMetaRow(entity: entity);

  static SyncMetaRow _backoffClear() =>
      const SyncMetaRow(entity: _backoffEntity, cursor: 0);

  static SyncMetaRow _backoffStep(DateTime now, int failures) => SyncMetaRow(
    entity: _backoffEntity,
    lastSyncTime: now.add(backoffFor(failures)).millisecondsSinceEpoch,
    cursor: failures,
  );

  static DateTime? _time(int? ms) =>
      ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
}
