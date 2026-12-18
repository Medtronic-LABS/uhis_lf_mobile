import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/local_assessment_dao.dart';
import 'package:uhis_next/core/sync/offline_push_service.dart';

/// LEAP-288 — Spice formatMemberForPnc: each member payload carries its own
/// unsynced assessments.
void main() {
  LocalAssessmentEntity visit(String id) => LocalAssessmentEntity(
        id: id,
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
}
