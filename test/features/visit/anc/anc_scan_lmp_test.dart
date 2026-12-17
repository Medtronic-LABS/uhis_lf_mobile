/// Card-header LMP from an ANC scan fills the PW Profile `lmp` field when
/// PW Profile + ANC are opened together (LEAP-116).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:uhis_next/features/visit/anc/anc_visit_extraction_models.dart';
import 'package:uhis_next/features/visit/anc/scanned_lmp_skip.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';

import '../../../helpers/fake_form_deps.dart';

String _isoDaysAgo(int days) => DateTime.now()
    .subtract(Duration(days: days))
    .toIso8601String()
    .substring(0, 10);

String _isoPlusDays(String iso, int days) => DateTime.parse(
  iso,
).add(Duration(days: days)).toIso8601String().substring(0, 10);

AncVisitExtraction _visit({String? lmp, String? edd, double? weight}) =>
    AncVisitExtraction.fromJson({
      'weightKg': weight,
      'lmpDate': lmp,
      'eddDate': edd,
    });

void main() {
  UnifiedFormNotifier? notifier;

  // [strict] turns on AppConfig.ancScanRejectImplausibleLmp (off by default).
  UnifiedFormNotifier build(List<String> forms, {bool strict = false}) =>
      buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: forms,
        rejectImplausibleScannedLmp: strict,
      );

  setUpAll(() => initializeDateFormatting());

  tearDown(() => notifier?.dispose());

  test('model parses lmpDate/eddDate', () {
    final v = AncVisitExtraction.fromJson({
      'lmpDate': '2026-06-01',
      'eddDate': '2027-03-08',
    });
    expect(v.lmpDate, DateTime(2026, 6, 1));
    expect(v.eddDate, DateTime(2027, 3, 8));
  });

  test('a header-only scan (no visit column data) is not a found scan', () {
    final headerOnly = AncVisitExtraction.fromJson({
      'lmpDate': '2026-06-01',
      'eddDate': '2027-03-08',
    });
    expect(headerOnly.anyFieldFound, isFalse);
    expect(_visit(lmp: '2026-06-01', weight: 55).anyFieldFound, isTrue);
  });

  test('PW + ANC: scanned LMP fills lmp and ANC fields together', () {
    notifier = build(const ['pwProfile', 'anc']);
    final lmp = _isoDaysAgo(100);
    final applied = notifier!.applyScannedAncVisit(
      _visit(lmp: lmp, weight: 55),
    );
    expect(applied, 2);
    expect(notifier!.data.getValue('lmp'), lmp);
    expect(notifier!.data.getValue('weight'), 55.0);
    expect(notifier!.lmpDate, isNotNull);
    expect(notifier!.gestationalWeeks, 14);
  });

  test('ANC only: LMP is not written', () {
    notifier = build(const ['anc']);
    notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(100), weight: 55));
    expect(notifier!.data.getValue('lmp'), isNull);
  });

  test('SK-entered LMP is never overwritten', () {
    notifier = build(const ['pwProfile', 'anc']);
    final mine = _isoDaysAgo(90);
    notifier!.updateField('lmp', mine);
    notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(100)));
    expect(notifier!.data.getValue('lmp'), mine);
  });

  test('strict: implausible LMP (future / older than 294 days) is skipped', () {
    notifier = build(const ['pwProfile', 'anc'], strict: true);
    notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(-5)));
    notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(400)));
    expect(notifier!.data.getValue('lmp'), isNull);
  });

  // A too-recent LMP is rejected whatever the switch says: filling it in
  // would clear the pregnancy details the SK typed.
  for (final strict in [false, true]) {
    final mode = strict ? 'strict' : 'default';

    test('$mode: 42-day boundary: 41 days is skipped, 42 days is applied', () {
      notifier = build(const ['pwProfile', 'anc'], strict: strict);
      notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(41), weight: 55));
      expect(notifier!.data.getValue('lmp'), isNull);
      expect(notifier!.lastScanLmpSkip, ScannedLmpSkip.tooRecent);
      expect(notifier!.lastScanLmpWarnings, isEmpty);

      final lmp = _isoDaysAgo(42);
      notifier!.applyScannedAncVisit(_visit(lmp: lmp, weight: 55));
      expect(notifier!.data.getValue('lmp'), lmp);
      expect(notifier!.lastScanLmpSkip, isNull);
    });

    test(
      '$mode: a recent (misread) LMP does not clear pregnancy details the SK typed',
      () {
        notifier = build(const ['pwProfile', 'anc'], strict: strict);
        notifier!.updateField('gravida', 2);
        expect(notifier!.data.getValue('gravida'), 2);

        notifier!.applyScannedAncVisit(
          _visit(lmp: _isoDaysAgo(20), weight: 55),
        );

        expect(notifier!.data.getValue('lmp'), isNull);
        expect(notifier!.data.getValue('gravida'), 2);
        expect(notifier!.lastScanLmpSkip, ScannedLmpSkip.tooRecent);
      },
    );

    test('$mode: a future LMP is skipped as too recent', () {
      notifier = build(const ['pwProfile', 'anc'], strict: strict);
      notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(-5), weight: 55));
      expect(notifier!.data.getValue('lmp'), isNull);
      expect(notifier!.lastScanLmpSkip, ScannedLmpSkip.tooRecent);
      expect(notifier!.lastScanLmpWarnings, isEmpty);
    });
  }

  test('LMP is applied when the card EDD agrees with LMP + 280 days', () {
    notifier = build(const ['pwProfile', 'anc']);
    final lmp = _isoDaysAgo(100);
    notifier!.applyScannedAncVisit(
      _visit(lmp: lmp, edd: _isoPlusDays(lmp, 283), weight: 55),
    );
    expect(notifier!.data.getValue('lmp'), lmp);
  });

  test(
    'LMP is applied when the EDD was re-dated within 3 weeks (late ANC)',
    () {
      notifier = build(const ['pwProfile', 'anc']);
      final lmp = _isoDaysAgo(170);
      notifier!.applyScannedAncVisit(
        _visit(lmp: lmp, edd: _isoPlusDays(lmp, 280 - 18), weight: 55),
      );
      expect(notifier!.data.getValue('lmp'), lmp);
    },
  );

  test(
    'strict: LMP is skipped when the card EDD disagrees by more than 3 weeks',
    () {
      notifier = build(const ['pwProfile', 'anc'], strict: true);
      final lmp = _isoDaysAgo(100);
      notifier!.applyScannedAncVisit(
        _visit(lmp: lmp, edd: _isoPlusDays(lmp, 280 + 30), weight: 55),
      );
      expect(notifier!.data.getValue('lmp'), isNull);
      expect(notifier!.data.getValue('weight'), 55.0);
    },
  );

  test('LMP is applied when the card EDD is a year or more from today', () {
    // The empty EDD box prints a 00/00/2024 placeholder read as a real date.
    notifier = build(const ['pwProfile', 'anc']);
    final lmp = _isoDaysAgo(179);
    notifier!.applyScannedAncVisit(
      _visit(lmp: lmp, edd: _isoDaysAgo(1200), weight: 55),
    );
    expect(notifier!.data.getValue('lmp'), lmp);
    expect(notifier!.lastScanLmpSkip, isNull);
  });

  test('LMP 5-6 months before the scan is applied (late first ANC)', () {
    notifier = null; // the previous test's tearDown already disposed it
    for (final days in [150, 180, 210, 294]) {
      notifier?.dispose();
      notifier = build(const ['pwProfile', 'anc']);
      final lmp = _isoDaysAgo(days);
      notifier!.applyScannedAncVisit(_visit(lmp: lmp, weight: 55));
      expect(notifier!.data.getValue('lmp'), lmp, reason: '$days days');
    }
  });

  test('strict: LMP one day past the 294-day field limit is skipped', () {
    notifier = build(const ['pwProfile', 'anc'], strict: true);
    notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(295), weight: 55));
    expect(notifier!.data.getValue('lmp'), isNull);
  });

  test(
    'strict: skip reason reported: not read, too recent, too old, EDD mismatch',
    () {
      notifier = build(const ['pwProfile', 'anc'], strict: true);
      notifier!.applyScannedAncVisit(_visit(weight: 55));
      expect(notifier!.lastScanLmpSkip, ScannedLmpSkip.notRead);
      notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(20)));
      expect(notifier!.lastScanLmpSkip, ScannedLmpSkip.tooRecent);
      notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(400)));
      expect(notifier!.lastScanLmpSkip, ScannedLmpSkip.tooOld);
      final lmp = _isoDaysAgo(100);
      notifier!.applyScannedAncVisit(
        _visit(lmp: lmp, edd: _isoPlusDays(lmp, 280 + 40)),
      );
      expect(notifier!.lastScanLmpSkip, ScannedLmpSkip.eddMismatch);
      notifier!.applyScannedAncVisit(_visit(lmp: lmp));
      expect(notifier!.lastScanLmpSkip, isNull);
    },
  );

  test('no skip reason without PW Profile or when the SK set the LMP', () {
    notifier = build(const ['anc']);
    notifier!.applyScannedAncVisit(_visit(weight: 55));
    expect(notifier!.lastScanLmpSkip, isNull);
    notifier = build(const ['pwProfile', 'anc']);
    notifier!.updateField('lmp', _isoDaysAgo(90));
    notifier!.applyScannedAncVisit(_visit(weight: 55));
    expect(notifier!.lastScanLmpSkip, isNull);
  });
  test('default: an LMP older than 294 days is filled in with a warning', () {
    notifier = null; // the previous test's tearDown already disposed it
    for (final days in [295, 400]) {
      notifier?.dispose();
      notifier = build(const ['pwProfile', 'anc']);
      final lmp = _isoDaysAgo(days);
      notifier!.applyScannedAncVisit(_visit(lmp: lmp, weight: 55));
      expect(notifier!.data.getValue('lmp'), lmp, reason: '$days days');
      expect(notifier!.lastScanLmpSkip, isNull, reason: '$days days');
      expect(notifier!.lastScanLmpWarnings, [
        ScannedLmpWarning.tooOld,
      ], reason: '$days days');
    }
  });

  test(
    'default: an LMP that disagrees with the card EDD is filled in with a warning',
    () {
      notifier = build(const ['pwProfile', 'anc']);
      final lmp = _isoDaysAgo(100);
      notifier!.applyScannedAncVisit(
        _visit(lmp: lmp, edd: _isoPlusDays(lmp, 280 + 30), weight: 55),
      );
      expect(notifier!.data.getValue('lmp'), lmp);
      expect(notifier!.lastScanLmpSkip, isNull);
      expect(notifier!.lastScanLmpWarnings, [ScannedLmpWarning.eddMismatch]);
    },
  );

  test('default: an LMP failing both checks carries both warnings', () {
    notifier = build(const ['pwProfile', 'anc']);
    final lmp = _isoDaysAgo(400);
    notifier!.applyScannedAncVisit(
      _visit(lmp: lmp, edd: _isoDaysAgo(10), weight: 55),
    );
    expect(notifier!.data.getValue('lmp'), lmp);
    expect(notifier!.lastScanLmpWarnings, [
      ScannedLmpWarning.tooOld,
      ScannedLmpWarning.eddMismatch,
    ]);
  });

  test(
    'default: a plausible LMP has no warning, and a later scan clears an earlier warning',
    () {
      // One notifier throughout. The scans that clear the warning return
      // before the warnings are recomputed (LMP not read, too recent), so
      // only the reset at the top of the LMP step can clear it.
      notifier = build(const ['pwProfile', 'anc']);
      notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(400)));
      expect(notifier!.lastScanLmpWarnings, isNotEmpty);
      notifier!.applyScannedAncVisit(_visit(weight: 55));
      expect(notifier!.lastScanLmpWarnings, isEmpty);
      expect(notifier!.lastScanLmpSkip, ScannedLmpSkip.notRead);

      notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(400)));
      expect(notifier!.lastScanLmpWarnings, isNotEmpty);
      notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(20)));
      expect(notifier!.lastScanLmpWarnings, isEmpty);
      expect(notifier!.lastScanLmpSkip, ScannedLmpSkip.tooRecent);

      final lmp = _isoDaysAgo(100);
      notifier!.applyScannedAncVisit(_visit(lmp: lmp, weight: 55));
      expect(notifier!.data.getValue('lmp'), lmp);
      expect(notifier!.lastScanLmpWarnings, isEmpty);
      expect(notifier!.lastScanLmpSkip, isNull);
    },
  );

  test('default: SK-entered LMP is never overwritten, even with a warning', () {
    notifier = build(const ['pwProfile', 'anc']);
    final mine = _isoDaysAgo(90);
    notifier!.updateField('lmp', mine);
    notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(400)));
    expect(notifier!.data.getValue('lmp'), mine);
    expect(notifier!.lastScanLmpWarnings, isEmpty);
  });
}
