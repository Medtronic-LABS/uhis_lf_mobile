/// Card-header LMP from an ANC scan fills the PW Profile `lmp` field when
/// PW Profile + ANC are opened together (LEAP-116).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:uhis_next/features/visit/anc/anc_visit_extraction_models.dart';
import 'package:uhis_next/features/visit/forms/unified_form_notifier.dart';

import '../../../helpers/fake_form_deps.dart';

String _isoDaysAgo(int days) => DateTime.now()
    .subtract(Duration(days: days))
    .toIso8601String()
    .substring(0, 10);

AncVisitExtraction _visit({String? lmp, double? weight}) =>
    AncVisitExtraction.fromJson({
      'weightKg': weight,
      'lmpDate': lmp,
    });

void main() {
  UnifiedFormNotifier? notifier;

  UnifiedFormNotifier build(List<String> forms) => buildTestNotifier(
        draftDao: FakeAssessmentDraftDao(),
        activeFormTypes: forms,
      );

  setUpAll(() => initializeDateFormatting());

  tearDown(() => notifier?.dispose());

  test('model parses lmpDate/eddDate and counts them as found', () {
    final v = AncVisitExtraction.fromJson(
        {'lmpDate': '2026-06-01', 'eddDate': '2027-03-08'});
    expect(v.lmpDate, DateTime(2026, 6, 1));
    expect(v.eddDate, DateTime(2027, 3, 8));
    expect(v.anyFieldFound, isTrue);
  });

  test('PW + ANC: scanned LMP fills lmp and ANC fields together', () {
    notifier = build(const ['pwProfile', 'anc']);
    final lmp = _isoDaysAgo(100);
    final applied =
        notifier!.applyScannedAncVisit(_visit(lmp: lmp, weight: 55));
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

  test('implausible LMP (future / older than 294 days) is skipped', () {
    notifier = build(const ['pwProfile', 'anc']);
    notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(-5)));
    notifier!.applyScannedAncVisit(_visit(lmp: _isoDaysAgo(400)));
    expect(notifier!.data.getValue('lmp'), isNull);
  });
}
