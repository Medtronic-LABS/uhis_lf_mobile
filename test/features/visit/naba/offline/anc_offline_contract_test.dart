import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/clinical/guidelines/guideline_models.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_offline_contract.dart';

void main() {
  final golden =
      jsonDecode(
            File(
              'test/fixtures/naba/offline_golden_v1.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final pack = GuidelinePack.fromJson({
    ...(golden['pack'] as Map<String, dynamic>),
    'scopes': golden['scopes'],
  });

  test('the contract pins 23 ids', () {
    expect(AncOfflineContract.sectionById.length, 23);
  });

  test('every contract id sits in its section in the golden pack', () {
    for (final e in AncOfflineContract.sectionById.entries) {
      final pointer = pack.byId(e.key);
      expect(pointer, isNotNull, reason: e.key);
      expect(
        AncOfflineContract.sectionKey(pointer!.section),
        e.value,
        reason: e.key,
      );
    }
    expect(AncOfflineContract.matches(pack), isTrue);
  });

  test('family-facing is decided by section, not id', () {
    GuidelinePointer at(String id, String section) =>
        GuidelinePointer(id: id, text: 't', section: section);
    expect(
      AncOfflineContract.isFamilyFacing(at('X-1', 'ANC-7 - Danger')),
      isTrue,
    );
    expect(
      AncOfflineContract.isFamilyFacing(at('ANC-7.1', 'ANC-4 - Exam')),
      isFalse,
    );
    expect(
      AncOfflineContract.isFamilyFacing(at('ANC-3.5', 'ANC-3 - Risk')),
      isFalse,
    );
  });
}
