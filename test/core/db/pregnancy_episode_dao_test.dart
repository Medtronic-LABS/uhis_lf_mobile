import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/pregnancy_episode_dao.dart';
import 'package:uhis_next/core/db/pregnancy_snapshot_dao.dart';
import 'package:uhis_next/core/mission/mission_pregnancy_facts.dart';
import 'package:uhis_next/features/visit/forms/canonical_visit_data.dart';
import 'package:uhis_next/features/visit/forms/pregnancy_outcome_snapshot_mapper.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  // `sqflite`'s openDatabase caches connections by path with
  // singleInstance:true by default, and inMemoryDatabasePath is the same
  // constant on every call — so all tests in this file actually share one
  // underlying in-memory database. Each test therefore uses its own unique
  // patientId so leftover rows from earlier tests can't be mistaken for
  // this test's state (matters here specifically because several assertions
  // check for *absence* of an episode, unlike pregnancy_snapshot_dao_test.dart's
  // presence-only assertions, which don't need this).
  Future<(AppDatabase, PregnancySnapshotDao, PregnancyEpisodeDao)>
      openTestDb() async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
      ),
    );
    final app = AppDatabase.forTesting(db);
    final snapshotDao = PregnancySnapshotDao(app);
    return (app, snapshotDao, PregnancyEpisodeDao(app, snapshotDao));
  }

  group('PregnancyEpisodeDao.startNewEpisode', () {
    test('creates an open episode and refreshes the snapshot projection',
        () async {
      final (_, snapshotDao, episodeDao) = await openTestDb();
      const patientId = 'start-episode';

      final episode = await episodeDao.startNewEpisode(
        patientId: patientId,
        obstetric: PregnancySnapshotRow(
          patientId: patientId,
          facts: PregnancyFacts.empty,
          lmpDate: 1000,
          eddDate: 2000,
          gravida: 1,
        ),
      );

      expect(episode.id, isNotEmpty);
      expect(episode.isOpen, isTrue);
      expect(episode.obstetric.lmpDate, 1000);

      final projected = await snapshotDao.byPatient(patientId);
      expect(projected?.lmpDate, 1000);
      expect(projected?.gravida, 1);
    });
  });

  group('PregnancyEpisodeDao.openEpisodeFor / mostRecentFor', () {
    test('openEpisodeFor returns null once the episode is closed', () async {
      final (_, _, episodeDao) = await openTestDb();
      const patientId = 'open-then-close';
      await episodeDao.startNewEpisode(
        patientId: patientId,
        obstetric: PregnancySnapshotRow(
            patientId: patientId, facts: PregnancyFacts.empty),
      );
      expect(await episodeDao.openEpisodeFor(patientId), isNotNull);

      await episodeDao.closeEpisode(
          patientId: patientId, deliveryDateMillis: 5000);
      expect(await episodeDao.openEpisodeFor(patientId), isNull);
      expect(await episodeDao.mostRecentFor(patientId), isNotNull);
    });

    test('returns null for a patient with no episode at all', () async {
      final (_, _, episodeDao) = await openTestDb();
      expect(await episodeDao.openEpisodeFor('never-had-one'), isNull);
      expect(await episodeDao.mostRecentFor('never-had-one'), isNull);
    });
  });

  group('PregnancyEpisodeDao.updateOpenEpisode', () {
    test('merges onto the open episode without creating a new one', () async {
      final (_, _, episodeDao) = await openTestDb();
      const patientId = 'update-open';
      final started = await episodeDao.startNewEpisode(
        patientId: patientId,
        obstetric: PregnancySnapshotRow(
          patientId: patientId,
          facts: PregnancyFacts.empty,
          lmpDate: 1000,
        ),
      );

      final updated = await episodeDao.updateOpenEpisode(
        patientId: patientId,
        patch: PregnancySnapshotRow(
          patientId: patientId,
          facts: PregnancyFacts.empty,
          ancVisitNo: 1,
        ),
      );

      expect(updated.id, started.id, reason: 'same episode, not a new one');
      expect(updated.obstetric.lmpDate, 1000,
          reason: 'patch omitted lmpDate — merge keeps the prior value');
      expect(updated.obstetric.ancVisitNo, 1);
    });

    test('falls back to starting a new episode when none is open', () async {
      final (_, _, episodeDao) = await openTestDb();
      const patientId = 'update-fallback';
      final updated = await episodeDao.updateOpenEpisode(
        patientId: patientId,
        patch: PregnancySnapshotRow(
          patientId: patientId,
          facts: PregnancyFacts.empty,
          ancVisitNo: 1,
        ),
      );
      expect(updated.isOpen, isTrue);
      expect(updated.obstetric.ancVisitNo, 1);
    });
  });

  group('PregnancyEpisodeDao.closeEpisode', () {
    test('obstetricPatch preserves prior LMP when closing episode', () async {
      final (_, snapshotDao, episodeDao) = await openTestDb();
      const patientId = 'po-patch';
      await episodeDao.startNewEpisode(
        patientId: patientId,
        obstetric: PregnancySnapshotRow(
          patientId: patientId,
          facts: const PregnancyFacts(
            highRiskPregnantWoman: true,
            hasGapsInAnc: true,
          ),
          lmpDate: 5000,
          ancVisitNo: 2,
        ),
      );

      final patch = PregnancySnapshotRow(
        patientId: patientId,
        facts: const PregnancyFacts(
          highRiskPregnantWoman: true,
          hasGapsInAnc: true,
          isPostpartumWindow: true,
        ),
        deliveryDateMillis: 9000,
        facilityIdentifiedForDelivery: 'CHC',
      );

      await episodeDao.closeEpisode(
        patientId: patientId,
        deliveryDateMillis: 9000,
        obstetricPatch: patch,
      );

      final projected = await snapshotDao.byPatient(patientId);
      expect(projected?.lmpDate, 5000);
      expect(projected?.ancVisitNo, 2);
      expect(projected?.deliveryDateMillis, 9000);
      expect(projected?.facts.isPostpartumWindow, isTrue);
      expect(projected?.facts.highRiskPregnantWoman, isTrue);
      expect(projected?.facilityIdentifiedForDelivery, 'CHC');
    });

    test('sets closedAt and deliveryDateMillis on the open episode',
        () async {
      final (_, snapshotDao, episodeDao) = await openTestDb();
      const patientId = 'close-episode';
      await episodeDao.startNewEpisode(
        patientId: patientId,
        obstetric: PregnancySnapshotRow(
          patientId: patientId,
          facts: PregnancyFacts.empty,
          lmpDate: 1000,
        ),
      );

      final closed = await episodeDao.closeEpisode(
        patientId: patientId,
        deliveryDateMillis: 9999,
        facts: const PregnancyFacts(isPostpartumWindow: true),
      );

      expect(closed.closedAt, isNotNull);
      expect(closed.obstetric.deliveryDateMillis, 9999);
      expect(closed.obstetric.facts.isPostpartumWindow, isTrue);

      final projected = await snapshotDao.byPatient(patientId);
      expect(projected?.deliveryDateMillis, 9999);
    });

    test('a second pregnancy after closing starts a genuinely new episode',
        () async {
      final (_, snapshotDao, episodeDao) = await openTestDb();
      const patientId = 'second-pregnancy';
      final first = await episodeDao.startNewEpisode(
        patientId: patientId,
        obstetric: PregnancySnapshotRow(
          patientId: patientId,
          facts: PregnancyFacts.empty,
          lmpDate: 1000,
        ),
      );
      await episodeDao.closeEpisode(
          patientId: patientId, deliveryDateMillis: 2000);

      final second = await episodeDao.startNewEpisode(
        patientId: patientId,
        obstetric: PregnancySnapshotRow(
          patientId: patientId,
          facts: PregnancyFacts.empty,
          lmpDate: 50000,
        ),
      );

      expect(second.id, isNot(first.id));
      expect(second.isOpen, isTrue);
      expect(second.obstetric.deliveryDateMillis, isNull,
          reason: 'the new episode must not inherit the old delivery date — '
              'this is the exact bug the episode entity fixes');

      final projected = await snapshotDao.byPatient(patientId);
      expect(projected?.lmpDate, 50000);
      expect(projected?.deliveryDateMillis, isNull);
    });

    test(
        'creates-and-closes a fresh episode in one shot when no episode ever '
        'existed (direct Pregnancy Outcome entry, no prior PW/ANC)', () async {
      final (_, snapshotDao, episodeDao) = await openTestDb();
      const patientId = 'direct-outcome-entry';
      expect(await episodeDao.openEpisodeFor(patientId), isNull);
      expect(await episodeDao.mostRecentFor(patientId), isNull);

      final closed = await episodeDao.closeEpisode(
        patientId: patientId,
        deliveryDateMillis: 12345,
      );

      expect(closed.isOpen, isFalse);
      expect(closed.closedAt, isNotNull);
      expect(closed.obstetric.deliveryDateMillis, 12345);

      final projected = await snapshotDao.byPatient(patientId);
      expect(projected?.deliveryDateMillis, 12345);
    });
  });

  // Spice resolveContinuingEpisodeId / resolvePregnancyOutcomeEpisodeId.
  group('pregnancy outcome then PNC', () {
    PregnancySnapshotRow row(String id, {int? pncVisitNo}) =>
        PregnancySnapshotRow(
          patientId: id,
          facts: PregnancyFacts.empty,
          pncVisitNo: pncVisitNo,
        );

    test('PNC after the outcome continues the delivery episode', () async {
      final (_, snapshotDao, episodeDao) = await openTestDb();
      const patientId = 'po-then-pnc';
      final pw = await episodeDao.startNewEpisode(
        patientId: patientId,
        obstetric: row(patientId),
      );
      await episodeDao.closeEpisode(
        patientId: patientId,
        deliveryDateMillis: 7000,
      );

      final pnc = await episodeDao.updateLatestEpisode(
        patientId: patientId,
        patch: row(patientId, pncVisitNo: 1),
      );

      expect(pnc.id, pw.id);
      expect(pnc.isOpen, isFalse);
      expect(pnc.obstetric.deliveryDateMillis, 7000);
      final projected = await snapshotDao.byPatient(patientId);
      expect(projected?.deliveryDateMillis, 7000);
      expect(projected?.pncVisitNo, 1);
    });

    // PR #815 review: a mother first seen at PNC has already delivered,
    // so her episode must not read as an open pregnancy.
    test('PNC with no episode at all starts a closed one', () async {
      final (_, snapshotDao, episodeDao) = await openTestDb();
      const patientId = 'pnc-no-episode';
      final pnc = await episodeDao.updateLatestEpisode(
        patientId: patientId,
        patch: row(patientId, pncVisitNo: 1),
        deliveryDateMillis: 5000,
      );
      expect(pnc.isOpen, isFalse);
      expect(pnc.obstetric.deliveryDateMillis, 5000);
      expect(await episodeDao.openEpisodeFor(patientId), isNull);
      expect((await episodeDao.mostRecentFor(patientId))?.id, pnc.id);
      final projected = await snapshotDao.byPatient(patientId);
      expect(projected?.deliveryDateMillis, 5000);
      expect(projected?.pncVisitNo, 1);
    });

    test('PNC with no episode and no delivery date still starts closed',
        () async {
      final (_, _, episodeDao) = await openTestDb();
      const patientId = 'pnc-no-episode-no-date';
      final pnc = await episodeDao.updateLatestEpisode(
        patientId: patientId,
        patch: row(patientId, pncVisitNo: 1),
      );
      expect(pnc.isOpen, isFalse);
      expect(pnc.obstetric.deliveryDateMillis, isNull);
    });

    test('a later ANC after a PNC-only episode starts a fresh one', () async {
      final (_, _, episodeDao) = await openTestDb();
      const patientId = 'pnc-only-then-anc';
      final pnc = await episodeDao.updateLatestEpisode(
        patientId: patientId,
        patch: row(patientId, pncVisitNo: 1),
        deliveryDateMillis: 5000,
      );

      final anc = await episodeDao.updateOpenEpisode(
        patientId: patientId,
        patch: const PregnancySnapshotRow(
          patientId: patientId,
          facts: PregnancyFacts.empty,
          ancVisitNo: 1,
        ),
      );

      expect(anc.id, isNot(pnc.id));
      expect(anc.isOpen, isTrue);
      expect(anc.obstetric.deliveryDateMillis, isNull);
      expect(anc.obstetric.pncVisitNo, isNull);
      final kept = await episodeDao.byId(pnc.id);
      expect(kept?.isOpen, isFalse);
      expect(kept?.obstetric.ancVisitNo, isNull);
    });

    test('a later PNC continues the PNC-only episode', () async {
      final (_, _, episodeDao) = await openTestDb();
      const patientId = 'pnc-only-then-pnc';
      final first = await episodeDao.updateLatestEpisode(
        patientId: patientId,
        patch: row(patientId, pncVisitNo: 1),
        deliveryDateMillis: 5000,
      );
      final second = await episodeDao.updateLatestEpisode(
        patientId: patientId,
        patch: row(patientId, pncVisitNo: 2),
        deliveryDateMillis: 9999,
      );
      expect(second.id, first.id);
      expect(second.obstetric.pncVisitNo, 2);
      expect(second.obstetric.deliveryDateMillis, 5000);
    });

    test('a second outcome gets a new episode, the first is kept', () async {
      final (_, _, episodeDao) = await openTestDb();
      const patientId = 'second-outcome';
      final first = await episodeDao.closeEpisode(
        patientId: patientId,
        deliveryDateMillis: 1000,
      );

      final second = await episodeDao.closeEpisode(
        patientId: patientId,
        deliveryDateMillis: 9000,
        newEpisode: true,
      );

      expect(second.id, isNot(first.id));
      expect(second.obstetric.deliveryDateMillis, 9000);
      final mostRecent = await episodeDao.mostRecentFor(patientId);
      expect(mostRecent?.id, second.id);
    });
  });

  // LEAP-290 review: a direct delivery after an earlier pregnancy.
  test('a new outcome episode keeps nothing from the previous one', () async {
    final (_, snapshotDao, episodeDao) = await openTestDb();
    const patientId = 'direct-delivery-after-pregnancy';
    await episodeDao.startNewEpisode(
      patientId: patientId,
      obstetric: PregnancySnapshotRow(
        patientId: patientId,
        facts: const PregnancyFacts(highRiskPregnantWoman: true),
        lmpDate: 1000,
        eddDate: 2000,
        ancVisitNo: 4,
        pncVisitNo: 4,
      ),
    );
    await episodeDao.closeEpisode(
      patientId: patientId,
      deliveryDateMillis: 2000,
    );

    final b = await episodeDao.closeEpisode(
      patientId: patientId,
      deliveryDateMillis: DateTime(2026, 12, 10).millisecondsSinceEpoch,
      obstetricPatch: PregnancyOutcomeSnapshotMapper.fromPoData(
        patientId: patientId,
        data: CanonicalVisitData({'dateOfDelivery': '2026-12-10'}),
      ),
      newEpisode: true,
    );
    final pnc = await episodeDao.updateLatestEpisode(
      patientId: patientId,
      patch: PregnancySnapshotRow(
        patientId: patientId,
        facts: b.obstetric.facts,
        pncVisitNo: 1,
      ),
    );

    expect(pnc.id, b.id);
    final o = pnc.obstetric;
    expect(o.lmpDate, isNull);
    expect(o.eddDate, isNull);
    expect(o.ancVisitNo, isNull);
    expect(o.pncVisitNo, 1);
    expect(o.facts.highRiskPregnantWoman, isFalse);
    final projected = await snapshotDao.byPatient(patientId);
    expect(projected?.lmpDate, isNull);
    expect(projected?.pncVisitNo, 1);
  });

  test('mostRecentFor: on a started_at tie the later-inserted row wins',
      () async {
    final (app, _, episodeDao) = await openTestDb();
    const patientId = 'started-at-tie';
    PregnancyEpisodeRow row(String id) => PregnancyEpisodeRow(
          id: id,
          patientId: patientId,
          startedAt: 5000,
          obstetric: const PregnancySnapshotRow(
            patientId: patientId,
            facts: PregnancyFacts.empty,
          ),
        );
    // Inserted in the order that would lose on an id sort.
    await app.db.insert(AppDatabase.tablePregnancyEpisodes, row('b').toDb());
    await app.db.insert(AppDatabase.tablePregnancyEpisodes, row('a').toDb());
    expect((await episodeDao.mostRecentFor(patientId))!.id, 'a');
  });
}
