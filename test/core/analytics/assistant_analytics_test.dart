import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/analytics/analytics.dart';
import 'package:uhis_next/core/analytics/analytics_events.dart';
import 'package:uhis_next/core/analytics/assistant_analytics.dart';

class _Sink implements AnalyticsSink {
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

  List<Map<String, Object>> named(String name) => [
    for (final e in events)
      if (e.$1 == name) e.$2,
  ];

  List<String> get names => [for (final e in events) e.$1];
}

void main() {
  late _Sink sink;
  late int now;
  int clock() => now;
  late GaAssistant ga;

  setUp(() {
    sink = _Sink();
    Analytics.sink = sink;
    now = 1000;
    ga = GaAssistant(source: AnalyticsValue.patientProfile, clock: clock);
  });
  tearDown(() => Analytics.sink = null);

  Map<String, Object> discard() =>
      sink.named(AnalyticsEvent.assistantVoiceDiscarded).single;

  group('session', () {
    test('every event carries the same assistant_session_id', () {
      ga
        ..opened()
        ..suggestionsShown(['danger_signs'])
        ..voiceStarted()
        ..asked(questionId: 'q1', text: 'hi', askedAgain: false)
        ..answered(questionId: 'q1', ok: true, responseMs: 10)
        ..closed();

      expect(sink.events, isNotEmpty);
      for (final (_, params) in sink.events) {
        expect(params[AnalyticsParam.assistantSessionId], ga.sessionId);
      }
      expect(ga.sessionId, matches(RegExp(r'^[0-9a-f]{16}$')));
    });

    test('opened sends the source', () {
      ga.opened();
      expect(
        sink.named(AnalyticsEvent.aiAssistantOpened).single,
        containsPair(AnalyticsParam.source, AnalyticsValue.patientProfile),
      );
    });

    test('each open gets its own session id', () {
      final other = GaAssistant(source: AnalyticsValue.patientProfile);
      expect(other.sessionId, isNot(ga.sessionId));
    });

    test('suggestions shown are sent one per chip with their position', () {
      ga.suggestionsShown(['follow_ups_overdue', 'last_visit']);
      final shown = sink.named(AnalyticsEvent.assistantSuggestionShown);
      expect(
        [for (final s in shown) s[AnalyticsParam.suggestionId]],
        ['follow_ups_overdue', 'last_visit'],
      );
      expect([for (final s in shown) s[AnalyticsParam.position]], [1, 2]);
    });

    test('closed sends totals once', () {
      ga
        ..asked(questionId: 'q1', text: 'a', askedAgain: false)
        ..answered(questionId: 'q1', ok: true, responseMs: 1200)
        ..asked(questionId: 'q2', text: 'b', askedAgain: false)
        ..answered(
          questionId: 'q2',
          ok: false,
          responseMs: 30000,
          failureReason: AnalyticsValue.timeout,
        );
      now = 61000;
      ga
        ..closed()
        ..closed();

      final closed = sink.named(AnalyticsEvent.assistantClosed).single;
      expect(closed[AnalyticsParam.durationMs], 60000);
      expect(closed[AnalyticsParam.questions], 2);
      expect(closed[AnalyticsParam.answered], 1);
      expect(closed[AnalyticsParam.failed], 1);
      expect(closed[AnalyticsParam.totalResponseMs], 1200);
    });
  });

  group('questions', () {
    test('a typed question carries question_id and no voice params', () {
      final source = ga.asked(
        questionId: 'q1',
        text: 'any danger?',
        askedAgain: false,
      );

      expect(source, AnalyticsValue.typed);
      final asked = sink.named(AnalyticsEvent.assistantAsked).single;
      expect(asked[AnalyticsParam.questionId], 'q1');
      expect(asked[AnalyticsParam.source], AnalyticsValue.typed);
      expect(asked[AnalyticsParam.askedAgain], 'false');
      expect(asked.containsKey(AnalyticsParam.voiceId), isFalse);
      expect(asked.containsKey(AnalyticsParam.textEdited), isFalse);
      expect(asked.containsKey(AnalyticsParam.suggestionId), isFalse);
    });

    test('a suggested question carries its suggestion_id', () {
      ga.asked(
        questionId: 'q1',
        text: 'Which vaccines are due?',
        askedAgain: false,
        source: AnalyticsValue.suggested,
        suggestionId: 'vaccines',
      );
      final asked = sink.named(AnalyticsEvent.assistantAsked).single;
      expect(asked[AnalyticsParam.source], AnalyticsValue.suggested);
      expect(asked[AnalyticsParam.suggestionId], 'vaccines');
    });

    test('a retry is never counted as asked again', () {
      ga.asked(
        questionId: 'q2',
        text: 'a',
        askedAgain: true,
        source: AnalyticsValue.retry,
      );
      expect(
        sink.named(AnalyticsEvent.assistantAsked).single,
        containsPair(AnalyticsParam.askedAgain, 'false'),
      );
    });

    test('answers carry question_id; failure_reason only on failure', () {
      ga
        ..answered(
          questionId: 'q1',
          ok: true,
          responseMs: 900,
          failureReason: AnalyticsValue.other,
        )
        ..answered(
          questionId: 'q2',
          ok: false,
          responseMs: 50,
          failureReason: AnalyticsValue.offline,
        );

      final answers = sink.named(AnalyticsEvent.assistantAnswered);
      expect(answers[0][AnalyticsParam.questionId], 'q1');
      expect(answers[0][AnalyticsParam.result], AnalyticsValue.success);
      expect(answers[0][AnalyticsParam.responseMs], 900);
      expect(answers[0].containsKey(AnalyticsParam.failureReason), isFalse);
      expect(answers[1][AnalyticsParam.questionId], 'q2');
      expect(answers[1][AnalyticsParam.result], AnalyticsValue.failed);
      expect(answers[1][AnalyticsParam.failureReason], AnalyticsValue.offline);
    });
  });

  group('voice', () {
    test('mic to sent unedited passes every step with one voice_id', () {
      ga.voiceStarted();
      ga.voiceResult('is her', isFinal: false);
      now = 4000;
      ga.voiceRecordingEnded();
      ga.voiceResult('is her BP high', isFinal: true);
      ga.voiceTranscriptionDone(); // the plugin's `done` after the final
      final source = ga.asked(
        questionId: 'q1',
        text: ' is her  bp high ',
        askedAgain: false,
      );

      expect(source, AnalyticsValue.voice);
      expect(sink.names, [
        AnalyticsEvent.assistantVoiceStarted,
        AnalyticsEvent.assistantVoiceRecorded,
        AnalyticsEvent.assistantVoiceTranscribed,
        AnalyticsEvent.assistantAsked,
      ]);
      final voiceId = sink
          .named(AnalyticsEvent.assistantVoiceStarted)
          .single[AnalyticsParam.voiceId];
      expect(voiceId, isA<String>());
      expect(
        sink.named(AnalyticsEvent.assistantVoiceRecorded).single,
        allOf(
          containsPair(AnalyticsParam.voiceId, voiceId),
          containsPair(AnalyticsParam.durationMs, 3000),
        ),
      );
      expect(
        sink.named(AnalyticsEvent.assistantVoiceTranscribed).single,
        allOf(
          containsPair(AnalyticsParam.voiceId, voiceId),
          containsPair(AnalyticsParam.result, AnalyticsValue.success),
        ),
      );
      final asked = sink.named(AnalyticsEvent.assistantAsked).single;
      expect(asked[AnalyticsParam.voiceId], voiceId);
      expect(
        asked[AnalyticsParam.textEdited],
        'false',
        reason: 'case and spacing differences are not edits',
      );
    });

    test('changing the transcript before sending is text_edited', () {
      ga
        ..voiceStarted()
        ..voiceResult('is her BP high', isFinal: true)
        ..asked(
          questionId: 'q1',
          text: 'is her BP high today',
          askedAgain: false,
        );
      expect(
        sink.named(AnalyticsEvent.assistantAsked).single,
        containsPair(AnalyticsParam.textEdited, 'true'),
      );
    });

    test('an empty transcript is discarded as no_speech at transcription', () {
      ga
        ..voiceStarted()
        ..voiceRecordingEnded()
        ..voiceTranscriptionDone();

      expect(
        sink.named(AnalyticsEvent.assistantVoiceTranscribed).single,
        containsPair(AnalyticsParam.result, AnalyticsValue.noSpeech),
      );
      expect(discard()[AnalyticsParam.discardReason], AnalyticsValue.noSpeech);
      expect(discard()[AnalyticsParam.stage], AnalyticsValue.transcription);
    });

    test('a no-match engine error is no_speech after recording', () {
      ga
        ..voiceStarted()
        ..voiceError('error_no_match')
        ..voiceTranscriptionDone(); // a trailing `done` changes nothing

      expect(sink.names, [
        AnalyticsEvent.assistantVoiceStarted,
        AnalyticsEvent.assistantVoiceRecorded,
        AnalyticsEvent.assistantVoiceTranscribed,
        AnalyticsEvent.assistantVoiceDiscarded,
      ]);
      expect(discard()[AnalyticsParam.discardReason], AnalyticsValue.noSpeech);
      expect(discard()[AnalyticsParam.stage], AnalyticsValue.transcription);
    });

    test('another engine error while recording is error at recording', () {
      ga
        ..voiceStarted()
        ..voiceError('error_network');

      expect(sink.named(AnalyticsEvent.assistantVoiceRecorded), isEmpty);
      expect(discard()[AnalyticsParam.discardReason], AnalyticsValue.error);
      expect(discard()[AnalyticsParam.stage], AnalyticsValue.recording);
    });

    test('an engine error after recording is error at transcription', () {
      ga
        ..voiceStarted()
        ..voiceRecordingEnded()
        ..voiceError('error_server');

      expect(
        sink.named(AnalyticsEvent.assistantVoiceTranscribed).single,
        containsPair(AnalyticsParam.result, AnalyticsValue.error),
      );
      expect(discard()[AnalyticsParam.discardReason], AnalyticsValue.error);
      expect(discard()[AnalyticsParam.stage], AnalyticsValue.transcription);
    });

    test('clearing the transcript discards it; the next send is typed', () {
      ga
        ..voiceStarted()
        ..voiceResult('is her BP high', isFinal: true)
        ..inputChanged('is her BP')
        ..inputChanged('');
      expect(discard()[AnalyticsParam.discardReason], AnalyticsValue.cleared);
      expect(discard()[AnalyticsParam.stage], AnalyticsValue.review);

      final source = ga.asked(
        questionId: 'q1',
        text: 'typed instead',
        askedAgain: false,
      );
      expect(source, AnalyticsValue.typed);
    });

    test('a second mic tap replaces the waiting transcript', () {
      ga
        ..voiceStarted()
        ..voiceResult('first try', isFinal: true)
        ..voiceStarted();

      expect(discard()[AnalyticsParam.discardReason], AnalyticsValue.replaced);
      expect(discard()[AnalyticsParam.stage], AnalyticsValue.review);
      final ids = [
        for (final s in sink.named(AnalyticsEvent.assistantVoiceStarted))
          s[AnalyticsParam.voiceId],
      ];
      expect(ids.toSet(), hasLength(2));
    });

    test('a chip send replaces the waiting transcript', () {
      ga
        ..voiceStarted()
        ..voiceResult('first try', isFinal: true)
        ..asked(
          questionId: 'q1',
          text: 'Any danger signs?',
          askedAgain: false,
          source: AnalyticsValue.suggested,
          suggestionId: 'danger_signs',
        );

      expect(discard()[AnalyticsParam.discardReason], AnalyticsValue.replaced);
      final asked = sink.named(AnalyticsEvent.assistantAsked).single;
      expect(asked[AnalyticsParam.source], AnalyticsValue.suggested);
      expect(asked.containsKey(AnalyticsParam.voiceId), isFalse);
    });

    test('closing the sheet discards an open attempt', () {
      ga
        ..voiceStarted()
        ..closed();
      expect(discard()[AnalyticsParam.discardReason], AnalyticsValue.closed);
      expect(discard()[AnalyticsParam.stage], AnalyticsValue.recording);
    });

    test('sending while still listening completes the funnel steps', () {
      ga
        ..voiceStarted()
        ..voiceResult('is her BP', isFinal: false)
        ..asked(questionId: 'q1', text: 'is her BP', askedAgain: false)
        // Late plugin callbacks after the send change nothing.
        ..voiceRecordingEnded()
        ..voiceResult('is her BP high', isFinal: true)
        ..voiceTranscriptionDone();

      expect(sink.names, [
        AnalyticsEvent.assistantVoiceStarted,
        AnalyticsEvent.assistantVoiceRecorded,
        AnalyticsEvent.assistantVoiceTranscribed,
        AnalyticsEvent.assistantAsked,
      ]);
      expect(
        sink.named(AnalyticsEvent.assistantAsked).single,
        containsPair(AnalyticsParam.textEdited, 'false'),
      );
    });

    test('discards always equal mic taps minus voice questions', () {
      ga
        ..voiceStarted() // sent
        ..voiceResult('one', isFinal: true)
        ..asked(questionId: 'q1', text: 'one', askedAgain: false)
        ..voiceStarted() // no speech
        ..voiceTranscriptionDone()
        ..voiceStarted() // replaced
        ..voiceResult('two', isFinal: true)
        ..voiceStarted() // cleared
        ..voiceResult('three', isFinal: true)
        ..inputChanged('')
        ..voiceStarted() // sent, edited
        ..voiceResult('four', isFinal: true)
        ..asked(questionId: 'q2', text: 'four more', askedAgain: false)
        ..voiceStarted() // closed
        ..closed();

      final taps = sink.named(AnalyticsEvent.assistantVoiceStarted).length;
      final voiceQuestions = sink
          .named(AnalyticsEvent.assistantAsked)
          .where((a) => a[AnalyticsParam.source] == AnalyticsValue.voice)
          .length;
      final discards = sink.named(AnalyticsEvent.assistantVoiceDiscarded);
      expect(taps, 6);
      expect(voiceQuestions, 2);
      expect(discards, hasLength(taps - voiceQuestions));
    });
  });
}
