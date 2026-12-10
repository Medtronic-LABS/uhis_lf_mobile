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

  test('every checklist section is anchored by a contract id', () {
    final anchored = {
      ...AncOfflineContract.sectionById.values,
      ...AncOfflineContract.checklistAnchors.values,
    };
    expect(anchored.containsAll(AncOfflineContract.checklistSections), isTrue);
    expect(AncOfflineContract.checklistAnchors, {
      'ANC-10.1': 'ANC-10',
      'ANC-11.1': 'ANC-11',
      'ANC-12.1': 'ANC-12',
    });
    for (final e in AncOfflineContract.checklistAnchors.entries) {
      expect(
        AncOfflineContract.sectionKey(pack.byId(e.key)!.section),
        e.value,
        reason: e.key,
      );
    }
  });

  test('the heading map is the golden pack headings, key by key', () {
    final golden = {
      for (final p in pack.pointers)
        AncOfflineContract.sectionKey(p.section): p.section,
    };
    expect(AncOfflineContract.sectionHeadings, {
      for (final key in AncOfflineContract.sectionHeadings.keys)
        key: golden[key],
    });
    expect(AncOfflineContract.sectionHeadings.keys.toSet(), {
      ...AncOfflineContract.sectionById.values,
      ...AncOfflineContract.checklistAnchors.values,
    });
  });

  test('a reworded heading is refused', () {
    final reworded = GuidelinePack(
      programme: pack.programme,
      packVersion: pack.packVersion,
      packHash: pack.packHash,
      source: pack.source,
      pointers: [
        for (final p in pack.pointers)
          p.section.startsWith('ANC-5 ')
              ? GuidelinePointer(
                  id: p.id,
                  text: p.text,
                  section: 'ANC-5 \u2014 Care in pregnancy',
                  bn: p.bn,
                  trimesters: p.trimesters,
                  minWeeks: p.minWeeks,
                )
              : p,
      ],
      scopes: pack.scopes,
    );
    expect(AncOfflineContract.matches(reworded), isFalse);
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

  test(
    'checklist sections are exactly those of the golden staged pointers',
    () {
      final staged = {
        for (final p in pack.pointers)
          if (p.isStaged) AncOfflineContract.sectionKey(p.section),
      };
      expect(staged, {'ANC-2', 'ANC-5', 'ANC-6', 'ANC-10', 'ANC-11', 'ANC-12'});
      expect(AncOfflineContract.checklistSections, staged);
    },
  );

  test('a checklist line is family-facing by its section only', () {
    GuidelinePointer at(String section) =>
        GuidelinePointer(id: 'X-1', text: 't', section: section);
    expect(
      AncOfflineContract.isChecklistFamilyFacing(at('ANC-5 - Diet')),
      isTrue,
    );
    expect(
      AncOfflineContract.isChecklistFamilyFacing(at('ANC-12 - Pack')),
      isTrue,
    );
    expect(
      AncOfflineContract.isChecklistFamilyFacing(at('ANC-4 - Exam')),
      isFalse,
    );
    expect(
      AncOfflineContract.isChecklistFamilyFacing(at('ANC-3 - Risk')),
      isFalse,
    );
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
