import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/pregnancy_episode_dao.dart';
import 'package:uhis_next/core/db/pregnancy_snapshot_dao.dart';
import 'package:uhis_next/core/mission/mission_pregnancy_facts.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';

import '../../../helpers/fake_form_deps.dart';

/// PR #815 review: the notifier's episode write for a pregnancy outcome,
/// against a real (in-memory) episode table.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  // buildTestNotifier's patient; the fake PatientDao throws, so the local
  // id falls back to it.
  const patientId = 'pat-test';
  final firstDelivery = DateTime(2024, 1, 10).millisecondsSinceEpoch;
  final secondDelivery = DateTime(2026, 12, 1);

  late PregnancyEpisodeDao episodes;
  late PregnancyEpisodeRow previous;

  setUp(() async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
      ),
    );
    final app = AppDatabase.forTesting(db);
    final snapshots = PregnancySnapshotDao(app);
    episodes = PregnancyEpisodeDao(app, snapshots);
    await episodes.deleteAllForPatient(patientId);
    // The earlier pregnancy: started, then its outcome recorded (closed).
    await episodes.startNewEpisode(
      patientId: patientId,
      obstetric: const PregnancySnapshotRow(
        patientId: patientId,
        facts: PregnancyFacts.empty,
        lmpDate: 1000,
        eddDate: 2000,
      ),
    );
    previous = await episodes.closeEpisode(
      patientId: patientId,
      deliveryDateMillis: firstDelivery,
    );
  });

  UnifiedFormNotifier notifier(List<String> formTypes) =>
      buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: formTypes,
        pregnancyEpisodeDao: episodes,
      )..updateField(
          'dateOfDelivery',
          secondDelivery.toIso8601String().substring(0, 10),
        );

  ProgrammePayload payload(String type) =>
      ProgrammePayload(assessmentType: type, details: const {});

  Future<void> expectPreviousUnchanged() async {
    final now = await episodes.byId(previous.id);
    expect(now!.obstetric.deliveryDateMillis, firstDelivery);
    expect(now.obstetric.lmpDate, 1000);
    expect(now.obstetric.eddDate, 2000);
  }

  test('second outcome gets a new closed episode; the earlier is untouched',
      () async {
    final n = notifier(const ['pregnancyOutcome']);
    final id = await n.persistPregnancyEpisodeForTesting(
      formTypes: const ['pregnancyOutcome'],
      payloads: [payload('PREGNANCYOUTCOME')],
    );
    expect(id, isNot(previous.id));
    final created = await episodes.byId(id!);
    expect(created!.isOpen, isFalse);
    expect(
      created.obstetric.deliveryDateMillis,
      secondDelivery.millisecondsSinceEpoch,
    );
    await expectPreviousUnchanged();
  });

  test('outcome + PNC on the delivery visit: PNC on the new episode',
      () async {
    const types = ['pregnancyOutcome', 'pncMother'];
    final id = await notifier(types).persistPregnancyEpisodeForTesting(
      formTypes: types,
      payloads: [payload('PREGNANCYOUTCOME'), payload('PNC_MOTHER')],
      assignedPncVisitNo: 1,
    );
    expect(id, isNot(previous.id));
    expect((await episodes.byId(id!))!.obstetric.pncVisitNo, 1);
    await expectPreviousUnchanged();
  });

  test('a retry of the same submit reuses the episode it created',
      () async {
    // First attempt writes the episode, then a later step fails; the SK
    // taps Submit again on the same form.
    final n = notifier(const ['pregnancyOutcome']);
    Future<String?> attempt() => n.persistPregnancyEpisodeForTesting(
          formTypes: const ['pregnancyOutcome'],
          payloads: [payload('PREGNANCYOUTCOME')],
        );
    final first = await attempt();
    final second = await attempt();
    expect(second, first);
    final latest = await episodes.mostRecentFor(patientId);
    expect(latest!.id, first);
    await expectPreviousUnchanged();
  });

  test('an outcome with an open episode uses that episode', () async {
    final open = await episodes.startNewEpisode(
      patientId: patientId,
      obstetric: const PregnancySnapshotRow(
        patientId: patientId,
        facts: PregnancyFacts.empty,
      ),
    );
    final id = await notifier(const ['pregnancyOutcome'])
        .persistPregnancyEpisodeForTesting(
      formTypes: const ['pregnancyOutcome'],
      payloads: [payload('PREGNANCYOUTCOME')],
    );
    expect(id, open.id);
  });

  test('closeEpisode(episodeId:) closes that episode only', () async {
    final open = await episodes.startNewEpisode(
      patientId: patientId,
      obstetric: const PregnancySnapshotRow(
        patientId: patientId,
        facts: PregnancyFacts.empty,
      ),
    );
    final closed = await episodes.closeEpisode(
      patientId: patientId,
      deliveryDateMillis: secondDelivery.millisecondsSinceEpoch,
      episodeId: open.id,
    );
    expect(closed.id, open.id);
    expect(closed.isOpen, isFalse);
    await expectPreviousUnchanged();
  });

  // PR #815 review: a mother first seen at PNC (delivered elsewhere).
  group('PNC with no earlier episode', () {
    setUp(() => episodes.deleteAllForPatient(patientId));

    test('starts a closed episode dated from days since delivery', () async {
      final n = buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['pncMother'],
        pregnancyEpisodeDao: episodes,
      )..updateField('daysSinceDelivery', 5);
      final id = await n.persistPregnancyEpisodeForTesting(
        formTypes: const ['pncMother'],
        payloads: [payload('PNC_MOTHER')],
        assignedPncVisitNo: 1,
      );

      final episode = await episodes.byId(id!);
      expect(episode!.isOpen, isFalse);
      final t = DateTime.now();
      expect(
        episode.obstetric.deliveryDateMillis,
        DateTime(t.year, t.month, t.day - 5).millisecondsSinceEpoch,
      );
      expect(await episodes.openEpisodeFor(patientId), isNull);
    });

    test('a later outcome starts a new episode, not the PNC one', () async {
      final pnc = await buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['pncMother'],
        pregnancyEpisodeDao: episodes,
      ).persistPregnancyEpisodeForTesting(
        formTypes: const ['pncMother'],
        payloads: [payload('PNC_MOTHER')],
        assignedPncVisitNo: 1,
      );

      final outcome = await notifier(const ['pregnancyOutcome'])
          .persistPregnancyEpisodeForTesting(
        formTypes: const ['pregnancyOutcome'],
        payloads: [payload('PREGNANCYOUTCOME')],
      );

      expect(outcome, isNot(pnc));
      final recorded = await episodes.byId(outcome!);
      expect(
        recorded!.obstetric.deliveryDateMillis,
        secondDelivery.millisecondsSinceEpoch,
      );
      final kept = await episodes.byId(pnc!);
      expect(kept!.obstetric.deliveryDateMillis, isNull);
    });
  });
}
