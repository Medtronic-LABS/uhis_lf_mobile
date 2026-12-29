import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/telemetry/visit_content_entry.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_block.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_sheet.dart';
import 'package:uhis_next/features/visit/rating/counselling_vote.dart';

const _target = (message: 'Message', visitUuid: 'v1', patientId: 'p1');

void main() {
  Future<void> thumbsDown(
    WidgetTester tester, {
    required bool captureEnabled,
    required bool required,
  }) async {
    final block = CounsellingRatingBlock()..setShown(_target);
    addTearDown(block.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => castCounsellingVote(
                context,
                block: block,
                target: _target,
                vote: VisitContentHelpfulnessVote.down,
                required: required,
                captureEnabled: captureEnabled,
              ),
              child: const Text('down'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('down'));
    await tester.pumpAndSettle();
  }

  for (final required in [false, true]) {
    final kind = required ? 'a required' : 'an optional';

    testWidgets('capture off: $kind thumbs-down opens no sheet', (
      tester,
    ) async {
      await thumbsDown(tester, captureEnabled: false, required: required);

      expect(find.byType(CounsellingRatingSheet), findsNothing);
      // No service is provided here, so the vote reports as not saved.
      expect(find.text(NabaStrings.feedbackSaveFailed), findsOneWidget);
    });

    testWidgets('capture on: $kind thumbs-down opens the sheet', (
      tester,
    ) async {
      await thumbsDown(tester, captureEnabled: true, required: required);

      expect(find.byType(CounsellingRatingSheet), findsOneWidget);
    });
  }
}
