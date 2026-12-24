import 'package:dio/dio.dart';

import '../api/api_client.dart';
import '../api/endpoints.dart';
import '../config/app_config.dart';
import 'telemetry_upload_log.dart';
import 'visit_content_dao.dart';

/// Uploads the visit-content telemetry queue.
///
/// Separate from [TelemetryUploader] and [ValueAuditUploader] so product QA
/// content can be switched off independently. Never throws; failed batches stay
/// pending for the next sync.
class VisitContentUploader {
  VisitContentUploader(
    this._dao,
    this._client, {
    this.replyTimeout = receiveTimeout,
  });

  final VisitContentDao _dao;
  final ApiClient _client;

  /// How long to wait for the reply; [receiveTimeout] unless a test shortens it.
  final Duration replyTimeout;

  static const int batchSize = 50;

  /// Bounds sending a batch and waiting for the reply; the shared client's
  /// receive timeout is sized for bulk sync. Dio aborts a request that
  /// exceeds either.
  static const Duration sendTimeout = Duration(seconds: 30);
  static const Duration receiveTimeout = Duration(seconds: 30);

  (Dio, String) _resolve() {
    final aiUrl = AppConfig.aiServiceBaseUrl;
    if (aiUrl.isNotEmpty) {
      final direct = Dio(
        BaseOptions(
          baseUrl: aiUrl,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      _client.attachAiServiceAuth(direct);
      return (direct, '/telemetry/visit-content');
    }
    return (_client.dio, Endpoints.telemetryVisitContent);
  }

  _Flush? _running;

  _Session get _session =>
      (generation: _client.sessionGeneration, tenantId: _client.tenantId);

  /// Posts the pending rows. One flush runs at a time per session, so the app
  /// does not send a newer state while an older one is in flight; a call made
  /// meanwhile adds one more pass and completes with it. A flush posts nothing
  /// further once the session it started under has ended, and a call made
  /// after that starts its own.
  Future<int> uploadPending() {
    final running = _running;
    if (running != null && running.session == _session) {
      running.again = true;
      return running.done;
    }
    final flush = _running = _Flush(_session);
    return flush.done = _flushUntilIdle(flush);
  }

  Future<int> _flushUntilIdle(_Flush flush) async {
    var accepted = 0;
    try {
      do {
        flush.again = false;
        accepted += await _flush(flush.session);
      } while (flush.again && flush.session == _session);
    } finally {
      if (identical(_running, flush)) _running = null;
    }
    return accepted;
  }

  Future<int> _flush(_Session session) async {
    if (!AppConfig.visitContentTelemetryEnabled) return 0;
    var accepted = 0;
    try {
      final before = await _dao.counts();
      if (before.pending > 0) {
        telemetryUploadLog(
          '[VisitContent] flush starting — ${before.pending} pending',
        );
      }
      while (true) {
        final batch = await _dao.pending(limit: batchSize);
        if (batch.isEmpty || session != _session) break;

        final ids = await _postBatch(batch.map((e) => e.toApiJson()).toList());
        if (ids == null) break;
        final acceptedIds = ids.toSet();
        final marked = await _dao.markUploaded([
          ...batch.where((e) => acceptedIds.contains(e.id)),
        ]);
        accepted += marked;

        // A row left pending would head the next batch and be posted again;
        // it waits for the next flush instead.
        if (marked < batch.length || batch.length < batchSize) break;
      }
      final after = await _dao.counts();
      if (after.pending > 0) {
        telemetryUploadLog(
          '[VisitContent] ${after.pending} row(s) STILL pending '
          '(accepted $accepted this pass)',
        );
      } else if (accepted > 0) {
        telemetryUploadLog(
          '[VisitContent] queue drained — $accepted row(s) accepted',
        );
      }
    } on Object catch (e) {
      telemetryUploadLog('[VisitContent] upload aborted: $e');
    }
    return accepted;
  }

  Future<List<String>?> _postBatch(List<Map<String, dynamic>> rows) async {
    final (dio, path) = _resolve();
    telemetryUploadLog(
      '[VisitContent] POST $path — posting ${rows.length} record(s)',
    );
    try {
      final res = await dio.post<dynamic>(
        path,
        data: {'entries': rows},
        options: Options(
          sendTimeout: sendTimeout,
          receiveTimeout: replyTimeout,
        ),
      );
      final body = res.data;
      if (body is Map && body['acceptedIds'] is List) {
        final ids = (body['acceptedIds'] as List)
            .map((e) => e.toString())
            .toList();
        telemetryUploadLog(
          '[VisitContent] POST $path — accepted ${ids.length}/${rows.length} '
          'record(s) (HTTP ${res.statusCode})',
        );
        return ids;
      }
      telemetryUploadLog('[VisitContent] unexpected response shape: $body');
      return null;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        telemetryUploadLog(
          '[VisitContent] POST $path — endpoint disabled (404), '
          '${rows.length} record(s) left pending',
        );
      } else {
        telemetryUploadLog(
          '[VisitContent] POST $path failed '
          '(HTTP ${e.response?.statusCode}, ${e.type.name}) — '
          '${rows.length} record(s) left pending',
        );
      }
      return null;
    }
  }
}

typedef _Session = ({int generation, String? tenantId});

class _Flush {
  _Flush(this.session);

  final _Session session;

  /// Set by a call made while this flush runs.
  bool again = false;

  late final Future<int> done;
}
