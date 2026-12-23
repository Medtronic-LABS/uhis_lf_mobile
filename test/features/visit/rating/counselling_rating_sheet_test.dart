/// Widget tests for the counselling rating sheet: what it shows, when Submit
/// is enabled, what it returns, and that it fits a small screen.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/app/theme.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/core/telemetry/visit_content_entry.dart';
import 'package:uhis_next/features/visit/rating/counselling_reason_grid.dart';
import 'package:uhis_next/features/visit/rating/counselling_rating_sheet.dart';

const _up = VisitContentHelpfulnessVote.up;
const _down = VisitContentHelpfulnessVote.down;

class _Opened {
  CounsellingRating? rating;
  int closed = 0;
  int backToMessage = 0;
}

Future<_Opened> _open(
  WidgetTester tester, {
  bool required = true,
  String? vote,
  List<String>? reasons,
}) async {
  final opened = _Opened();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              opened.rating = await showCounsellingRatingSheet(
                context,
                required: required,
                initialVote: vote,
                initialReasons: reasons,
                onBackToMessage: () => opened.backToMessage++,
              );
              opened.closed++;
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return opened;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder get _helpful => find.text(NabaStrings.helpfulOption.first);
Finder get _notHelpful => find.text(NabaStrings.notHelpfulOption.first);
Finder get _button => find.byType(FilledButton);
Finder _chip(String label) => find.widgetWithText(CounsellingReasonOption, label);

bool _enabled(WidgetTester tester) =>
    tester.widget<FilledButton>(_button).onPressed != null;

bool _chosen(WidgetTester tester, String label) =>
    tester.widget<CounsellingReasonOption>(_chip(label)).selected;

void main() {
  testWidgets('owed: tag, question, both options, nothing selected', (
    tester,
  ) async {
    await _open(tester);

    expect(find.text(NabaStrings.ratingRequiredTag), findsOneWidget);
    expect(find.text(NabaStrings.ratingQuestion.first), findsOneWidget);
    expect(_helpful, findsOneWidget);
    expect(_notHelpful, findsOneWidget);
    expect(find.byType(CounsellingReasonOption), findsNothing);
    expect(find.text(NabaStrings.ratingChooseVote), findsOneWidget);
    expect(_enabled(tester), isFalse);
    expect(find.text(NabaStrings.ratingFootnote), findsOneWidget);
    expect(find.text(NabaStrings.ratingBackToMessage), findsOneWidget);
  });

  testWidgets('not owed: no tag', (tester) async {
    await _open(tester, required: false, vote: _down);

    expect(find.text(NabaStrings.ratingRequiredTag), findsNothing);
  });

  testWidgets('one drag handle', (tester) async {
    await _open(tester);

    expect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == 'Dismiss',
      ),
      findsOneWidget,
    );
  });

  testWidgets('the selected option is announced and marked', (tester) async {
    final semantics = tester.ensureSemantics();
    await _open(tester);
    expect(find.byIcon(Icons.check_circle), findsNothing);

    await _tap(tester, _helpful);

    expect(
      tester.getSemantics(_helpful),
      isSemantics(isSelected: true, isButton: true),
    );
    expect(
      tester.getSemantics(_notHelpful),
      isSemantics(isSelected: false, isButton: true),
    );
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('helpful submits up with no reasons', (tester) async {
    final opened = await _open(tester);
    await _tap(tester, _helpful);
    expect(find.text(EnrollmentStrings.submit), findsOneWidget);

    await _tap(tester, _button);

    expect(opened.rating, (vote: _up, reasons: null));
  });

  testWidgets('not helpful needs a reason; several can be chosen', (
    tester,
  ) async {
    final opened = await _open(tester);
    await _tap(tester, _notHelpful);

    for (final label in [
      NabaStrings.reasonTooLong,
      NabaStrings.reasonLanguageIssue,
      NabaStrings.reasonHardToUnderstand,
      NabaStrings.reasonNotRelevant,
      NabaStrings.reasonMoreDetails,
      NabaStrings.reasonIncorrect,
      NabaStrings.reasonOther,
    ]) {
      expect(_chip(label), findsOneWidget);
    }
    expect(find.byType(TextField), findsNothing);
    expect(find.text(NabaStrings.ratingChooseReason), findsOneWidget);
    expect(_enabled(tester), isFalse);

    await _tap(tester, _chip(NabaStrings.reasonOther));
    await _tap(tester, _chip(NabaStrings.reasonTooLong));
    await _tap(tester, _button);

    expect(opened.rating?.vote, _down);
    expect(opened.rating?.reasons, [
      VisitContentHelpfulnessReason.tooLong,
      VisitContentHelpfulnessReason.other,
    ]);
  });

  testWidgets('a chip can be unchosen', (tester) async {
    await _open(tester, vote: _down);
    await _tap(tester, _chip(NabaStrings.reasonOther));
    await _tap(tester, _chip(NabaStrings.reasonOther));

    expect(_enabled(tester), isFalse);
  });

  testWidgets('stored reasons are filled in', (tester) async {
    await _open(
      tester,
      vote: _down,
      reasons: [VisitContentHelpfulnessReason.languageIssue],
    );

    expect(_chosen(tester, NabaStrings.reasonLanguageIssue), isTrue);
    expect(_chosen(tester, NabaStrings.reasonTooLong), isFalse);
    expect(_enabled(tester), isTrue);
  });

  testWidgets('helpful hides the reasons, remembers them, never returns them', (
    tester,
  ) async {
    final opened = await _open(tester, vote: _down);
    await _tap(tester, _chip(NabaStrings.reasonTooLong));

    await _tap(tester, _helpful);
    expect(find.byType(CounsellingReasonOption), findsNothing);
    await _tap(tester, _notHelpful);
    expect(_chosen(tester, NabaStrings.reasonTooLong), isTrue);
    await _tap(tester, _helpful);
    await _tap(tester, _button);

    expect(opened.rating, (vote: _up, reasons: null));
  });

  testWidgets('back to message closes with nothing and says so', (
    tester,
  ) async {
    final opened = await _open(tester);

    await _tap(tester, find.text(NabaStrings.ratingBackToMessage));

    expect(opened.closed, 1);
    expect(opened.rating, isNull);
    expect(opened.backToMessage, 1);
  });

  for (final (name, close) in <(String, Future<void> Function(WidgetTester))>[
    ('a tap outside', (tester) => tester.tapAt(const Offset(5, 5))),
    ('system back', (tester) => tester.binding.handlePopRoute()),
    (
      'a drag down',
      (tester) => tester.fling(
        find.text(NabaStrings.ratingQuestion.first),
        const Offset(0, 600),
        2000,
      ),
    ),
  ]) {
    testWidgets('$name closes with nothing', (tester) async {
      final opened = await _open(tester);

      await close(tester);
      await tester.pumpAndSettle();

      expect(opened.closed, 1);
      expect(opened.rating, isNull);
      expect(opened.backToMessage, 0);
    });
  }

  testWidgets('a second tap on Submit pops the sheet only', (tester) async {
    final opened = await _open(tester, vote: _up);

    await tester.tap(_button);
    await tester.tap(_button, warnIfMissed: false);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(opened.closed, 1);
    expect(find.text('open'), findsOneWidget);
  });

  group('back to message stays on screen', () {
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await loadTranslations();
    });
    tearDown(() => AppLocale.current = AppLanguage.bangla);

    for (final size in const [Size(320, 480), Size(480, 320), Size(640, 360)]) {
      for (final scale in const [1.0, 1.3, 3.0]) {
        for (final bangla in [false, true]) {
          testWidgets('${size.width.toInt()}x${size.height.toInt()}, '
              'text $scale, ${bangla ? 'Bangla' : 'English'}', (tester) async {
            AppLocale.current = bangla
                ? AppLanguage.bangla
                : AppLanguage.english;
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(tester.view.reset);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );

            final opened = await _open(tester, vote: _down);
            expect(tester.takeException(), isNull);

            final back = find.ancestor(
              of: find.text(NabaStrings.ratingBackToMessage),
              matching: find.byWidgetPredicate((w) => w is TextButton),
            );
            expect(
              find.ancestor(of: back, matching: find.byType(Scrollable)),
              findsNothing,
            );
            for (final pinned in [back, _button]) {
              final rect = tester.getRect(pinned);
              expect(rect.top, greaterThanOrEqualTo(0));
              expect(rect.bottom, lessThanOrEqualTo(size.height));
              expect(pinned.hitTestable(), findsOneWidget);
            }

            // The choices keep enough room to be scrolled and tapped.
            expect(
              tester.getSize(find.byType(SingleChildScrollView).first).height,
              greaterThanOrEqualTo(48),
            );
            await tester.tap(back);
            await tester.pumpAndSettle();
            expect(opened.backToMessage, 1);
          });
        }
      }
    }
  });

  group('with translations', () {
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await loadTranslations();
    });
    tearDown(() => AppLocale.current = AppLanguage.bangla);

    for (final bangla in [false, true]) {
      testWidgets('question and options show both languages '
          '(app in ${bangla ? 'Bangla' : 'English'})', (tester) async {
        AppLocale.current = bangla ? AppLanguage.bangla : AppLanguage.english;
        await _open(tester);

        for (final text in [
          'Was this counselling message helpful?',
          'এই পরামর্শ বার্তাটি কি সহায়ক ছিল?',
          'Helpful',
          'সহায়ক',
          'Not helpful',
          'সহায়ক নয়',
        ]) {
          expect(find.text(text), findsOneWidget);
        }
      });
    }

    testWidgets('fits a small screen with large Bangla text', (tester) async {
      AppLocale.current = AppLanguage.bangla;
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final opened = await _open(tester, vote: _down);
      expect(tester.takeException(), isNull);
      await _tap(tester, _chip(NabaStrings.reasonNotRelevant));
      expect(tester.takeException(), isNull);
      await _tap(tester, _button);

      expect(opened.rating?.vote, _down);
    });
  });

  group('reason grid', () {
    // Width in logical pixels: a phone, and wide enough that no label is long.
    for (final (width, scale) in [(412.0, 1.0), (900.0, 1.0), (412.0, 3.0)]) {
      testWidgets('leaves no gap in a row ($width at ${scale}x)', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _open(tester, vote: _down);

        final grid = tester.getRect(find.byType(CounsellingReasonGrid));
        final rows = <double, List<Rect>>{};
        for (final e in find.byType(CounsellingReasonOption).evaluate()) {
          final rect = tester.getRect(find.byWidget(e.widget));
          rows.putIfAbsent(rect.top, () => []).add(rect);
        }
        for (final row in rows.values) {
          expect(row.first.left, moreOrLessEquals(grid.left, epsilon: 1));
          expect(row.last.right, moreOrLessEquals(grid.right, epsilon: 1));
        }
        if (width == 900) {
          expect(rows.values.where((row) => row.length == 2), hasLength(3));
        }
      });
    }

    testWidgets('a label over 80% of the width takes its own row', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _open(tester, vote: _down);

      final grid = tester.getRect(find.byType(CounsellingReasonGrid));
      // The test font draws this label wider than the whole row.
      expect(
        tester.getSize(_chip(NabaStrings.reasonNotRelevant)).width,
        moreOrLessEquals(grid.width, epsilon: 1),
      );
    });
  });

}
