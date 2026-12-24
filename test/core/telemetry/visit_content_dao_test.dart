library;

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/telemetry/visit_content_dao.dart';
import 'package:uhis_next/core/telemetry/visit_content_entry.dart';

Future<AppDatabase> _openInMemoryDb() async {
  final rawDb = await databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: AppDatabase.schemaVersion,
      onCreate: AppDatabase.createSchema,
    ),
  );
  return AppDatabase.forTesting(rawDb);
}

VisitContentEntry _entry({
  String id = 'vc1',
  String visitUuid = 'visit-1',
  String patientId = 'patient-1',
  String? transcript = 'hello world',
  int occurredAt = 1788940800000,
  String? helpfulnessVote,
  List<String>? helpfulnessReasons,
  int? summaryStartedAt,
  int? summaryEndAt,
}) =>
    VisitContentEntry(
      id: id,
      visitUuid: visitUuid,
      patientId: patientId,
      transcript: transcript,
      transcriptCapturedAt: transcript == null ? null : occurredAt,
      occurredAt: occurredAt,
      helpfulnessVote: helpfulnessVote,
      helpfulnessReasons: helpfulnessReasons,
      summaryStartedAt: summaryStartedAt,
      summaryEndAt: summaryEndAt,
    );

void main() {
  late AppDatabase db;
  late VisitContentDao dao;

  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    db = await _openInMemoryDb();
    dao = VisitContentDao(db);
  });

  tearDown(() async => db.close());

  test('upsert stores and reads back by visit uuid', () async {
    await dao.upsert(_entry());
    final row = await dao.byVisitUuid('visit-1');
    expect(row?.transcript, 'hello world');
    expect(row?.patientId, 'patient-1');
  });

  test('upsert replaces the same visit row', () async {
    await dao.upsert(_entry(transcript: 'first'));
    await dao.upsert(_entry(
      id: 'vc2',
      transcript: 'second',
      occurredAt: 1788940900000,
    ));
    expect((await dao.counts()).total, 1);
    expect((await dao.byVisitUuid('visit-1'))?.transcript, 'second');
  });

  test('pending returns oldest first', () async {
    await dao.upsert(_entry(id: 'a', visitUuid: 'v2', occurredAt: 2000));
    await dao.upsert(_entry(id: 'b', visitUuid: 'v1', occurredAt: 1000));

    expect((await dao.pending()).map((e) => e.id), ['b', 'a']);
  });

  test('markUploaded removes rows from pending', () async {
    await dao.upsert(_entry());
    await dao.markUploaded([_entry()]);

    expect((await dao.counts()).pending, 0);
    expect((await dao.counts()).total, 1);
  });

  test('vote cast during upload stays pending', () async {
    await dao.upsert(_entry());
    final sent = await dao.pending();
    await dao.upsert(_entry(helpfulnessVote: VisitContentHelpfulnessVote.up));

    expect(await dao.markUploaded(sent), 0);
    expect((await dao.counts()).pending, 1);
  });

  test('reasons changed during upload stay pending', () async {
    await dao.upsert(_entry(helpfulnessVote: VisitContentHelpfulnessVote.down));
    final sent = await dao.pending();
    await dao.upsert(
      _entry(
        helpfulnessVote: VisitContentHelpfulnessVote.down,
        helpfulnessReasons: [VisitContentHelpfulnessReason.tooLong],
      ),
    );

    expect(await dao.markUploaded(sent), 0);
    expect((await dao.counts()).pending, 1);
  });

  test('unchanged row with reasons is marked', () async {
    await dao.upsert(
      _entry(
        helpfulnessVote: VisitContentHelpfulnessVote.down,
        helpfulnessReasons: [
          VisitContentHelpfulnessReason.tooLong,
          VisitContentHelpfulnessReason.other,
        ],
      ),
    );

    expect(await dao.markUploaded(await dao.pending()), 1);
  });

  test('reasons are read back as stored, in the canonical order', () async {
    await dao.upsert(
      _entry(
        helpfulnessReasons: [
          VisitContentHelpfulnessReason.other,
          VisitContentHelpfulnessReason.tooLong,
          VisitContentHelpfulnessReason.other,
          'free text',
        ],
      ),
    );

    expect((await dao.byVisitUuid('visit-1'))?.helpfulnessReasons, [
      VisitContentHelpfulnessReason.tooLong,
      VisitContentHelpfulnessReason.other,
    ]);
  });

  test('the codes and their order', () {
    expect(VisitContentHelpfulnessReason.all, [
      'too_long',
      'language_issue',
      'hard_to_understand',
      'not_relevant',
      'more_details_needed',
      'incorrect',
      'other',
    ]);
  });

  test('decoding unreadable stored reasons gives none', () {
    for (final stored in <Object?>[
      null,
      '',
      'not json',
      '{"a":1}',
      '"too_long"',
      '[]',
      '[1,null]',
      7,
    ]) {
      expect(
        VisitContentHelpfulnessReason.decode(stored),
        isNull,
        reason: '$stored',
      );
    }
  });

  test('api payload carries the reasons of a down vote only', () {
    Map<String, dynamic> json(String vote, List<String>? reasons) =>
        _entry(helpfulnessVote: vote, helpfulnessReasons: reasons).toApiJson();
    const reasons = [VisitContentHelpfulnessReason.incorrect];

    expect(
      json(VisitContentHelpfulnessVote.down, reasons)['helpfulnessReasons'],
      ['incorrect'],
    );
    expect(
      json(VisitContentHelpfulnessVote.up, reasons),
      isNot(contains('helpfulnessReasons')),
    );
    for (final none in [null, const <String>[]]) {
      expect(
        json(VisitContentHelpfulnessVote.down, none)['helpfulnessReasons'],
        isEmpty,
      );
    }
  });

  test('summary written during upload stays pending', () async {
    await dao.upsert(_entry());
    final sent = await dao.pending();
    await dao.upsert(_entry(summaryEndAt: 1788940900000));

    expect(await dao.markUploaded(sent), 0);
    expect((await dao.counts()).pending, 1);
  });

  test('transcript written during upload stays pending', () async {
    await dao.upsert(_entry(transcript: null));
    final sent = await dao.pending();
    await dao.upsert(_entry(transcript: 'spoken words'));

    expect(await dao.markUploaded(sent), 0);
    expect((await dao.counts()).pending, 1);
  });

  test('summary start written during upload stays pending', () async {
    await dao.upsert(_entry());
    final sent = await dao.pending();
    await dao.upsert(_entry(summaryStartedAt: 1788940900000));

    expect(await dao.markUploaded(sent), 0);
    expect((await dao.counts()).pending, 1);
  });

  test('unchanged row with null vote and summary is marked', () async {
    await dao.upsert(_entry());
    final sent = await dao.pending();
    expect(sent.single.helpfulnessVote, isNull);
    expect(sent.single.summaryEndAt, isNull);

    expect(await dao.markUploaded(sent), 1);
    expect((await dao.counts()).pending, 0);
  });

  test('unchanged rated and summarised row is marked', () async {
    await dao.upsert(_entry(
      helpfulnessVote: VisitContentHelpfulnessVote.down,
      summaryStartedAt: 1788940850000,
      summaryEndAt: 1788940900000,
    ));

    expect(await dao.markUploaded(await dao.pending()), 1);
  });

  test('api payload uses ISO instants', () {
    final json = _entry().toApiJson();
    expect(json['transcriptCapturedAt'], '2026-09-09T08:00:00.000Z');
    expect(json['visitUuid'], 'visit-1');
    expect(json['patientId'], 'patient-1');
  });
}
