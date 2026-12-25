import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/api/api_client.dart';
import 'package:uhis_next/core/auth/auth_repository.dart';
import 'package:uhis_next/core/db/assessment_dao.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/features/visit/assessment_repository.dart';

class _FakeLocalDao extends Fake implements LocalAssessmentDao {
  _FakeLocalDao(this._byPatient);

  final Map<String, List<LocalAssessmentEntity>> _byPatient;

  @override
  Future<List<LocalAssessmentEntity>> getByPatientId(String patientId) async =>
      _byPatient[patientId] ?? const [];
}

class _FakeHistoryDao extends Fake implements AssessmentDao {
  _FakeHistoryDao(this._byPatient);

  final Map<String, List<AssessmentRow>> _byPatient;

  @override
  Future<Map<String, List<AssessmentRow>>> forMany(
    List<String> patientIds,
  ) async =>
      {for (final id in patientIds) id: _byPatient[id] ?? const []};
}

class _FakeApi extends Fake implements ApiClient {}

class _FakeAuth extends Fake implements AuthRepository {}

LocalAssessmentEntity _local(String id, String type) => LocalAssessmentEntity(
      id: id,
      householdMemberLocalId: 1,
      assessmentType: type,
      assessmentDetails: '{}',
    );

AssessmentRow _history(String id, String patientId, String kind) =>
    AssessmentRow(id: id, patientId: patientId, kind: kind, rawJson: '{}');

AssessmentRepository _repo({
  Map<String, List<LocalAssessmentEntity>> local = const {},
  Map<String, List<AssessmentRow>> history = const {},
}) =>
    AssessmentRepository(
      dao: _FakeLocalDao(local),
      api: _FakeApi(),
      auth: _FakeAuth(),
      historyDao: _FakeHistoryDao(history),
    );

void main() {
  group('AssessmentRepository.priorNcdVisitCount', () {
    test('is zero for an empty patient id', () async {
      expect(await _repo().priorNcdVisitCount(''), 0);
    });

    test('counts local NCD rows and synced NCD history', () async {
      final repo = _repo(
        local: {
          'p1': [_local('l1', 'NCD'), _local('l2', 'ANC')],
        },
        history: {
          'p1': [_history('h1', 'p1', 'NCD'), _history('h2', 'p1', 'ANC')],
        },
      );
      expect(await repo.priorNcdVisitCount('p1'), 2);
    });

    test('finds a visit filed only under the alternate id', () async {
      final repo = _repo(
        history: {
          'member-pk': [_history('h1', 'member-pk', 'NCD')],
        },
      );
      expect(await repo.priorNcdVisitCount('patient-id'), 0);
      expect(
        await repo.priorNcdVisitCount('patient-id', alsoId: 'member-pk'),
        1,
      );
    });

    test('counts a row returned under both ids once', () async {
      final shared = _local('l1', 'NCD');
      final repo = _repo(
        local: {
          'patient-id': [shared],
          'member-pk': [shared],
        },
      );
      expect(
        await repo.priorNcdVisitCount('patient-id', alsoId: 'member-pk'),
        1,
      );
    });
  });

  // LEAP-288: an NCD visit saved before the member had a patientId stays
  // under her local PK, and synced history is filed under that PK too. The
  // visit screen carries her patientId, so the follow-up check must look
  // under every id she is known by (Spice: prior NCD visit → follow-up).
  group('AssessmentRepository.hasPriorNcdAssessment', () {
    test('is false for no ids', () async {
      expect(await _repo().hasPriorNcdAssessment(''), isFalse);
    });

    test('finds a visit saved under the local PK before the patientId',
        () async {
      final repo = _repo(
        local: {
          '569': [_local('l1', 'NCD')],
        },
      );
      expect(await repo.hasPriorNcdAssessment('07007104022256'), isFalse);
      expect(
        await repo.hasPriorNcdAssessment(
          '07007104022256',
          extraIds: ['569', '980353'],
        ),
        isTrue,
      );
    });

    test('finds synced history filed under the local PK', () async {
      final repo = _repo(
        history: {
          '569': [_history('h1', '569', 'NCD')],
        },
      );
      expect(
        await repo.hasPriorNcdAssessment(
          '07007104022256',
          extraIds: ['569'],
        ),
        isTrue,
      );
    });

    test('ignores other programmes under any id', () async {
      final repo = _repo(
        local: {
          '569': [_local('l1', 'ANC')],
        },
        history: {
          '569': [_history('h1', '569', 'FAMILY_PLANNING')],
        },
      );
      expect(
        await repo.hasPriorNcdAssessment(
          '07007104022256',
          extraIds: ['569'],
        ),
        isFalse,
      );
    });
  });

  // LEAP-309: the Step 1 NCD lock reads the time of every NCD visit, from
  // this device and from synced history, under all of the member's ids.
  group('AssessmentRepository.ncdVisitTimes', () {
    final at = DateTime(2026, 12, 22, 10, 0);

    test('returns device and synced NCD visit times apart', () async {
      final repo = _repo(
        local: {
          '569': [
            LocalAssessmentEntity(
              id: 'l1',
              householdMemberLocalId: 569,
              assessmentType: 'NCD',
              assessmentDetails: '{}',
              createdAt: at,
            ),
          ],
        },
        history: {
          'p1': [
            AssessmentRow(
              id: 'h1',
              patientId: 'p1',
              kind: 'ncd',
              occurredAt: at.millisecondsSinceEpoch,
              rawJson: '{}',
            ),
          ],
        },
      );
      final times = await repo.ncdVisitTimes('p1', extraIds: ['569']);
      expect(times.device, [at]);
      expect(times.synced, [at]);
    });

    test('ignores NCD medical review and other programmes', () async {
      final repo = _repo(
        history: {
          'p1': [
            AssessmentRow(
              id: 'h1',
              patientId: 'p1',
              kind: 'NCD_MEDICAL_REVIEW',
              occurredAt: at.millisecondsSinceEpoch,
              rawJson: '{}',
            ),
            AssessmentRow(
              id: 'h2',
              patientId: 'p1',
              kind: 'ANC',
              occurredAt: at.millisecondsSinceEpoch,
              rawJson: '{}',
            ),
          ],
        },
      );
      final times = await repo.ncdVisitTimes('p1');
      expect(times.device, isEmpty);
      expect(times.synced, isEmpty);
    });
  });
}
