/// Unit tests for [VisitContentUploader]: a row that stays pending must not be
/// re-posted within the same flush.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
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
  final List<RequestOptions> requests = [];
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
    requests.add(options);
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

  test(
    'a vote changed during an upload is the last one the server stores',
    () async {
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
    },
  );

  test('a flush after one has finished posts again', () async {
    await dao.upsert(_entry(0));
    final adapter = _FakeAdapter();
    api.dio.httpClientAdapter = adapter;
    final uploader = VisitContentUploader(dao, api);
    await uploader.uploadPending();
    await dao.upsert(_entry(1));

    expect(await uploader.uploadPending(), 1);
  });

  group('session change', () {
    late VisitContentUploader uploader;
    late Completer<void> inFlight;
    late Completer<void> release;
    late _FakeAdapter adapter;
    var held = false;

    setUp(() async {
      for (var i = 0; i <= VisitContentUploader.batchSize; i++) {
        await dao.upsert(_entry(i));
      }
      api.setTenantId('1');
      inFlight = Completer<void>();
      release = Completer<void>();
      held = false;
      // Holds the first request open only.
      adapter = _FakeAdapter(
        beforeReply: () async {
          if (held) return;
          held = true;
          inFlight.complete();
          await release.future;
        },
      );
      api.dio.httpClientAdapter = adapter;
      uploader = VisitContentUploader(dao, api);
    });

    for (final (name, change) in <(String, Future<void> Function())>[
      (
        'a different user signs in',
        () async {
          await api.clearSession();
          api.setTenantId('2');
        },
      ),
      ('the tenant changes', () async => api.setTenantId('2')),
      ('the user logs out', () => api.clearSession()),
      (
        'the same user signs out and in again',
        () async {
          await api.clearSession();
          api.setTenantId('1');
        },
      ),
    ]) {
      test('$name: no further POST from the running flush', () async {
        final flush = uploader.uploadPending();
        await inFlight.future;
        // Queued before the change, so dropped with it.
        final queued = uploader.uploadPending();
        await change();
        release.complete();
        await flush;
        await queued;

        expect(adapter.posted, hasLength(1));
      });
    }

    test('a call made after the change posts at once', () async {
      final old = uploader.uploadPending();
      await inFlight.future;
      await api.clearSession();
      api.setTenantId('2');

      final accepted = await uploader.uploadPending();

      expect(accepted, VisitContentUploader.batchSize + 1);
      expect(adapter.posted, hasLength(3));
      release.complete();
      await old;
      expect(adapter.posted, hasLength(3));
    });

    test(
      'the old flush ending leaves the new one as the running one',
      () async {
        final old = uploader.uploadPending();
        await inFlight.future;
        await api.clearSession();
        final secondInFlight = Completer<void>();
        final secondRelease = Completer<void>();
        final next = _FakeAdapter(
          beforeReply: () async {
            if (secondInFlight.isCompleted) return;
            secondInFlight.complete();
            await secondRelease.future;
          },
        );
        api.dio.httpClientAdapter = next;
        final current = uploader.uploadPending();
        await secondInFlight.future;
        release.complete();
        await old;

        expect(uploader.uploadPending(), same(current));
        secondRelease.complete();
        await current;
      },
    );
  });

  group('timeouts', () {
    test(
      'the upload request bounds connecting, sending and receiving',
      () async {
        await dao.upsert(_entry(0));
        final adapter = _FakeAdapter();

        await flush(adapter);

        final request = adapter.requests.single;
        expect(request.sendTimeout, VisitContentUploader.sendTimeout);
        expect(request.connectTimeout, isNotNull);
        expect(request.receiveTimeout, VisitContentUploader.receiveTimeout);
        expect(api.dio.options.sendTimeout, isNull);
      },
    );

    test(
      'a request with no reply is cancelled and the next one posts',
      () async {
        // The test binding otherwise answers every real request itself.
        final overrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = overrides);
        final connections = <Completer<void>>[];
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        server.listen((socket) {
          final closed = Completer<void>();
          connections.add(closed);
          void close() {
            if (!closed.isCompleted) closed.complete();
            socket.destroy();
          }

          socket.listen((_) {}, onDone: close, onError: (Object _) => close());
        });
        api.dio.httpClientAdapter = IOHttpClientAdapter();
        api.dio.options.baseUrl = 'http://127.0.0.1:${server.port}';
        await dao.upsert(_entry(0));
        final uploader = VisitContentUploader(
          dao,
          api,
          replyTimeout: const Duration(milliseconds: 200),
        );

        expect(await uploader.uploadPending(), 0);
        await connections.single.future.timeout(const Duration(seconds: 2));
        expect(await uploader.uploadPending(), 0);

        expect(connections, hasLength(2));
        expect((await dao.counts()).pending, 1);
      },
    );
  });
}
