import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/pregnancy_snapshot_dao.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';

import '../../../helpers/fake_form_deps.dart';

/// PNC pregnancy-history read at submit (PR #814 review): a missing record
/// is "no ANC visits" (Spice `ancVisitNo ?: 0`); a failed read is unknown.
class _SnapshotDao implements PregnancySnapshotDao {
  _SnapshotDao({this.fail = false});
  final bool fail;

  @override
  Future<PregnancySnapshotRow?> byPatientOrMember(
    String patientId, {
    String? memberId,
  }) async {
    if (fail) throw StateError('db closed');
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not faked');
}

void main() {
  UnifiedFormNotifier notifier({required bool fail}) => buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: const ['pncMother'],
        pregnancySnapshotDao: _SnapshotDao(fail: fail),
      );

  test('no record: known, read as no ANC visits', () async {
    final n = notifier(fail: false);
    final read = await n.readPncHistoryForSubmit();
    expect(read.unknown, isFalse);
    expect(read.ancVisits, isNull);
    expect(read.enteredKeys, isEmpty);
  });

  test('read throws: unknown, keeps only what the SK typed, reported',
      () async {
    final reported = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = reported.add;
    addTearDown(() => FlutterError.onError = previous);

    final n = notifier(fail: true)
      ..applyPrefilledForTesting('parity', 2)
      ..updateField('livingChildren', 3);
    final read = await n.readPncHistoryForSubmit();

    expect(read.unknown, isTrue);
    expect(read.ancVisits, isNull);
    // Pre-filled parity is dropped; the living children the SK typed stay.
    expect(read.enteredKeys, {'livingChildren'});
    expect(reported, hasLength(1));
    expect(reported.single.exception, isA<StateError>());
  });
}
