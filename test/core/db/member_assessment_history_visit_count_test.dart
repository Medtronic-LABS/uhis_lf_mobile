import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uhis_next/core/db/app_database.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/db/member_assessment_history_dao.dart';

/// #833: the SK's visit total, counted as one member on one local date.
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  const sk = 'sk-1';

  late AppDatabase app;
  late MemberAssessmentHistoryDao dao;

  setUp(() async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onCreate: AppDatabase.createSchema,
        singleInstance: false,
      ),
    );
    app = AppDatabase.forTesting(db);
    dao = MemberAssessmentHistoryDao(app);
  });

  tearDown(() => app.db.close());

  Future<void> member(int id, {String? fhirId, String? patientId}) =>
      app.db.insert(AppDatabase.tableMembers, {
        'id': id,
        'fhir_id': fhirId,
        'patient_id': patientId,
      });

  /// `m1`: local id 1, FHIR id `fhir-1`, patient id `pat-1`; `m2` likewise.
  Future<void> twoMembers() async {
    await member(1, fhirId: 'fhir-1', patientId: 'pat-1');
    await member(2, fhirId: 'fhir-2', patientId: 'pat-2');
  }

  /// A stored visit date: [hour]:[minute] local on day [day] of one month.
  String on(int day, {int hour = 12, int minute = 0}) =>
      DateTime(2026, 11, day, hour, minute).toUtc().toIso8601String();

  String daysAgo(int days) {
    final now = DateTime.now();
    return DateTime(
      now.year,
      now.month,
      now.day - days,
      12,
    ).toUtc().toIso8601String();
  }

  var encounter = 0;

  MemberAssessmentHistoryRow visit({
    int? memberId = 1,
    String? memberFhirId,
    String? date,
    String service = 'anc',
    String? practitionerId = sk,
    String? encounterId,
  }) => MemberAssessmentHistoryRow(
    memberId: memberId,
    memberFhirId: memberFhirId,
    visitDate: date ?? on(20),
    serviceProvided: service,
    encounterId: encounterId ?? 'enc-${encounter++}',
    practitionerId: practitionerId,
  );

  Future<int> count() => dao.countOwnVisits(practitionerId: sk);

  Future<bool> visitedToday(String patientId) =>
      dao.hasOwnVisitToday(practitionerId: sk, patientId: patientId);

  group('countOwnVisits', () {
    test('services on one day count once', () async {
      await twoMembers();
      await dao.upsertMany([visit(), visit(service: 'ncd')]);

      expect(await count(), 1);
    });

    test('days and members count separately', () async {
      await twoMembers();
      await dao.upsertMany([
        visit(),
        visit(date: on(21)),
        visit(memberId: 2),
      ]);

      expect(await count(), 3);
    });

    test("only the SK's stamped rows count", () async {
      await twoMembers();
      await dao.upsertMany([
        visit(),
        visit(date: on(21), practitionerId: 'sk-2'),
        visit(date: on(22), practitionerId: null),
      ]);

      expect(await count(), 1);
    });

    test('enrolment and medical review do not count', () async {
      await twoMembers();
      await dao.upsertMany([
        visit(service: 'Enrollment'),
        visit(
          date: on(21),
          service: MemberAssessmentHistoryDao.medicalReviewServices.first,
        ),
      ]);

      expect(await count(), 0);
    });

    test('device row and server copy count once', () async {
      await twoMembers();
      await dao.upsertMany([visit(encounterId: 'client-visit-1')]);
      await dao.upsertMany([
        visit(memberFhirId: 'fhir-1', encounterId: 'server-enc-1'),
      ]);

      expect(await count(), 1);
    });

    test('offline-registered member counts once', () async {
      await member(1);
      await dao.upsertMany([visit(encounterId: 'client-visit-1')]);
      await app.db.update(AppDatabase.tableMembers, {'fhir_id': 'fhir-1'});
      await dao.upsertMany([
        visit(
          memberId: null,
          memberFhirId: 'fhir-1',
          encounterId: 'server-enc-1',
        ),
      ]);

      expect(await count(), 1);
    });

    test('numeric local id does not collide with a FHIR id', () async {
      await member(7);
      await member(8, fhirId: '7');
      await dao.upsertMany([visit(memberId: 7), visit(memberId: 8)]);

      expect(await count(), 2);
    });

    test('full history replacement keeps the total', () async {
      await twoMembers();
      final rows = [
        visit(memberFhirId: 'fhir-1'),
        visit(memberFhirId: 'fhir-1', date: on(21)),
        visit(memberId: 2, memberFhirId: 'fhir-2'),
      ];
      await dao.upsertMany(rows, fromServer: true);
      final before = await count();

      await dao.upsertMany(rows, fromServer: true, replaceServerRows: true);

      expect(before, 3);
      expect(await count(), before);
    });

    test('late evening counts on the local date', () async {
      await twoMembers();
      // Only tells local from UTC dates when the tests run in a non-UTC zone.
      await dao.upsertMany([
        visit(date: on(20, hour: 0, minute: 15)),
        visit(date: on(20, hour: 23, minute: 30)),
        visit(date: on(20, hour: 23, minute: 45), service: 'ncd'),
      ]);

      expect(await count(), 1);
    });
  });

  group('hasOwnVisitToday', () {
    test('today is found by patient id and by FHIR id', () async {
      await twoMembers();
      await dao.upsertMany([visit(date: daysAgo(0))]);

      expect(await visitedToday('pat-1'), isTrue);
      expect(await visitedToday('fhir-1'), isTrue);
      expect(await visitedToday('pat-2'), isFalse);
      expect(await visitedToday('fhir-2'), isFalse);
    });

    test('yesterday or another SK is not today', () async {
      await twoMembers();
      await dao.upsertMany([
        visit(date: daysAgo(1)),
        visit(date: daysAgo(0), practitionerId: 'sk-2'),
      ]);

      expect(await visitedToday('pat-1'), isFalse);
    });

    test('a server row for a member not on the device is found', () async {
      await dao.upsertMany([
        visit(memberId: null, memberFhirId: 'fhir-9', date: daysAgo(0)),
      ]);

      expect(await visitedToday('fhir-9'), isTrue);
    });

    test('found by local id before the server assigns ids', () async {
      await member(1);
      await dao.upsertMany([visit(date: daysAgo(0))]);

      expect(await visitedToday('1'), isTrue);
    });

    // The dashboard and worklist open a visit with the local member id.
    test('found by local id once the member has a patient id', () async {
      await twoMembers();
      await dao.upsertMany([visit(date: daysAgo(0))]);

      expect(await visitedToday('1'), isTrue);
      expect(await visitedToday('2'), isFalse);
    });

    // Resolved in the order the app opens a patient: local id first.
    test("a local id wins over another member's server id", () async {
      await member(7, patientId: 'pat-7');
      await member(8, patientId: '7');
      await dao.upsertMany([visit(memberId: 8, date: daysAgo(0))]);

      expect(await visitedToday('7'), isFalse);

      await dao.upsertMany([visit(memberId: 7, date: daysAgo(0))]);

      expect(await visitedToday('7'), isTrue);
    });

    test('a row linked only by FHIR id is found by every id', () async {
      await twoMembers();
      await dao.upsertMany([
        visit(memberId: null, memberFhirId: 'fhir-1', date: daysAgo(0)),
      ]);

      expect(await visitedToday('1'), isTrue);
      expect(await visitedToday('pat-1'), isTrue);
      expect(await visitedToday('fhir-1'), isTrue);
      expect(await visitedToday('2'), isFalse);
      expect(await visitedToday('pat-2'), isFalse);
    });

    test('leaves the patients table untouched', () async {
      await twoMembers();
      await dao.upsertMany([visit(date: daysAgo(0))]);

      for (final id in ['1', 'pat-1', 'fhir-1', 'unknown']) {
        await visitedToday(id);
      }

      expect(await app.db.query(AppDatabase.tablePatients), isEmpty);
    });

    test('a blank id matches nobody', () async {
      await member(1, fhirId: '', patientId: '');
      await dao.upsertMany([visit(date: daysAgo(0))]);

      expect(await visitedToday(''), isFalse);
    });
  });

  test('saved on device', () async {
    await app.db.insert(
      LocalAssessmentDao.tableName,
      LocalAssessmentEntity(
        id: 'la-1',
        householdMemberLocalId: 1,
        assessmentType: 'ANC',
        assessmentDetails: '{}',
        otherDetails: jsonEncode({'encounterId': 'v1'}),
        createdAt: DateTime.now(),
      ).toDb(),
    );

    expect(await dao.isSavedOnDevice('v1'), isTrue);
    expect(await dao.isSavedOnDevice('v2'), isFalse);
  });
}
