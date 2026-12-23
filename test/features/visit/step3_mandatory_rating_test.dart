/// Step 3 widget tests for the mandatory counselling rating (LEAP-242): which
/// ways out are held until a thumb is tapped, and when nothing is held.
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
import 'package:uhis_next/features/visit/naba/naba_models.dart';
import 'package:uhis_next/features/visit/naba/naba_plan_source.dart';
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

Finder get _hint => find.text(NabaStrings.ratingRequiredHint);
Finder get _save =>
    find.widgetWithText(OutlinedButton, NabaStrings.acceptProposal);

bool _saveEnabled(WidgetTester tester) =>
    tester.widget<OutlinedButton>(_save).onPressed != null;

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

/// A screen too short to hold both the thumbs and Save.
void _shortScreen(WidgetTester tester, {double height = 420}) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(800, height);
  addTearDown(tester.view.reset);
}

Future<void> _scrollPastThumbs(WidgetTester tester) async {
  await tester.ensureVisible(_save);
  await tester.pump();
  expect(_thumbUp.hitTestable(), findsNothing);
}

/// The leave dialog opens and confirming it reaches Home.
Future<void> _expectBackLeaves(WidgetTester tester) async {
  await _systemBack(tester);
  await _tap(tester, find.text(VisitFlowStrings.discardConfirmCta));
  expect(find.text('home-route'), findsOneWidget);
}

void main() {
  testWidgets('due: Save is disabled with the hint above it', (tester) async {
    final gate = _due();
    await pumpVisitFlowAtStep3(tester, planSource: _source(), ratingGate: gate);

    expect(_saveEnabled(tester), isFalse);
    expect(_hint, findsOneWidget);
    expect(
      tester.getBottomLeft(_hint).dy,
      lessThanOrEqualTo(tester.getTopLeft(_save).dy),
    );
    expect(gate.hadVisitTodayCalls, 1);
    expect(gate.isDueCalls, 1);
  });

  for (final (name, thumb) in [('up', _thumbUp), ('down', _thumbDown)]) {
    testWidgets(
      'due: thumb $name enables Save even when saving the vote fails',
      (tester) async {
        await pumpVisitFlowAtStep3(
          tester,
          planSource: _source(),
          ratingGate: _due(),
        );

        await _tap(tester, thumb);

        expect(find.text(NabaStrings.feedbackSaveFailed), findsOneWidget);
        expect(_saveEnabled(tester), isTrue);
        expect(_hint, findsNothing);
      },
    );
  }

  testWidgets('due: system back stays, shows the hint and scrolls to thumbs', (
    tester,
  ) async {
    _shortScreen(tester);
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: _due(),
    );
    await _scrollPastThumbs(tester);

    await _systemBack(tester);

    expect(find.text(VisitFlowStrings.discardConfirmTitle), findsNothing);
    expect(find.text('home-route'), findsNothing);
    expect(_hint, findsNWidgets(2));
    expect(_thumbUp.hitTestable(), findsOneWidget);
  });

  testWidgets('due: the patient name shows the hint and does not navigate', (
    tester,
  ) async {
    _shortScreen(tester);
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: _due(),
    );
    await _scrollPastThumbs(tester);

    await tester.tap(find.text('Test Patient'));
    await settleStep3(tester);

    expect(find.text('patient-route'), findsNothing);
    expect(_hint, findsNWidgets(2));
    expect(_thumbUp.hitTestable(), findsOneWidget);
  });

  testWidgets('due: a household chip shows the hint and does not navigate', (
    tester,
  ) async {
    // Short enough that the thumbs start below the household strip's view.
    _shortScreen(tester, height: 270);
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: _due(),
      householdId: 'h1',
      householdMembers: const [
        HouseholdMemberEntity(id: 'm1', patientId: 'p1', name: 'Test Patient'),
        HouseholdMemberEntity(id: 'm2', patientId: 'p2', name: 'Relative'),
      ],
    );

    await tester.ensureVisible(find.text('Relative'));
    await tester.pump();
    expect(_thumbUp.hitTestable(), findsNothing);

    await tester.tap(find.text('Relative'));
    await settleStep3(tester);

    expect(find.text('patient-route'), findsNothing);
    expect(_hint, findsNWidgets(2));
    expect(_thumbUp.hitTestable(), findsOneWidget);
  });

  testWidgets('message arriving while the leave dialog is open: stays', (
    tester,
  ) async {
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

    expect(find.text('home-route'), findsNothing);
    expect(_hint, findsNWidgets(2));
  });

  testWidgets('not due: Save and the other exits work', (tester) async {
    await pumpVisitFlowAtStep3(tester, planSource: _source());

    expect(_saveEnabled(tester), isTrue);
    expect(_hint, findsNothing);
    await _expectBackLeaves(tester);
  });

  testWidgets('not due: the patient name opens the patient', (tester) async {
    await pumpVisitFlowAtStep3(tester, planSource: _source());

    await tester.tap(find.text('Test Patient'));
    await settleStep3(tester);

    expect(find.text('patient-route'), findsOneWidget);
  });

  testWidgets('blank message: no card, Save enabled', (tester) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(Future.value(_online('  '))),
      ratingGate: _due(),
    );

    expect(_thumbUp, findsNothing);
    expect(_saveEnabled(tester), isTrue);
    expect(_hint, findsNothing);
  });

  testWidgets('stored vote: Save enabled', (tester) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: _due(),
      visitContentDao: _StoredVote(),
    );

    expect(_saveEnabled(tester), isTrue);
    expect(_hint, findsNothing);
  });

  testWidgets('gate never completes: Save and exits work', (tester) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: FakeRatingGate(isDue: () => Completer<bool>().future),
    );

    expect(_thumbUp, findsOneWidget);
    expect(_saveEnabled(tester), isTrue);
    await _expectBackLeaves(tester);
  });

  testWidgets('visit-today read never completes: plan, Save and exits work', (
    tester,
  ) async {
    final gate = FakeRatingGate(
      hadVisitToday: () => Completer<bool?>().future,
      isDue: () async => true,
    );
    await pumpVisitFlowAtStep3(tester, planSource: _source(), ratingGate: gate);

    expect(_thumbUp, findsOneWidget);
    expect(gate.isDueCalls, 0);
    expect(_saveEnabled(tester), isTrue);
    await _expectBackLeaves(tester);
  });

  testWidgets('the rating history is closed: Save and exits work', (
    tester,
  ) async {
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
    expect(_saveEnabled(tester), isTrue);
    expect(_hint, findsNothing);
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

    expect(_required(sink), ['true', 'false']);
  });

  testWidgets('a vote before the decision is voluntary and Save stays on', (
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
    expect(_saveEnabled(tester), isTrue);
    expect(_hint, findsNothing);
  });

  testWidgets('a vote clears the hint and shows its own feedback', (
    tester,
  ) async {
    await pumpVisitFlowAtStep3(
      tester,
      planSource: _source(),
      ratingGate: _due(),
    );
    // Short pumps: the vote lands while the hint snackbar is still up.
    await tester.binding.handlePopRoute();
    await settleStep3(tester, frames: 5);
    expect(_hint, findsNWidgets(2));

    await tester.tap(_thumbUp);
    await settleStep3(tester, frames: 10);

    expect(_hint, findsNothing);
    expect(find.text(NabaStrings.feedbackSaveFailed), findsOneWidget);
  });
}
