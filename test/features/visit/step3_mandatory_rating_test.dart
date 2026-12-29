/// Step 3 widget tests for the mandatory counselling rating (LEAP-242): which
/// ways out open the rating sheet, what happens after a vote, and when nothing
/// is asked.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/analytics/analytics.dart';
import 'package:uhis_next/core/analytics/analytics_events.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/db/member_assessment_history_dao.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/core/telemetry/visit_content_dao.dart';
import 'package:uhis_next/core/telemetry/visit_content_entry.dart';
import 'package:uhis_next/core/telemetry/visit_content_service.dart';
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/naba_plan_source.dart';
import 'package:uhis_next/features/visit/rating/counselling_reason_grid.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_gate.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_sheet.dart';

import '../../helpers/step3_harness.dart';

class _CapturingSink implements AnalyticsSink {
  final events = <(String, Map<String, Object>)>[];

  @override
  Future<void> logEvent(String name, Map<String, Object> params) async =>
      events.add((name, params));

  @override
  Future<void> logScreen(String screenName, String? screenClass) async {}

  @override
  Future<void> setUserId(String? id) async {}

  @override
  Future<void> setUserProperty(String name, String? value) async {}
}

/// Every read fails the way a closed database does.
class _ClosedHistory extends Fake implements MemberAssessmentHistoryDao {
  @override
  Future<int> countOwnVisits({required String practitionerId}) async =>
      throw StateError('closed');

  @override
  Future<bool> hasOwnVisitToday({
    required String practitionerId,
    required String patientId,
  }) async => throw StateError('closed');

  @override
  Future<bool> isSavedOnDevice(String visitId) async =>
      throw StateError('closed');
}

class _StoredVote extends Fake implements VisitContentDao {
  _StoredVote({this.reasons});

  final List<String>? reasons;

  @override
  Future<VisitContentEntry?> byVisitUuid(String visitUuid) async =>
      VisitContentEntry(
        id: 'row-1',
        visitUuid: visitUuid,
        patientId: 'p1',
        occurredAt: 0,
        helpfulnessVote: VisitContentHelpfulnessVote.down,
        helpfulnessReasons: reasons,
      );
}

/// Records the votes; [stored] decides when, or whether, storing one finishes,
/// and whether it was written.
class _Votes extends Fake implements VisitContentService {
  _Votes({Future<bool> Function()? stored})
    : _stored = stored ?? (() async => true);

  final Future<bool> Function() _stored;
  final votes = <String>[];
  final reasons = <List<String>?>[];

  @override
  Future<bool> recordHelpfulnessVote({
    required String visitUuid,
    required String patientId,
    required String vote,
    List<String>? reasons,
  }) {
    votes.add(vote);
    this.reasons.add(reasons);
    return _stored();
  }

  @override
  Future<void> recordSummaryStarted({
    required String visitUuid,
    required String patientId,
    DateTime? startedAt,
  }) async {}

  @override
  Future<void> recordSummaryCompleted({
    required String visitUuid,
    required String patientId,
    String? whatsappSummary,
    String? referralRecommendation,
    DateTime? endedAt,
  }) async {}
}

NabaResponse _online(String message) => NabaResponse(
  requestId: 'v1',
  modelVersion: 'naba-spice-next-ai-1',
  generatedAt: 'now',
  rationale: const NabaRationale(
    guidelineIds: [],
    sourceObservations: [],
    modelVersion: 'naba-spice-next-ai-1',
    confidence: 0.9,
    humanReviewRequired: false,
  ),
  visitSummary: const NabaVisitSummary(title: 'Title', summary: 'Summary'),
  counselling: const ['Counselling line'],
  followUp: const [
    NabaFollowUpItem(activity: 'Follow-up', timeline: 'In 1 week'),
  ],
  whatsappSummary: message,
);

NabaPlanSource _source([Future<NabaResponse>? response]) => NabaPlanSource(
  online: (_) => response ?? Future.value(_online('Online whatsapp')),
  offline: (_) async => null,
  offlineEnabled: false,
  serverOfflineEnabled: () async => false,
);

_CapturingSink _capture() {
  final sink = _CapturingSink();
  Analytics.sink = sink;
  addTearDown(() => Analytics.sink = null);
  return sink;
}

/// `rating_required` of each `helpful_vote`, in order.
List<Object?> _required(_CapturingSink sink) => [
  for (final (name, params) in sink.events)
    if (name == AnalyticsEvent.helpfulVote)
      params[AnalyticsParam.ratingRequired],
];

/// Parameters of each `helpfulness_reason`, in order.
List<Map<String, Object>> _reasonEvents(_CapturingSink sink) => [
  for (final (name, params) in sink.events)
    if (name == AnalyticsEvent.helpfulnessReason) params,
];

List<Object?> _reasonCodes(_CapturingSink sink) => [
  for (final params in _reasonEvents(sink))
    params[AnalyticsParam.helpfulnessReason],
];

FakeRatingGate _due() => FakeRatingGate(isDue: () async => true);

final _thumbUp = find.byIcon(Icons.thumb_up_alt_outlined);
final _thumbDown = find.byIcon(Icons.thumb_down_alt_outlined);

Finder get _save =>
    find.widgetWithText(OutlinedButton, NabaStrings.acceptProposal);

final _sheet = find.byType(CounsellingRatingSheet);
Finder _inSheet(Finder finder) => find.descendant(of: _sheet, matching: finder);
Finder get _like => _inSheet(find.text(NabaStrings.helpfulOption.first));
Finder get _dislike => _inSheet(find.text(NabaStrings.notHelpfulOption.first));
Finder get _tag => _inSheet(find.text(NabaStrings.ratingRequiredTag));
final _submit = _inSheet(find.byType(FilledButton));
Finder _chip(String label) => _inSheet(find.widgetWithText(CounsellingReasonOption, label));

const _likedColor = Color(0xFF16A34A);
const _dislikedColor = Color(0xFFDC2626);
const _tooLong = [VisitContentHelpfulnessReason.tooLong];

Future<void> _rateUp(WidgetTester tester) async {
  await _tap(tester, _like);
  await _tap(tester, _submit);
}

/// Chooses a reason on the sheet, already on Not helpful, and submits.
Future<void> _submitReason(WidgetTester tester) async {
  await _tap(tester, _chip(NabaStrings.reasonTooLong));
  await _tap(tester, _submit);
}

Future<void> _rateDown(WidgetTester tester) async {
  await _tap(tester, _dislike);
  await _submitReason(tester);
}

Future<void> _systemBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await settleStep3(tester);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settleStep3(tester);
}

/// The leave dialog opens and confirming it reaches Home.
Future<void> _expectBackLeaves(WidgetTester tester) async {
  await _systemBack(tester);
  expect(_sheet, findsNothing);
  await _tap(tester, find.text(VisitFlowStrings.discardConfirmCta));
  expect(find.text('home-route'), findsOneWidget);
}

Future<FakeAssessmentRepository> _pumpDue(
  WidgetTester tester, {
  VisitContentService? votes,
  String? householdId,
  List<HouseholdMemberEntity> householdMembers = const [],
}) async {
  final assessments = FakeAssessmentRepository();
  await pumpVisitFlowAtStep3(
    tester,
    planSource: _source(),
    ratingGate: _due(),
    visitContentService: votes,
    assessments: assessments,
    householdId: householdId,
    householdMembers: householdMembers,
  );
  return assessments;
}

const _household = [
  HouseholdMemberEntity(id: 'm1', patientId: 'p1', name: 'Test Patient'),
  HouseholdMemberEntity(id: 'm2', patientId: 'p2', name: 'Relative'),
];

void main() {
  testWidgets('due: Save is enabled and asks for a rating', (tester) async {
    final assessments = await _pumpDue(tester);
    expect(tester.widget<OutlinedButton>(_save).onPressed, isNotNull);
    expect(_sheet, findsNothing);

    await _tap(tester, _save);

    expect(_tag, findsOneWidget);
    expect(_like, findsOneWidget);
    expect(_dislike, findsOneWidget);
    expect(_inSheet(find.byType(CounsellingReasonOption)), findsNothing);
    expect(_inSheet(find.text('Online whatsapp')), findsNothing);
    expect(tester.widget<FilledButton>(_submit).onPressed, isNull);
    expect(assessments.saves, 0);
    expect(find.text('home-route'), findsNothing);
  });

  for (final (name, rate, vote, reasons) in [
    ('helpful', _rateUp, VisitContentHelpfulnessVote.up, null),
    ('not helpful', _rateDown, VisitContentHelpfulnessVote.down, _tooLong),
  ]) {
    testWidgets('$name records the rating and the save continues', (
      tester,
    ) async {
      final sink = _capture();
      final votes = _Votes();
      final assessments = await _pumpDue(tester, votes: votes);
      await _tap(tester, _save);

      await rate(tester);

      expect(votes.votes, [vote]);
      expect(votes.reasons, [reasons]);
      expect(_required(sink), ['true']);
      expect(assessments.saves, 1);
      expect(find.text('home-route'), findsOneWidget);
    });

    testWidgets('$name: the save continues when storing the vote fails', (
      tester,
    ) async {
      // No VisitContentService is provided, so storing fails.
      final assessments = await _pumpDue(tester);
      await _tap(tester, _save);

      await rate(tester);

      expect(assessments.saves, 1);
      expect(find.text('home-route'), findsOneWidget);
    });
  }

  testWidgets('the save does not wait for the vote to be stored', (
    tester,
  ) async {
    final assessments = await _pumpDue(
      tester,
      votes: _Votes(stored: () => Completer<bool>().future),
    );
    await _tap(tester, _save);

    await _rateUp(tester);

    expect(assessments.saves, 1);
    expect(find.text('home-route'), findsOneWidget);
  });

  for (final (name, dismiss) in <(String, Future<void> Function(WidgetTester))>[
    ('a tap outside', (tester) => tester.tapAt(const Offset(5, 5))),
    ('system back', (tester) => tester.binding.handlePopRoute()),
    (
      'back to message',
      (tester) => _tap(tester, find.text(NabaStrings.ratingBackToMessage)),
    ),
  ]) {
    testWidgets('$name closes the sheet, records nothing and stays', (
      tester,
    ) async {
      final sink = _capture();
      final votes = _Votes();
      final assessments = await _pumpDue(tester, votes: votes);
      await _tap(tester, _save);
      await _tap(tester, _like);

      await dismiss(tester);
      await settleStep3(tester);

      expect(_sheet, findsNothing);
      expect(find.text(VisitFlowStrings.discardConfirmTitle), findsNothing);
      expect(find.text('home-route'), findsNothing);
      expect(votes.votes, isEmpty);
      expect(_required(sink), isEmpty);
      expect(assessments.saves, 0);

      await _tap(tester, _save);
      expect(_sheet, findsOneWidget);
      expect(tester.widget<FilledButton>(_submit).onPressed, isNull);
    });
  }

  testWidgets('back to message scrolls the message into view', (tester) async {
    // Short enough that the message can be scrolled off the screen.
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pumpDue(tester);
    await _tap(tester, _save);
    final message = find.text('Online whatsapp');
    final scrollable = tester.state<ScrollableState>(
      find.ancestor(of: message, matching: find.byType(Scrollable)).last,
    );
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pump();
    final before = scrollable.position.pixels;

    await _tap(tester, find.text(NabaStrings.ratingBackToMessage));

    expect(scrollable.position.pixels, lessThan(before));
    expect(message.hitTestable(), findsOneWidget);
  });

  testWidgets('system back asks for a rating, then confirms leaving', (
    tester,
  ) async {
    final votes = _Votes();
    final assessments = await _pumpDue(tester, votes: votes);

    await _systemBack(tester);
    expect(_sheet, findsOneWidget);
    expect(find.text(VisitFlowStrings.discardConfirmTitle), findsNothing);
    await _rateUp(tester);

    expect(votes.votes, [VisitContentHelpfulnessVote.up]);
    expect(find.text(VisitFlowStrings.discardConfirmTitle), findsOneWidget);
    await _tap(tester, find.text(VisitFlowStrings.discardConfirmCta));
    expect(find.text('home-route'), findsOneWidget);
    expect(assessments.saves, 0);
  });

  testWidgets('a vote made in the sheet shows on the inline thumbs', (
    tester,
  ) async {
    await _pumpDue(tester, votes: _Votes());
    await _systemBack(tester);
    await _rateUp(tester);
    // Stay on the result screen.
    await tester.binding.handlePopRoute();
    await settleStep3(tester);

    expect(tester.widget<Icon>(_thumbUp).color, _likedColor);

    await _tap(tester, _save);
    expect(_sheet, findsNothing);
    expect(find.text('home-route'), findsOneWidget);
  });

  testWidgets('the patient name asks for a rating, then opens the patient', (
    tester,
  ) async {
    await _pumpDue(tester);

    await _tap(tester, find.text('Test Patient'));
    expect(_sheet, findsOneWidget);
    expect(find.text('patient-route'), findsNothing);
    await _rateDown(tester);

    expect(find.text('patient-route'), findsOneWidget);
  });

  testWidgets('a household chip asks for a rating, then opens the member', (
    tester,
  ) async {
    await _pumpDue(tester, householdId: 'h1', householdMembers: _household);

    await _tap(tester, find.text('Relative'));
    expect(_sheet, findsOneWidget);
    expect(find.text('patient-route'), findsNothing);
    await _rateUp(tester);

    expect(find.text('patient-route'), findsOneWidget);
  });

  testWidgets('closing the sheet from the patient name stays', (tester) async {
    await _pumpDue(tester);
    await _tap(tester, find.text('Test Patient'));

    await tester.tapAt(const Offset(5, 5));
    await settleStep3(tester);

    expect(_sheet, findsNothing);
    expect(find.text('patient-route'), findsNothing);
    expect(_save, findsOneWidget);
  });

  testWidgets('double taps open one sheet and save once', (tester) async {
    final votes = _Votes();
    final assessments = await _pumpDue(tester, votes: votes);
    await tester.ensureVisible(_save);
    await tester.pump();

    await tester.tap(_save);
    await tester.tap(_save, warnIfMissed: false);
    await settleStep3(tester);
    expect(_sheet, findsOneWidget);

    await _tap(tester, _like);
    await tester.tap(_submit);
    await tester.tap(_submit, warnIfMissed: false);
    await settleStep3(tester);

    expect(votes.votes, hasLength(1));
    expect(assessments.saves, 1);
    expect(find.text('home-route'), findsOneWidget);
  });

  testWidgets('required inline dislike: sheet preselected, records on Submit', (
    tester,
  ) async {
    final sink = _capture();
    final votes = _Votes();
    final assessments = await _pumpDue(tester, votes: votes);
    await _tap(tester, _thumbDown);

    expect(_tag, findsOneWidget);
    expect(_chip(NabaStrings.reasonTooLong), findsOneWidget);
    expect(votes.votes, isEmpty);
    await _submitReason(tester);

    expect(votes.votes, [VisitContentHelpfulnessVote.down]);
    expect(votes.reasons, [_tooLong]);
    expect(_required(sink), ['true']);
    expect(assessments.saves, 0);
    expect(tester.widget<Icon>(_thumbDown).color, _dislikedColor);
    await _tap(tester, _save);
    expect(_sheet, findsNothing);
    expect(assessments.saves, 1);
  });

  testWidgets('required inline dislike: closing records nothing', (
    tester,
  ) async {
    final sink = _capture();
    final votes = _Votes();
    await _pumpDue(tester, votes: votes);
    await _tap(tester, _thumbDown);

    await tester.tapAt(const Offset(5, 5));
    await settleStep3(tester);

    expect(_sheet, findsNothing);
    expect(votes.votes, isEmpty);
    expect(_required(sink), isEmpty);
    // Still owed.
    await _tap(tester, _save);
    expect(_sheet, findsOneWidget);
  });

  testWidgets('voluntary dislike: recorded at once, closing keeps it', (
    tester,
  ) async {
    final votes = _Votes();
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      visitContentService: votes,
    );

    await _tap(tester, _thumbDown);
    expect(votes.votes, [VisitContentHelpfulnessVote.down]);
    expect(votes.reasons, [null]);
    expect(_sheet, findsOneWidget);
    expect(_tag, findsNothing);
    expect(_chip(NabaStrings.reasonTooLong), findsOneWidget);
    expect(find.text(NabaStrings.feedbackAcknowledged), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text(NabaStrings.feedbackAcknowledged), findsOneWidget);
    await settleStep3(tester);
    expect(_sheet, findsNothing);
    expect(votes.votes, hasLength(1));
    expect(tester.widget<Icon>(_thumbDown).color, _dislikedColor);
  });

  testWidgets('voluntary dislike: submitted reasons are recorded too', (
    tester,
  ) async {
    final sink = _capture();
    // The first write is still running when the reason is submitted.
    final votes = _Votes(stored: () => Completer<bool>().future);
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      visitContentService: votes,
    );
    await _tap(tester, _thumbDown);

    await _submitReason(tester);

    expect(votes.reasons, [null, _tooLong]);
    expect(_required(sink), ['false']);
  });

  testWidgets('voluntary dislike changed to helpful records up', (
    tester,
  ) async {
    final sink = _capture();
    final votes = _Votes();
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      visitContentService: votes,
    );
    await _tap(tester, _thumbDown);
    await _tap(tester, _chip(NabaStrings.reasonTooLong));

    await _rateUp(tester);

    expect(votes.votes, [
      VisitContentHelpfulnessVote.down,
      VisitContentHelpfulnessVote.up,
    ]);
    expect(votes.reasons, [null, null]);
    expect(_required(sink), ['false', 'false']);
    expect(tester.widget<Icon>(_thumbUp).color, _likedColor);
  });

  testWidgets('reopening fills in the stored reasons', (tester) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      visitContentService: _Votes(),
      visitContentDao: _StoredVote(reasons: _tooLong),
    );

    await _tap(tester, _thumbDown);

    expect(
      tester.widget<CounsellingReasonOption>(_chip(NabaStrings.reasonTooLong)).selected,
      isTrue,
    );
  });

  testWidgets('reasons submitted on this screen are filled in next time', (
    tester,
  ) async {
    await _pumpDue(tester, votes: _Votes());
    await _tap(tester, _thumbDown);
    await _submitReason(tester);

    await _tap(tester, _thumbDown);

    expect(
      tester.widget<CounsellingReasonOption>(_chip(NabaStrings.reasonTooLong)).selected,
      isTrue,
    );
  });

  testWidgets('two taps on the inline dislike open one sheet', (tester) async {
    await _pumpDue(tester, votes: _Votes());
    await tester.ensureVisible(_thumbDown);
    await tester.pump();

    await tester.tap(_thumbDown);
    await tester.tap(_thumbDown, warnIfMissed: false);
    await settleStep3(tester);

    expect(_sheet, findsOneWidget);
  });

  testWidgets('a vote that was not written shows the save-failed message', (
    tester,
  ) async {
    final assessments = await _pumpDue(
      tester,
      votes: _Votes(stored: () async => false),
    );
    await _tap(tester, _save);
    await _tap(tester, _like);

    await tester.tap(_submit);
    await tester.pump();
    await tester.pump();

    expect(find.text(NabaStrings.feedbackSaveFailed), findsOneWidget);
    expect(find.text(NabaStrings.feedbackThanks), findsNothing);
    await settleStep3(tester);
    expect(assessments.saves, 1);
    expect(find.text('home-route'), findsOneWidget);
  });

  testWidgets('rated on the inline thumbs: Save asks nothing', (tester) async {
    final assessments = await _pumpDue(tester);
    await _tap(tester, _thumbUp);

    await _tap(tester, _save);

    expect(_sheet, findsNothing);
    expect(assessments.saves, 1);
    expect(find.text('home-route'), findsOneWidget);
  });

  testWidgets('message arriving while the leave dialog is open: asks, then '
      'leaves', (tester) async {
    final response = Completer<NabaResponse>();
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(response.future),
      ratingGate: _due(),
    );
    await _systemBack(tester);
    expect(find.text(VisitFlowStrings.discardConfirmTitle), findsOneWidget);

    response.complete(_online('Online whatsapp'));
    await settleStep3(tester);
    await tester.tap(find.text(VisitFlowStrings.discardConfirmCta));
    await settleStep3(tester);

    expect(_sheet, findsOneWidget);
    expect(find.text('home-route'), findsNothing);
    await _rateUp(tester);
    expect(find.text('home-route'), findsOneWidget);
  });

  testWidgets('not due: Save and the other exits work', (tester) async {
    await pumpVisitFlowAtStep3(tester, planSource: _source());

    await _expectBackLeaves(tester);
  });

  testWidgets('not due: Save asks nothing', (tester) async {
    final assessments = FakeAssessmentRepository();
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      assessments: assessments,
    );

    await _tap(tester, _save);

    expect(_sheet, findsNothing);
    expect(assessments.saves, 1);
    expect(find.text('home-route'), findsOneWidget);
  });

  testWidgets('not due: the patient name opens the patient', (tester) async {
    await pumpVisitFlowAtStep3(tester, planSource: _source());

    await tester.tap(find.text('Test Patient'));
    await settleStep3(tester);

    expect(find.text('patient-route'), findsOneWidget);
  });

  testWidgets('blank message: no card, nothing asked', (tester) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(Future.value(_online('  '))),
      ratingGate: _due(),
    );

    expect(_thumbUp, findsNothing);
    await _expectBackLeaves(tester);
  });

  testWidgets('stored vote: nothing asked', (tester) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: _due(),
      visitContentDao: _StoredVote(),
    );

    await _expectBackLeaves(tester);
  });

  testWidgets('gate never completes: nothing asked', (tester) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: FakeRatingGate(isDue: () => Completer<bool>().future),
    );

    expect(_thumbUp, findsOneWidget);
    await _expectBackLeaves(tester);
  });

  testWidgets('visit-today read never completes: plan shown, nothing asked', (
    tester,
  ) async {
    final gate = FakeRatingGate(
      hadVisitToday: () => Completer<bool?>().future,
      isDue: () async => true,
    );
    await pumpVisitFlowAtStep3(tester, planSource: _source(), ratingGate: gate);

    expect(_thumbUp, findsOneWidget);
    expect(gate.isDueCalls, 0);
    await _expectBackLeaves(tester);
  });

  testWidgets('the rating history is closed: nothing asked', (tester) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: CounsellingRatingGate(
        history: _ClosedHistory(),
        userFhirId: () async => 'sk-1',
        everyNth: 1,
        captureEnabled: true,
      ),
    );

    expect(tester.takeException(), isNull);
    expect(_thumbUp, findsOneWidget);
    await _expectBackLeaves(tester);
  });

  for (final due in [true, false]) {
    testWidgets('helpful_vote carries rating_required $due', (tester) async {
      final sink = _capture();
      await pumpVisitFlowAtStep3(
        tester,
        planSource: _source(),
        ratingGate: FakeRatingGate(isDue: () async => due),
      );

      await _tap(tester, _thumbUp);

      expect(_required(sink), ['$due']);
    });
  }

  testWidgets('a changed vote is not marked as required', (tester) async {
    final sink = _capture();
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: _due(),
    );

    await _tap(tester, _thumbUp);
    await _tap(tester, _thumbDown);

    expect(_sheet, findsOneWidget);
    expect(_required(sink), ['true', 'false']);
  });

  testWidgets('a vote before the decision is voluntary and nothing is asked', (
    tester,
  ) async {
    final sink = _capture();
    final decision = Completer<bool>();
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: FakeRatingGate(isDue: () => decision.future),
    );
    await _tap(tester, _thumbUp);

    decision.complete(true);
    await settleStep3(tester);

    expect(_required(sink), ['false']);
    await _expectBackLeaves(tester);
  });

  testWidgets('each submitted reason is logged, in canonical order', (
    tester,
  ) async {
    final sink = _capture();
    await _pumpDue(tester);
    await _tap(tester, _thumbDown);
    await _tap(tester, _chip(NabaStrings.reasonOther));
    await _tap(tester, _chip(NabaStrings.reasonTooLong));
    expect(_reasonEvents(sink), isEmpty);

    await _tap(tester, _submit);

    expect(_reasonCodes(sink), [
      VisitContentHelpfulnessReason.tooLong,
      VisitContentHelpfulnessReason.other,
    ]);
    expect(
      _reasonEvents(sink).map((p) => p[AnalyticsParam.ratingRequired]),
      ['true', 'true'],
    );
    final voteVisitId = sink.events
        .singleWhere((e) => e.$1 == AnalyticsEvent.helpfulVote)
        .$2[AnalyticsParam.visitId];
    expect(voteVisitId, isNotNull);
    expect(
      _reasonEvents(sink).map((p) => p[AnalyticsParam.visitId]),
      [voteVisitId, voteVisitId],
    );
  });

  testWidgets('voluntary dislike logs its reasons as not required', (
    tester,
  ) async {
    final sink = _capture();
    await pumpVisitFlowAtStep3(tester, planSource: _source());

    await _tap(tester, _thumbDown);
    await _submitReason(tester);

    expect(_reasonCodes(sink), [VisitContentHelpfulnessReason.tooLong]);
    expect(_reasonEvents(sink).single[AnalyticsParam.ratingRequired], 'false');
  });

  testWidgets('a helpful rating logs no reason', (tester) async {
    final sink = _capture();
    await _pumpDue(tester);
    await _tap(tester, _save);

    await _rateUp(tester);

    expect(_reasonEvents(sink), isEmpty);
  });
}
