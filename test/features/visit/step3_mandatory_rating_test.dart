/// Step 3 widget tests for the mandatory counselling rating (LEAP-242): which
/// ways out open the rating dialog, what happens after a vote, and when nothing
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
import 'package:uhis_next/features/visit/rating/counselling_reason_dialog.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_dialog.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_gate.dart';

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
  @override
  Future<VisitContentEntry?> byVisitUuid(String visitUuid) async =>
      VisitContentEntry(
        id: 'row-1',
        visitUuid: visitUuid,
        patientId: 'p1',
        occurredAt: 0,
        helpfulnessVote: VisitContentHelpfulnessVote.down,
      );
}

/// Records the votes; [stored] decides when, or whether, storing one finishes,
/// and whether it was written.
class _Votes extends Fake implements VisitContentService {
  _Votes({Future<bool> Function()? stored})
    : _stored = stored ?? (() async => true);

  final Future<bool> Function() _stored;
  final votes = <String>[];
  final reasons = <String?>[];

  @override
  Future<bool> recordHelpfulnessVote({
    required String visitUuid,
    required String patientId,
    required String vote,
    String? reason,
  }) {
    votes.add(vote);
    reasons.add(reason);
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

FakeRatingGate _due() => FakeRatingGate(isDue: () async => true);

final _thumbUp = find.byIcon(Icons.thumb_up_alt_outlined);
final _thumbDown = find.byIcon(Icons.thumb_down_alt_outlined);

Finder get _save =>
    find.widgetWithText(OutlinedButton, NabaStrings.acceptProposal);

final _dialog = find.byType(CounsellingRatingDialog);
Finder _inDialog(Finder finder) =>
    find.descendant(of: _dialog, matching: finder);
Finder get _like => _inDialog(find.text(NabaStrings.likeButton));
Finder get _dislike => _inDialog(find.text(NabaStrings.dislikeButton));

const _likedColor = Color(0xFF16A34A);
const _dislikedColor = Color(0xFFDC2626);

final _reasonDialog = find.byType(CounsellingReasonDialog);
final _submit = find.descendant(
  of: _reasonDialog,
  matching: find.widgetWithText(FilledButton, EnrollmentStrings.submit),
);

Future<void> _submitReason(WidgetTester tester) async {
  await _tap(tester, find.text(NabaStrings.reasonTooLong));
  await _tap(tester, _submit);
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
  expect(_dialog, findsNothing);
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
  testWidgets('due: Save is enabled and asks for a rating of the message', (
    tester,
  ) async {
    final assessments = await _pumpDue(tester);
    expect(tester.widget<OutlinedButton>(_save).onPressed, isNotNull);
    expect(_dialog, findsNothing);

    await _tap(tester, _save);

    expect(_inDialog(find.text(NabaStrings.ratingDialogTitle)), findsOneWidget);
    expect(_inDialog(find.text('Online whatsapp')), findsOneWidget);
    expect(_inDialog(_thumbUp), findsOneWidget);
    expect(_inDialog(_thumbDown), findsOneWidget);
    expect(assessments.saves, 0);
    expect(find.text('home-route'), findsNothing);
  });

  testWidgets('a long message scrolls inside the dialog', (tester) async {
    final message = List.filled(200, 'Counselling sentence.').join(' ');
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(Future.value(_online(message))),
      ratingGate: _due(),
    );

    await _tap(tester, _save);

    expect(tester.takeException(), isNull);
    expect(
      find.ancestor(
        of: _inDialog(find.text(message)),
        matching: _inDialog(find.byType(SingleChildScrollView)),
      ),
      findsWidgets,
    );
    expect(_like.hitTestable(), findsOneWidget);
    expect(_dislike.hitTestable(), findsOneWidget);
  });

  for (final (name, button, vote) in [
    ('like', () => _like, VisitContentHelpfulnessVote.up),
    ('dislike', () => _dislike, VisitContentHelpfulnessVote.down),
  ]) {
    testWidgets('$name records the vote and the save continues', (
      tester,
    ) async {
      final sink = _capture();
      final votes = _Votes();
      final assessments = await _pumpDue(tester, votes: votes);
      await _tap(tester, _save);

      await _tap(tester, button());
      if (vote == VisitContentHelpfulnessVote.down) await _submitReason(tester);

      expect(votes.votes, [vote]);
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

      await _tap(tester, button());
      if (vote == VisitContentHelpfulnessVote.down) await _submitReason(tester);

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

    await _tap(tester, _like);

    expect(assessments.saves, 1);
    expect(find.text('home-route'), findsOneWidget);
  });

  for (final (name, dismiss) in <(String, Future<void> Function(WidgetTester))>[
    ('a tap outside', (tester) => tester.tapAt(const Offset(5, 5))),
    ('system back', (tester) => tester.binding.handlePopRoute()),
  ]) {
    testWidgets('$name closes the dialog, saves nothing and Save reopens it', (
      tester,
    ) async {
      final assessments = await _pumpDue(tester);
      await _tap(tester, _save);

      await dismiss(tester);
      await settleStep3(tester);

      expect(_dialog, findsNothing);
      expect(find.text(VisitFlowStrings.discardConfirmTitle), findsNothing);
      expect(find.text('home-route'), findsNothing);
      expect(assessments.saves, 0);
      expect(_save, findsOneWidget);

      await _tap(tester, _save);
      expect(_dialog, findsOneWidget);
    });
  }

  testWidgets('system back asks for a rating, then confirms leaving', (
    tester,
  ) async {
    final votes = _Votes();
    final assessments = await _pumpDue(tester, votes: votes);

    await _systemBack(tester);
    expect(_dialog, findsOneWidget);
    expect(find.text(VisitFlowStrings.discardConfirmTitle), findsNothing);
    await _tap(tester, _like);

    expect(votes.votes, [VisitContentHelpfulnessVote.up]);
    expect(find.text(VisitFlowStrings.discardConfirmTitle), findsOneWidget);
    await _tap(tester, find.text(VisitFlowStrings.discardConfirmCta));
    expect(find.text('home-route'), findsOneWidget);
    expect(assessments.saves, 0);
  });

  testWidgets('a vote made in the dialog shows on the inline thumbs', (
    tester,
  ) async {
    await _pumpDue(tester, votes: _Votes());
    await _systemBack(tester);
    await _tap(tester, _like);
    // Stay on the result screen.
    await tester.binding.handlePopRoute();
    await settleStep3(tester);

    expect(tester.widget<Icon>(_thumbUp).color, _likedColor);

    await _tap(tester, _save);
    expect(_dialog, findsNothing);
    expect(find.text('home-route'), findsOneWidget);
  });

  testWidgets('the patient name asks for a rating, then opens the patient', (
    tester,
  ) async {
    await _pumpDue(tester);

    await _tap(tester, find.text('Test Patient'));
    expect(_dialog, findsOneWidget);
    expect(find.text('patient-route'), findsNothing);
    await _tap(tester, _dislike);
    await _submitReason(tester);

    expect(find.text('patient-route'), findsOneWidget);
  });

  testWidgets('a household chip asks for a rating, then opens the member', (
    tester,
  ) async {
    await _pumpDue(tester, householdId: 'h1', householdMembers: _household);

    await _tap(tester, find.text('Relative'));
    expect(_dialog, findsOneWidget);
    expect(find.text('patient-route'), findsNothing);
    await _tap(tester, _like);

    expect(find.text('patient-route'), findsOneWidget);
  });

  testWidgets('closing the dialog from the patient name stays', (tester) async {
    await _pumpDue(tester);
    await _tap(tester, find.text('Test Patient'));

    await tester.tapAt(const Offset(5, 5));
    await settleStep3(tester);

    expect(_dialog, findsNothing);
    expect(find.text('patient-route'), findsNothing);
    expect(_save, findsOneWidget);
  });

  testWidgets('double taps open one dialog and save once', (tester) async {
    final votes = _Votes();
    final assessments = await _pumpDue(tester, votes: votes);
    await tester.ensureVisible(_save);
    await tester.pump();

    await tester.tap(_save);
    await tester.tap(_save, warnIfMissed: false);
    await settleStep3(tester);
    expect(_dialog, findsOneWidget);

    await tester.tap(_like);
    await tester.tap(_like, warnIfMissed: false);
    await settleStep3(tester);

    expect(votes.votes, hasLength(1));
    expect(assessments.saves, 1);
    expect(find.text('home-route'), findsOneWidget);
  });

  testWidgets('a required dislike lists the fixed reasons, none chosen', (
    tester,
  ) async {
    final votes = _Votes();
    await _pumpDue(tester, votes: votes);
    await _tap(tester, _save);
    await _tap(tester, _dislike);

    expect(_dialog, findsNothing);
    for (final label in [
      NabaStrings.reasonDialogTitle,
      NabaStrings.reasonNotRelevant,
      NabaStrings.reasonIncorrect,
      NabaStrings.reasonHardToUnderstand,
      NabaStrings.reasonTooLong,
      NabaStrings.reasonOther,
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.byType(TextField), findsNothing);
    expect(tester.widget<FilledButton>(_submit).onPressed, isNull);
    expect(votes.votes, isEmpty);
  });

  testWidgets('submitting a reason records it with the vote, then saves', (
    tester,
  ) async {
    final sink = _capture();
    final votes = _Votes();
    final assessments = await _pumpDue(tester, votes: votes);
    await _tap(tester, _save);
    await _tap(tester, _dislike);

    await _submitReason(tester);

    expect(votes.votes, [VisitContentHelpfulnessVote.down]);
    expect(votes.reasons, [VisitContentHelpfulnessReason.tooLong]);
    expect(_required(sink), ['true']);
    expect(assessments.saves, 1);
    expect(find.text('home-route'), findsOneWidget);
  });

  for (final (name, open) in <(String, Future<void> Function(WidgetTester))>[
    (
      'from the rating dialog',
      (tester) async {
        await _tap(tester, _save);
        await _tap(tester, _dislike);
      },
    ),
    ('from the inline thumbs', (tester) => _tap(tester, _thumbDown)),
  ]) {
    testWidgets('required, $name: closing the reasons records nothing', (
      tester,
    ) async {
      final sink = _capture();
      final votes = _Votes();
      final assessments = await _pumpDue(tester, votes: votes);
      await open(tester);
      expect(_reasonDialog, findsOneWidget);

      await tester.tapAt(const Offset(5, 5));
      await settleStep3(tester);

      expect(_reasonDialog, findsNothing);
      expect(_dialog, findsNothing);
      expect(votes.votes, isEmpty);
      expect(_required(sink), isEmpty);
      expect(assessments.saves, 0);
      expect(find.text('home-route'), findsNothing);
      // Still owed.
      await _tap(tester, _save);
      expect(_dialog, findsOneWidget);
    });
  }

  testWidgets('required inline dislike: the reason releases the block', (
    tester,
  ) async {
    final votes = _Votes();
    final assessments = await _pumpDue(tester, votes: votes);
    await _tap(tester, _thumbDown);

    await _submitReason(tester);

    expect(votes.reasons, [VisitContentHelpfulnessReason.tooLong]);
    expect(assessments.saves, 0);
    expect(tester.widget<Icon>(_thumbDown).color, _dislikedColor);
    await _tap(tester, _save);
    expect(_dialog, findsNothing);
    expect(assessments.saves, 1);
  });

  testWidgets('voluntary dislike: recorded at once, reasons can be closed', (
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
    expect(_reasonDialog, findsOneWidget);

    await tester.binding.handlePopRoute();
    await settleStep3(tester);

    expect(_reasonDialog, findsNothing);
    expect(votes.votes, hasLength(1));
    expect(tester.widget<Icon>(_thumbDown).color, _dislikedColor);
  });

  testWidgets('voluntary dislike: a submitted reason is recorded too', (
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

    expect(votes.reasons, [null, VisitContentHelpfulnessReason.tooLong]);
    expect(_required(sink), ['false']);
  });

  testWidgets('two taps on the inline dislike open one list', (tester) async {
    await _pumpDue(tester, votes: _Votes());
    await tester.ensureVisible(_thumbDown);
    await tester.pump();

    await tester.tap(_thumbDown);
    await tester.tap(_thumbDown, warnIfMissed: false);
    await settleStep3(tester);

    expect(_reasonDialog, findsOneWidget);
  });

  testWidgets('a vote that was not written shows the save-failed message', (
    tester,
  ) async {
    final assessments = await _pumpDue(
      tester,
      votes: _Votes(stored: () async => false),
    );
    await _tap(tester, _save);

    await tester.tap(_like);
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

    expect(_dialog, findsNothing);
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

    expect(_dialog, findsOneWidget);
    expect(find.text('home-route'), findsNothing);
    await _tap(tester, _like);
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

    expect(_dialog, findsNothing);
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

    expect(_reasonDialog, findsOneWidget);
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
}
