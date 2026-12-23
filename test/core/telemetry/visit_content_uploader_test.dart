/// Unit tests for [VisitContentUploader]: a row that stays pending must not be
/// re-posted within the same flush.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/telemetry/visit_content_dao.dart';
import 'package:uhis_next/core/telemetry/visit_content_entry.dart';
import 'package:uhis_next/core/telemetry/visit_content_service.dart';
import 'package:uhis_next/core/telemetry/visit_content_uploader.dart';

/// Accepts every posted id, running [beforeReply] while the request is in
/// flight. Fails from the fourth post so a looping flush ends the test.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({this.rejected = const {}, this.beforeReply});

  final Set<String> rejected;
  final Future<void> Function()? beforeReply;
  final List<List<String>> posted = [];
  final List<List<Map<dynamic, dynamic>>> bodies = [];

  /// The bodies in the order the server answered, so the order it stored them.
  final List<List<Map<dynamic, dynamic>>> answered = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final entries = (options.data as Map)['entries'] as List;
    final body = [for (final e in entries) e as Map];
    bodies.add(body);
    final ids = [for (final e in body) e['id'] as String];
    posted.add(ids);
    await beforeReply?.call();
    answered.add(body);
    return ResponseBody.fromString(
      jsonEncode({
        'acceptedIds': ids.where((id) => !rejected.contains(id)).toList(),
      }),
      posted.length > 3 ? 500 : 200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

VisitContentEntry _entry(int i, {String? vote}) => VisitContentEntry(
  id: 'vc$i',
  visitUuid: 'visit-$i',
  patientId: 'patient-1',
  occurredAt: 1000 + i,
  helpfulnessVote: vote,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late AppDatabase db;
  late VisitContentDao dao;
  late ApiClient api;

  setUp(() async {
    db = AppDatabase.forTesting(
      await databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AppDatabase.schemaVersion,
          onCreate: AppDatabase.createSchema,
        ),
      ),
    );
    dao = VisitContentDao(db);
    api = await ApiClient.create();
  });

  tearDown(() async => db.close());

  Future<int> flush(_FakeAdapter adapter) {
    api.dio.httpClientAdapter = adapter;
    return VisitContentUploader(dao, api).uploadPending();
  }

  group('full batch', () {
    setUp(() async {
      for (var i = 0; i <= VisitContentUploader.batchSize; i++) {
        await dao.upsert(_entry(i));
      }
    });

    test('a fully accepted full batch carries on to the next one', () async {
      final adapter = _FakeAdapter();

      expect(await flush(adapter), VisitContentUploader.batchSize + 1);
      expect(adapter.posted, hasLength(2));
      expect((await dao.counts()).pending, 0);
    });

    test(
      'a row rated during a full batch is not re-posted in that flush',
      () async {
        final adapter = _FakeAdapter(
          beforeReply: () => dao.upsert(_entry(0, vote: 'up')),
        );

        expect(await flush(adapter), VisitContentUploader.batchSize - 1);
        expect(adapter.posted, hasLength(1));
        expect((await dao.pending()).map((e) => e.id), ['vc0', 'vc50']);
      },
    );

    test('a row the server rejects is not re-posted in that flush', () async {
      final adapter = _FakeAdapter(rejected: {'vc0'});

      expect(await flush(adapter), VisitContentUploader.batchSize - 1);
      expect(adapter.posted, hasLength(1));
    });
  });

  test('text saved while a vote uploads is posted by the next flush', () async {
    final service = VisitContentService(
      dao: dao,
      userIdResolver: () async => 1,
    );
    await service.recordHelpfulnessVote(
      visitUuid: 'visit-1',
      patientId: 'patient-1',
      vote: VisitContentHelpfulnessVote.up,
    );
    final first = _FakeAdapter(
      beforeReply: () => service.recordSummaryCompleted(
        visitUuid: 'visit-1',
        patientId: 'patient-1',
        whatsappSummary: 'Reduce salt intake',
      ),
    );

    expect(await flush(first), 0);
    expect(first.bodies.single.single['whatsappSummary'], isNull);

    final second = _FakeAdapter();

    expect(await flush(second), 1);
    final sent = second.bodies.single.single;
    expect(sent['whatsappSummary'], 'Reduce salt intake');
    expect(sent['summaryEndAt'], isNotNull);
    expect(sent['helpfulnessVote'], VisitContentHelpfulnessVote.up);
    expect((await dao.counts()).pending, 0);
  });

  test('a vote changed during an upload is the last one the server stores', () async {
    final service = VisitContentService(
      dao: dao,
      userIdResolver: () async => 1,
    );
    Future<void> vote(String vote) => service.recordHelpfulnessVote(
      visitUuid: 'visit-1',
      patientId: 'patient-1',
      vote: vote,
    );
    await vote(VisitContentHelpfulnessVote.down);

    late VisitContentUploader uploader;
    late Future<int> second;
    var changed = false;
    final adapter = _FakeAdapter(
      beforeReply: () async {
        if (changed) return;
        changed = true;
        await vote(VisitContentHelpfulnessVote.up);
        second = uploader.uploadPending();
        // Lets an unguarded second flush post while this one is still open.
        await Future<void>.delayed(const Duration(milliseconds: 50));
      },
    );
    api.dio.httpClientAdapter = adapter;
    uploader = VisitContentUploader(dao, api);

    final first = uploader.uploadPending();
    await first;
    await second;

    expect(
      [for (final body in adapter.answered) body.single['helpfulnessVote']],
      [VisitContentHelpfulnessVote.down, VisitContentHelpfulnessVote.up],
    );
    expect((await dao.counts()).pending, 0);
  });

  test('a flush after one has finished posts again', () async {
    await dao.upsert(_entry(0));
    final adapter = _FakeAdapter();
    api.dio.httpClientAdapter = adapter;
    final uploader = VisitContentUploader(dao, api);
    await uploader.uploadPending();
    await dao.upsert(_entry(1));

    expect(await uploader.uploadPending(), 1);
  });
}
