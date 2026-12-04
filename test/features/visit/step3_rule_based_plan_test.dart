/// Step 3 characterisation of the rule-based (template) plan: the family
/// WhatsApp message the screen shows for each visit shape, with no AI plan and no stored guideline pack.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';

import '../../helpers/step3_harness.dart';

String _message(List<String> blocks) => [
  VisitFlowStrings.whatsappGreeting,
  ...blocks,
  '',
  VisitFlowStrings.whatsappClosing,
].join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n');

String _block(
  String header,
  List<String> bullets,
  String next, {
  String? afterHeader,
}) => [
  '',
  header,
  ?afterHeader,
  '',
  VisitFlowStrings.whatsappRemindersHeader,
  ...bullets,
  '',
  next,
].join('\n');

String _anc({int? gw}) => _block(
  VisitFlowStrings.whatsappAncHeader,
  [
    VisitFlowStrings.whatsappAncBullet1,
    VisitFlowStrings.whatsappAncBullet2,
    VisitFlowStrings.whatsappAncBullet3,
    VisitFlowStrings.whatsappAncBullet4,
    VisitFlowStrings.whatsappAncBullet5,
  ],
  VisitFlowStrings.whatsappAncNextVisit,
  afterHeader: gw == null
      ? null
      : VisitFlowStrings.whatsappAncGestationalAge(gw),
);

String _ncd() => _block(VisitFlowStrings.whatsappNcdHeader, [
  VisitFlowStrings.whatsappNcdBullet1,
  VisitFlowStrings.whatsappNcdBullet2,
  VisitFlowStrings.whatsappNcdBullet3,
  VisitFlowStrings.whatsappNcdBullet4,
  VisitFlowStrings.whatsappNcdBullet5,
], VisitFlowStrings.whatsappNcdNextVisit);

String _pnc() => _block(VisitFlowStrings.whatsappPncHeader, [
  VisitFlowStrings.whatsappPncBullet1,
  VisitFlowStrings.whatsappPncBullet2,
  VisitFlowStrings.whatsappPncBullet3,
  VisitFlowStrings.whatsappPncBullet4,
], VisitFlowStrings.whatsappPncNextVisit);

String _imci() => _block(VisitFlowStrings.whatsappImciHeader, [
  VisitFlowStrings.whatsappImciBullet1,
  VisitFlowStrings.whatsappImciBullet2,
  VisitFlowStrings.whatsappImciBullet3,
], VisitFlowStrings.whatsappImciNextVisit);

String _tb() => _block(VisitFlowStrings.whatsappTbHeader, [
  VisitFlowStrings.whatsappTbBullet1,
  VisitFlowStrings.whatsappTbBullet2,
  VisitFlowStrings.whatsappTbBullet3,
], VisitFlowStrings.whatsappTbNextCheck);

String _routine() => [
  '',
  VisitFlowStrings.whatsappRoutineHeader,
  VisitFlowStrings.whatsappRoutineBody,
  '',
  VisitFlowStrings.whatsappRoutineNextVisit,
].join('\n');

NabaReferralAssessment _assessment(String type) =>
    NabaReferralAssessment(assessmentType: type, referralInputs: const {});

void main() {
  final savedLanguage = AppLocale.current;
  setUp(() => AppLocale.current = AppLanguage.english);
  tearDown(() => AppLocale.current = savedLanguage);

  Future<void> expectPlan(
    WidgetTester tester, {
    required String whatsapp,
    required Set<Programme> programmes,
    int? gestationalWeeks,
    List<NabaReferralAssessment> assessments = const [],
  }) async {
    await pumpVisitFlowAtStep3(
      tester,
      gestationalWeeks: gestationalWeeks,
      confirmedProgrammes: programmes,
      nabaReferralAssessments: assessments,
    );
    expect(find.text(whatsapp, skipOffstage: false), findsOneWidget);
  }

  testWidgets('ANC only, with gestational age', (tester) async {
    await expectPlan(
      tester,
      programmes: {Programme.anc},
      gestationalWeeks: 20,
      whatsapp: _message([_anc(gw: 20)]).trim(),
    );
  });

  testWidgets('ANC only, without gestational age', (tester) async {
    await expectPlan(
      tester,
      programmes: {Programme.anc},
      whatsapp: _message([_anc()]).trim(),
    );
  });

  testWidgets('ANC + NCD keeps both programmes in order', (tester) async {
    await expectPlan(
      tester,
      programmes: {Programme.anc, Programme.ncd},
      gestationalWeeks: 30,
      whatsapp: _message([_anc(gw: 30), _ncd()]).trim(),
    );
  });

  testWidgets('NCD only', (tester) async {
    await expectPlan(
      tester,
      programmes: {Programme.ncd},
      whatsapp: _message([_ncd()]).trim(),
    );
  });

  testWidgets('PNC only', (tester) async {
    await expectPlan(
      tester,
      programmes: {Programme.pnc},
      whatsapp: _message([_pnc()]).trim(),
    );
  });

  testWidgets('IMCI only', (tester) async {
    await expectPlan(
      tester,
      programmes: {Programme.imci},
      whatsapp: _message([_imci()]).trim(),
    );
  });

  testWidgets('TB only', (tester) async {
    await expectPlan(
      tester,
      programmes: {Programme.tb},
      whatsapp: _message([_tb()]).trim(),
    );
  });

  testWidgets('no programme: routine message', (tester) async {
    await expectPlan(
      tester,
      programmes: const {},
      whatsapp: _message([_routine()]).trim(),
    );
  });

  // The family message follows the plan's programmes (ProgrammeSet.forPlan),
  // like the plan itself: a delivery visit must not send antenatal reminders.
  testWidgets('pregnancy outcome only: message has no ANC block', (
    tester,
  ) async {
    await expectPlan(
      tester,
      programmes: {Programme.anc},
      assessments: [_assessment('PREGNANCYOUTCOME')],
      whatsapp: _message([_routine()]).trim(),
    );
  });

  testWidgets('pregnancy outcome + PNC mother: message has the PNC block', (
    tester,
  ) async {
    await expectPlan(
      tester,
      programmes: {Programme.anc},
      assessments: [_assessment('PREGNANCYOUTCOME'), _assessment('PNC_MOTHER')],
      whatsapp: _message([_pnc()]).trim(),
    );
  });
}
