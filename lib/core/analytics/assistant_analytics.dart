/// GA events for one open of the patient AI assistant sheet (LEAP-152).
///
/// [GaAssistant] sends `ai_assistant_opened`, `assistant_suggestion_shown`,
/// `assistant_asked`, `assistant_answered`, `assistant_closed` and the voice
/// events. Every event carries `assistant_session_id`, so reports can tell
/// which opens led to a question.
///
/// Voice: each mic tap starts one attempt (`voice_id`) that ends exactly once,
/// either sent as a question (`assistant_asked`, `source` = voice) or
/// discarded (`assistant_voice_discarded`). So discarded attempts always equal
/// mic taps minus voice questions. Steps in between:
/// `assistant_voice_recorded` when the mic stops and
/// `assistant_voice_transcribed` when the final transcript is known.
///
/// PRIVACY: never the question, transcript or answer text; only ids, fixed
/// choices, counts, durations and true/false.
///
/// Pure Dart with an injectable clock so the rules are unit-testable.
library;

import 'analytics.dart';
import 'analytics_events.dart';

/// How far a voice attempt has got.
enum _VoiceStage { recording, transcription, review }

class _VoiceAttempt {
  _VoiceAttempt(this.id, this.startedAt);
  final String id;
  final int startedAt;
  _VoiceStage stage = _VoiceStage.recording;
  String transcript = '';
}

/// One open of the patient assistant sheet, as GA sees it.
class GaAssistant {
  GaAssistant({required this.source, int Function()? clock})
    : _clock = clock ?? _wallClock,
      sessionId = Analytics.randomId() {
    _openedAt = _clock();
  }

  static int _wallClock() => DateTime.now().millisecondsSinceEpoch;

  /// Where the sheet was opened from (`ai_assistant_opened.source`).
  final String source;

  /// `assistant_session_id`.
  final String sessionId;

  final int Function() _clock;
  late final int _openedAt;
  int _questions = 0;
  int _answered = 0;
  int _failed = 0;
  int _totalResponseMs = 0;
  _VoiceAttempt? _voice;
  bool _closed = false;

  /// Speech engine errors that mean "heard nothing usable", not a fault.
  static const _noSpeechErrors = {'error_no_match', 'error_speech_timeout'};

  /// The sheet is on screen.
  void opened() =>
      _event(AnalyticsEvent.aiAssistantOpened, {AnalyticsParam.source: source});

  /// The starter chips shown on open, in display order.
  void suggestionsShown(List<String> suggestionIds) {
    for (var i = 0; i < suggestionIds.length; i++) {
      _event(AnalyticsEvent.assistantSuggestionShown, {
        AnalyticsParam.suggestionId: suggestionIds[i],
        AnalyticsParam.position: i + 1,
      });
    }
  }

  // ── Voice ─────────────────────────────────────────────────────────────────

  /// The SK tapped the mic. An earlier attempt still waiting to be sent is
  /// discarded as replaced: the new recording overwrites its text.
  void voiceStarted() {
    _discardVoice(AnalyticsValue.replaced);
    final attempt = _VoiceAttempt(Analytics.randomId(), _clock());
    _voice = attempt;
    _event(AnalyticsEvent.assistantVoiceStarted, {
      AnalyticsParam.voiceId: attempt.id,
    });
  }

  /// A speech result arrived. [isFinal] means the engine has finished.
  void voiceResult(String words, {required bool isFinal}) {
    final v = _voice;
    if (v == null || v.stage == _VoiceStage.review) return;
    v.transcript = words;
    if (isFinal) voiceTranscriptionDone();
  }

  /// The mic stopped listening (the SK tapped stop, or the engine paused).
  void voiceRecordingEnded() {
    final v = _voice;
    if (v == null || v.stage != _VoiceStage.recording) return;
    v.stage = _VoiceStage.transcription;
    _event(AnalyticsEvent.assistantVoiceRecorded, {
      AnalyticsParam.voiceId: v.id,
      AnalyticsParam.durationMs: _clock() - v.startedAt,
    });
  }

  /// The engine has delivered its last result. An empty transcript is
  /// discarded as `no_speech`; otherwise the text waits for the SK to send.
  void voiceTranscriptionDone() {
    voiceRecordingEnded();
    final v = _voice;
    if (v == null || v.stage != _VoiceStage.transcription) return;
    if (v.transcript.trim().isEmpty) {
      _transcribed(v, AnalyticsValue.noSpeech);
      _discardVoice(AnalyticsValue.noSpeech);
    } else {
      _transcribed(v, AnalyticsValue.success);
      v.stage = _VoiceStage.review;
    }
  }

  /// The speech engine reported [errorMsg] (e.g. `error_no_match`).
  void voiceError(String errorMsg) {
    final v = _voice;
    if (v == null || v.stage == _VoiceStage.review) return;
    final noSpeech = _noSpeechErrors.contains(errorMsg);
    if (noSpeech) voiceRecordingEnded();
    if (v.stage == _VoiceStage.transcription) {
      _transcribed(
        v,
        noSpeech ? AnalyticsValue.noSpeech : AnalyticsValue.error,
      );
    }
    _discardVoice(noSpeech ? AnalyticsValue.noSpeech : AnalyticsValue.error);
  }

  /// The input box text changed. Emptying a transcript waiting to be sent
  /// discards it as cleared.
  void inputChanged(String text) {
    if (_voice?.stage == _VoiceStage.review && text.trim().isEmpty) {
      _discardVoice(AnalyticsValue.cleared);
    }
  }

  // ── Questions ─────────────────────────────────────────────────────────────

  /// A question was sent. [source] is `suggested` or `retry` for chip and
  /// retry sends, null for the send button / keyboard, which resolves to
  /// `voice` when the text came from a voice attempt, else `typed`.
  /// Returns the resolved source.
  String asked({
    required String questionId,
    required String text,
    required bool askedAgain,
    String? source,
    String? suggestionId,
  }) {
    final v = _voice;
    final voice = source == null && text.trim().isNotEmpty ? v : null;
    final resolved =
        source ?? (voice != null ? AnalyticsValue.voice : AnalyticsValue.typed);
    bool? edited;
    if (voice != null) {
      // Sent before the engine finished: the text in the box is the
      // transcript so far, so the attempt still passes every step.
      if (voice.stage != _VoiceStage.review) {
        if (voice.transcript.trim().isEmpty) voice.transcript = text;
        voiceTranscriptionDone();
      }
      // Also true when the SK typed over the transcript without emptying
      // the box: still counted as a voice question (see text_edited).
      edited = _norm(text) != _norm(voice.transcript);
      _voice = null;
    } else {
      // A chip or retry send clears the box, losing any pending transcript.
      _discardVoice(AnalyticsValue.replaced);
    }
    _questions++;
    _event(AnalyticsEvent.assistantAsked, {
      AnalyticsParam.questionId: questionId,
      AnalyticsParam.source: resolved,
      // A retry re-sends after a failure; it is not the SK repeating.
      AnalyticsParam.askedAgain: resolved != AnalyticsValue.retry && askedAgain,
      AnalyticsParam.suggestionId: resolved == AnalyticsValue.suggested
          ? suggestionId
          : null,
      AnalyticsParam.voiceId: voice?.id,
      AnalyticsParam.textEdited: edited,
    });
    return resolved;
  }

  /// The answer to [questionId] arrived ([ok]) or failed.
  void answered({
    required String questionId,
    required bool ok,
    required int responseMs,
    String? failureReason,
  }) {
    if (ok) {
      _answered++;
      _totalResponseMs += responseMs;
    } else {
      _failed++;
    }
    _event(AnalyticsEvent.assistantAnswered, {
      AnalyticsParam.questionId: questionId,
      AnalyticsParam.result: ok
          ? AnalyticsValue.success
          : AnalyticsValue.failed,
      AnalyticsParam.failureReason: ok ? null : failureReason,
      AnalyticsParam.responseMs: responseMs,
    });
  }

  /// The sheet closed. Sends once; a voice attempt still open is discarded.
  void closed() {
    if (_closed) return;
    _closed = true;
    _discardVoice(AnalyticsValue.closed);
    _event(AnalyticsEvent.assistantClosed, {
      AnalyticsParam.durationMs: _clock() - _openedAt,
      AnalyticsParam.questions: _questions,
      AnalyticsParam.answered: _answered,
      AnalyticsParam.failed: _failed,
      AnalyticsParam.totalResponseMs: _totalResponseMs,
    });
  }

  // ── Internals ─────────────────────────────────────────────────────────────

  void _transcribed(_VoiceAttempt v, String result) => _event(
    AnalyticsEvent.assistantVoiceTranscribed,
    {AnalyticsParam.voiceId: v.id, AnalyticsParam.result: result},
  );

  void _discardVoice(String reason) {
    final v = _voice;
    if (v == null) return;
    _voice = null;
    _event(AnalyticsEvent.assistantVoiceDiscarded, {
      AnalyticsParam.voiceId: v.id,
      AnalyticsParam.discardReason: reason,
      AnalyticsParam.stage: switch (v.stage) {
        _VoiceStage.recording => AnalyticsValue.recording,
        _VoiceStage.transcription => AnalyticsValue.transcription,
        _VoiceStage.review => AnalyticsValue.review,
      },
    });
  }

  static String _norm(String s) =>
      s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  void _event(String name, Map<String, Object?> params) => Analytics.event(
    name,
    {AnalyticsParam.assistantSessionId: sessionId, ...params},
  );
}
