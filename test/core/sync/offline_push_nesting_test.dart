import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/sync/offline_push_service.dart';

/// LEAP-288 — Spice formatMemberForPnc: each member payload carries its own
/// unsynced assessments.
void main() {
  LocalAssessmentEntity visit(String id, {int? reference}) =>
      LocalAssessmentEntity(
        id: id,
        referenceId: reference,
        householdMemberLocalId: 7,
        assessmentType: 'ANC',
        assessmentDetails: '{}',
      );

  test('assessments go into the member with the same referenceId', () {
    final rina = <String, dynamic>{'referenceId': '7', 'assessments': []};
    final asha = <String, dynamic>{'referenceId': '8', 'assessments': []};

    final ids = OfflinePushService.nestAssessments(
      [rina, asha],
      {
        '7': [visit('a1'), visit('a2')],
      },
      (e) => {'id': e.id},
    );

    expect(ids, ['a1', 'a2']);
    expect(rina['assessments'], [
      {'id': 'a1'},
      {'id': 'a2'},
    ]);
    expect(asha['assessments'], isEmpty);
  });

  test('a member not in the payload: its ids are not returned', () {
    final ids = OfflinePushService.nestAssessments(
      [
        {'referenceId': '8', 'assessments': []},
      ],
      {
        '7': [visit('a1')],
      },
      (e) => {'id': e.id},
    );

    expect(ids, isEmpty);
  });

  group('after the poll, nested assessments get their status too', () {
    final top = visit('top', reference: 1);
    final nested = visit('nested', reference: 2);
    List<LocalAssessmentEntity> polled() =>
        OfflinePushService.polledAssessments(
          ready: [top],
          nested: {
            '7': [nested],
          },
          nestedIds: ['nested'],
        );

    test('both lists are polled', () {
      expect(polled().map((e) => e.id), ['top', 'nested']);
    });

    test('a nested one never placed in a member is not polled', () {
      final list = OfflinePushService.polledAssessments(
        ready: const [],
        nested: {
          '7': [nested],
        },
        nestedIds: const [],
      );
      expect(list, isEmpty);
    });

    test('server says Failed for the nested one: it is marked failed', () {
      final v = OfflinePushService.assessmentVerdicts(
        polled(),
        statusByReference: {1: 'Success', 2: 'Failed'},
        batchSucceeded: false,
      );
      expect(v.succeeded, ['top']);
      expect(v.failed, ['nested']);
    });

    test('no status row: the batch verdict decides', () {
      final ok = OfflinePushService.assessmentVerdicts(
        polled(),
        statusByReference: const {},
        batchSucceeded: true,
      );
      expect(ok.succeeded, ['top', 'nested']);
      final bad = OfflinePushService.assessmentVerdicts(
        polled(),
        statusByReference: const {},
        batchSucceeded: false,
      );
      expect(bad.failed, ['top', 'nested']);
    });
  });
}
