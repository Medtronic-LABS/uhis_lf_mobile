/// Patient-scoped AI assistant — the floating "✦" sheet that answers strictly
/// about one patient and surfaces safe action buttons (Start visit, Open
/// referral, Call) wired to the *same* routines the patient screen uses.
///
/// The chat itself reuses [AssistantRepository.ask] with a `patientContext`
/// payload; the backend is instructed to answer only from that context and to
/// pick actions from a fixed allowlist ([AssistantActionType]).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/app_strings.dart';
import '../../core/i18n/app_locale.dart';
import 'package:uuid/uuid.dart';

import '../../core/telemetry/assistant_content_service.dart';
import '../../core/telemetry/telemetry_service.dart';
import '../visit/visit_start_helper.dart';
import '../../core/models/programme.dart';
import '../../core/models/referral.dart';
import '../referral/referral_repository.dart';
import '../visit/visit_controller.dart';
import 'assistant_models.dart';
import 'assistant_pii_placeholders.dart';
import 'assistant_repository.dart';
import '../../core/analytics/analytics.dart';
import '../../core/analytics/analytics_events.dart';
import '../../core/analytics/assistant_analytics.dart';

/// Everything the patient-scoped assistant needs: identity for the action
/// routines, a one-line context chip, a 2-line clinical summary, and the
/// structured [apiContext] sent to the backend.
class PatientAiContext {
  PatientAiContext({
    required this.patientId,
    required this.patientName,
    required this.chipLine,
    required this.summary,
    required this.apiContext,
    this.patientAge,
    this.patientGender,
    this.phone,
    this.householdId,
    this.villageId,
    this.memberId,
    this.programmes = const <Programme>[],
    this.diagnosisLabel,
    this.isDeceased = false,
    AssistantPiiPlaceholders? piiPlaceholders,
  }) : piiPlaceholders = piiPlaceholders ?? AssistantPiiPlaceholders();

  final String patientId;
  final String patientName;
  final int? patientAge;
  final String? patientGender;
  final String? phone;
  final String? householdId;
  final String? villageId;
  final String? memberId;
  final List<Programme> programmes;

  /// e.g. "ANC · 28y · Band 2 · BP 148/96".
  final String chipLine;

  /// 2-line clinical summary shown at the top of the sheet.
  final String summary;

  /// Referral diagnosis label default when the SK opens a referral from here.
  final String? diagnosisLabel;

  /// When true, start-visit actions are suppressed in the assistant UI.
  final bool isDeceased;

  /// Structured context sent to the backend so it can answer from the data.
  /// Carries [piiPlaceholders] tokens, never the patient's real name,
  /// village, date of birth, phone number or NID.
  final Map<String, dynamic> apiContext;

  /// Built from the same values as [apiContext]'s tokens: masks the real
  /// values in what the SK types, and swaps them back into an answer for
  /// display.
  final AssistantPiiPlaceholders piiPlaceholders;

  /// Up to 4 context-aware starter questions derived from [apiContext].
  /// Shown as chips in the intro state before the first message.
  List<AssistantStarter> get suggestedStarters {
    final ctx = apiContext;
    final progs = (ctx['activeProgrammes'] as List?)?.cast<String>() ?? [];
    final isPregnant = ctx['isPregnant'] == true;
    final riskReasons = (ctx['riskReasons'] as List?)?.cast<String>() ?? [];
    final followUps = (ctx['openFollowUps'] as List?) ?? [];
    final vitals = ctx['recentVitals'] as Map?;
    final visits = ctx['visitCount'] as int? ?? 0;
    final sbp = vitals?['bloodPressureSystolic'] as num?;

    final starters = <AssistantStarter>[
      // Overdue follow-up — highest priority
      if (followUps.isNotEmpty)
        AssistantStarter(AssistantStarterId.followUpsOverdue,
            PatientAiStrings.starterFollowUpsOverdue),
      // Danger signs from risk reasons
      if (riskReasons.isNotEmpty)
        AssistantStarter(AssistantStarterId.dangerSigns,
            PatientAiStrings.starterDangerSigns),
      // Programme-specific visit questions
      if (progs.contains('anc') && isPregnant)
        AssistantStarter(AssistantStarterId.ancProgress,
            PatientAiStrings.starterAncProgress),
      if (progs.contains('ncd'))
        AssistantStarter(AssistantStarterId.bpDiabetes,
            PatientAiStrings.starterBpDiabetes),
      if (progs.contains('epi'))
        AssistantStarter(
            AssistantStarterId.vaccines, PatientAiStrings.starterVaccines),
      if (progs.contains('tb'))
        AssistantStarter(AssistantStarterId.tb, PatientAiStrings.starterTb),
      if (progs.contains('pnc'))
        AssistantStarter(AssistantStarterId.pnc, PatientAiStrings.starterPnc),
      // Abnormal vitals
      if (sbp != null && sbp >= 140)
        AssistantStarter(
            AssistantStarterId.highBp, PatientAiStrings.starterHighBp),
      // Visit history
      if (visits > 0)
        AssistantStarter(
            AssistantStarterId.lastVisit, PatientAiStrings.starterLastVisit),
      // Referral question — always useful if high risk
      if (riskReasons.length >= 3)
        AssistantStarter(
            AssistantStarterId.referral, PatientAiStrings.starterReferral),
    ];

    // Fallback if nothing fired
    if (starters.isEmpty) {
      return [
        AssistantStarter(AssistantStarterId.generalDangerSigns,
            PatientAiStrings.starterGeneralDangerSigns),
        AssistantStarter(AssistantStarterId.generalThisVisit,
            PatientAiStrings.starterGeneralThisVisit),
        AssistantStarter(AssistantStarterId.generalReferral,
            PatientAiStrings.starterGeneralReferral),
      ];
    }

    // Dedupe and cap at 4
    final seen = <String>{};
    return starters.where((s) => seen.add(s.text)).take(4).toList();
  }
}

class PatientAiSheet extends StatefulWidget {
  const PatientAiSheet({super.key, required this.ctx});

  final PatientAiContext ctx;

  static Future<void> show(BuildContext context, PatientAiContext ctx) {
    Analytics.screen(AnalyticsScreen.aiAssistant); // GA (LEAP-152)
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PatientAiSheet(ctx: ctx),
    );
  }

  @override
  State<PatientAiSheet> createState() => _PatientAiSheetState();
}

class _PatientAiSheetState extends State<PatientAiSheet> {
  // Bounds how many prior turns ride along with each question — enough for
  // "and what about her BP?"-style follow-ups without letting a long session
  // grow the request payload unbounded.
  static const _maxHistoryTurns = 8;

  final List<ChatMessage> _messages = [];
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _loading = false;
  String? _error;

  final SpeechToText _speech = SpeechToText();
  bool _speechAvail = false;
  bool _listening = false;

  // GA (LEAP-152): ids, counts and timings, never the text.
  final _ga = GaAssistant(source: AnalyticsValue.patientProfile);

  /// Computed once so the chips shown match what GA reports as shown.
  late final List<AssistantStarter> _starters = widget.ctx.suggestedStarters;

  @override
  void initState() {
    super.initState();
    _ga
      ..opened()
      ..suggestionsShown([for (final s in _starters) s.id]);
    _input.addListener(() => _ga.inputChanged(_input.text));
    final ctx = widget.ctx.apiContext;
    debugPrint(
      '[PatientAI] context loaded — '
      'patient=${ctx['patientName']} '
      'age=${ctx['ageYears']} '
      'gender=${ctx['gender']} '
      'pregnant=${ctx['isPregnant']} '
      'programmes=${ctx['activeProgrammes']} '
      'riskBand=${ctx['riskBand']} '
      'visits=${ctx['visitCount']} '
      'lastVisit=${ctx['lastVisitDate']} '
      'encounters=${(ctx['recentEncounters'] as List?)?.length ?? 0} '
      'findings=${(ctx['clinicalFindings'] as List?)?.length ?? 0} '
      'followUps=${(ctx['openFollowUps'] as List?)?.length ?? 0} '
      'vitals=${ctx['recentVitals'] != null}',
    );
    _speech
        .initialize(
          onStatus: _onSpeechStatus,
          onError: (e) {
            _ga.voiceError(e.errorMsg);
            if (mounted) _setListening(false);
          },
        )
        .then((ok) {
      if (mounted) setState(() => _speechAvail = ok);
    });
  }

  void _onSpeechStatus(String status) {
    if (status == SpeechToText.notListeningStatus) _ga.voiceRecordingEnded();
    // The plugin sends `done` only after the final result.
    if (status == SpeechToText.doneStatus) _ga.voiceTranscriptionDone();
    if (status == SpeechToText.doneStatus ||
        status == SpeechToText.notListeningStatus) {
      _setListening(false);
    }
  }

  void _setListening(bool value) {
    if (!mounted) return;
    setState(() => _listening = value);
  }

  void _startListening() {
    if (!_speechAvail || _listening) return;
    _ga.voiceStarted();
    _speech.listen(
      onResult: (r) {
        final words = r.recognizedWords;
        _ga.voiceResult(words, isFinal: r.finalResult);
        _input.text = words;
        _input.selection =
            TextSelection.fromPosition(TextPosition(offset: words.length));
        if (r.finalResult) _setListening(false);
      },
      localeId: AppLocale.isBangla ? 'bn-BD' : 'en-IN',
      listenOptions: SpeechListenOptions(pauseFor: const Duration(seconds: 3)),
    );
    _setListening(true);
  }

  Future<void> _stopListening() async {
    _ga.voiceRecordingEnded();
    await _speech.stop();
    _setListening(false);
  }

  static String _gaFailureReason(Object e) {
    if (e is AssistantException) {
      final cause = e.cause;
      if (cause != null) return Analytics.failureReason(cause);
      return e.statusCode != null
          ? AnalyticsValue.serverError
          : AnalyticsValue.emptyAnswer;
    }
    return Analytics.failureReason(e);
  }

  @override
  void dispose() {
    debugPrint('[_PatientAiSheetState] dispose');
    _ga.closed();
    _speech.stop();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// [source] is set by the suggested-question chips (with [suggestionId])
  /// and the retry button; typed and voice sends leave it null and GA works
  /// out which it was (`assistant_asked.source`).
  Future<void> _send(String question,
      {String? source, String? suggestionId}) async {
    debugPrint('[_PatientAiSheetState] _send question=$question');
    final q = question.trim();
    if (q.isEmpty || _loading) return;
    // Snapshot prior turns before appending this question — the backend
    // gets what led up to this question, not the question itself twice.
    final history = _recentHistory();
    // What leaves the phone: the question with any of the patient's personal
    // details the SK typed swapped for their tokens. The bubble shows [q].
    final outgoing = widget.ctx.piiPlaceholders.mask(q);
    // Within-session repeat: did the SK already ask this exact question (after
    // normalisation) earlier in this chat? Computed BEFORE the current turn is
    // appended below. The global repeat rate is recomputed server-side.
    final askedAgain = _messages.any((m) =>
        m.role == MessageRole.user && _normQuestion(m.text) == _normQuestion(q));
    // Capture services before any await — context must not be used across an
    // async gap.
    final telemetry = _telemetryOrNull();
    final content = _assistantContentOrNull();
    final appLanguage = AppLocale.isBangla ? 'bn' : 'en';
    // One correlator per question, shared by the non-PHI telemetry event,
    // the gated question/answer content and GA (`question_id`) so the server
    // and reports can join them.
    final correlator = const Uuid().v4();
    final stopwatch = Stopwatch()..start();
    _ga.asked(
      questionId: correlator,
      text: q,
      askedAgain: askedAgain,
      source: source,
      suggestionId: suggestionId,
    );
    // Sent while the mic is still on: cancel (not stop, which delivers a
    // final result) so no late speech result refills the cleared box.
    if (_listening) {
      unawaited(_speech.cancel());
      _setListening(false);
    }
    _input.clear();
    setState(() {
      _error = null;
      _messages.add(ChatMessage(
        role: MessageRole.user,
        text: q,
        timestamp: DateTime.now(),
      ));
      _loading = true;
    });
    _scrollToBottom();
    try {
      final answer = await context.read<AssistantRepository>().ask(
            outgoing,
            patientContext: widget.ctx.apiContext,
            history: history,
          );
      stopwatch.stop();
      _ga.answered(
        questionId: correlator,
        ok: true,
        responseMs: stopwatch.elapsedMilliseconds,
      );
      // Fire-and-forget, non-PHI usage telemetry (LEAP-47). No question/answer
      // text — that is PHI and must never enter a telemetry event.
      unawaited(telemetry
          ?.recordAssistantAsk(
            askedAgain: askedAgain,
            appLanguage: appLanguage,
            generationMs: stopwatch.elapsedMilliseconds,
            deceasedContext: widget.ctx.isDeceased,
            correlator: correlator,
          )
          .catchError((_) {}));
      // The PHI question/answer text rides its own gated stream, joined to the
      // event above by [correlator].
      unawaited(content
          ?.recordAsk(
            correlator: correlator,
            question: outgoing,
            answer: answer.text,
            patientId: widget.ctx.patientId,
            appLanguage: appLanguage,
          )
          .catchError((_) {}));
      if (!mounted) return;
      setState(() {
        _messages.add(ChatMessage(
          role: MessageRole.assistant,
          text: answer.text,
          timestamp: DateTime.now(),
          actions: answer.actions,
        ));
        _loading = false;
      });
      _input.clear();
    } on AssistantException catch (e) {
      _ga.answered(
        questionId: correlator,
        ok: false,
        responseMs: stopwatch.elapsedMilliseconds,
        failureReason: _gaFailureReason(e),
      );
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
      _input.clear();
    } on Object catch (e) {
      _ga.answered(
        questionId: correlator,
        ok: false,
        responseMs: stopwatch.elapsedMilliseconds,
        failureReason: _gaFailureReason(e),
      );
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = AssistantStrings.errorMessage;
      });
      _input.clear();
    }
    _scrollToBottom();
  }

  /// Normalised question text for within-session repeat detection: lower-cased,
  /// trimmed, internal whitespace collapsed. Never stored or sent — used only
  /// to compare two questions on-device.
  String _normQuestion(String s) =>
      s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  /// The telemetry service if it is in the tree, else null. Telemetry is
  /// best-effort: a missing provider (e.g. in a test harness) must never break
  /// the chat.
  TelemetryService? _telemetryOrNull() {
    try {
      return context.read<TelemetryService>();
    } on Object {
      return null;
    }
  }

  /// The assistant-content service if it is in the tree, else null. PHI capture
  /// is best-effort: a missing provider must never break the chat.
  AssistantContentService? _assistantContentOrNull() {
    try {
      return context.read<AssistantContentService>();
    } on Object {
      return null;
    }
  }

  /// Last [_maxHistoryTurns] messages as `{role, text}` pairs for multi-turn
  /// continuity — without this, a follow-up like "and what about her BP?"
  /// loses all context from the answer it's referring to. The SK's own turns
  /// are masked like the question (answers already carry the tokens).
  List<Map<String, String>> _recentHistory() {
    final recent = _messages.length > _maxHistoryTurns
        ? _messages.sublist(_messages.length - _maxHistoryTurns)
        : _messages;
    return recent
        .map((m) => {
              'role': m.role.name,
              'text': widget.ctx.piiPlaceholders.mask(m.text),
            })
        .toList();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  // ── Actions — reuse the exact routines the patient screen uses ─────────────

  Future<void> _runAction(AssistantActionType type) async {
    debugPrint('[_PatientAiSheetState] _runAction type=$type');
    switch (type) {
      case AssistantActionType.startVisit:
        await _startVisit();
      case AssistantActionType.openReferral:
        await _openReferral();
      case AssistantActionType.callPatient:
        await _call();
      case AssistantActionType.scheduleFollowUp:
      case AssistantActionType.none:
        break;
    }
  }

  Future<void> _startVisit() async {
    if (widget.ctx.isDeceased) return;
    debugPrint('[_PatientAiSheetState] _startVisit patientId=${widget.ctx.patientId} patientName=${widget.ctx.patientName}');
    final c = widget.ctx;
    final controller = context.read<VisitController>();
    final programme =
        c.programmes.isNotEmpty ? c.programmes.first : Programme.unknown;
    final result = await startOrResumeVisit(
      context,
      controller: controller,
      patientId: c.patientId,
      programme: programme,
      patientName: c.patientName,
      patientAge: c.patientAge,
      patientGender: c.patientGender,
      householdId: c.householdId,
    );
    if (!mounted) return;
    if (result.succeeded) {
      final encounterId = result.encounterId!;
      Navigator.of(context).pop(); // close the AI sheet before navigating
      context.go('/patients/visit/$encounterId/flow?origin=patient', extra: {
        'patientId': c.patientId,
        'patientName': c.patientName,
        'patientAge': c.patientAge,
        'patientGender': c.patientGender,
        'householdId': c.householdId,
        'villageId': c.villageId,
        'memberId': c.memberId,
      });
    } else if (!result.messageAlreadyShown) {
      _snack(controller.error ?? PatientContextStrings.startVisitFailed);
    }
  }

  Future<void> _openReferral() async {
    debugPrint('[_PatientAiSheetState] _openReferral patientId=${widget.ctx.patientId} diagnosisLabel=${widget.ctx.diagnosisLabel}');
    final c = widget.ctx;
    try {
      await context.read<ReferralRepository>().create(
            patientId: c.patientId,
            slaTier: SlaTier.urgent,
            householdId: c.householdId,
            villageId: c.villageId,
            diagnosisLabel: c.diagnosisLabel ?? c.chipLine,
          );
      if (mounted) _snack(ReferralStrings.createSuccess);
    } catch (_) {
      if (mounted) _snack(ReferralStrings.createFailed);
    }
  }

  Future<void> _call() async {
    debugPrint('[_PatientAiSheetState] _call phone=${widget.ctx.phone}');
    final phone = widget.ctx.phone;
    if (phone == null || phone.trim().isEmpty) {
      _snack(PatientAiStrings.noPhone);
      return;
    }
    try {
      await launchUrl(Uri(scheme: 'tel', path: phone.trim()));
    } catch (_) {
      if (mounted) _snack(PatientAiStrings.dialFailed);
    }
  }

  void _snack(String m) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final height = MediaQuery.of(context).size.height * 0.88;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      height: height + bottomInset,
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        children: [
          _header(scheme),
          Expanded(
            child: _messages.isEmpty
                ? _intro(scheme)
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                    itemCount: _messages.length + (_loading ? 1 : 0),
                    itemBuilder: (context, i) {
                      if (i == _messages.length) {
                        return Padding(
                          padding: const EdgeInsets.all(12),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(AssistantStrings.thinkingIndicator,
                                style: const TextStyle(fontStyle: FontStyle.italic)),
                          ),
                        );
                      }
                      return _bubble(_messages[i], scheme);
                    },
                  ),
          ),
          if (_error != null) _errorBar(scheme),
          _inputBar(scheme, bottomInset),
        ],
      ),
    );
  }

  Widget _header(ColorScheme scheme) {
    final c = widget.ctx;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      decoration: BoxDecoration(
        color: scheme.primary,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome, color: Colors.white, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  PatientAiStrings.title(c.patientName),
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w800),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _intro(ColorScheme scheme) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(PatientAiStrings.intro,
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _starters
              .map((s) => ActionChip(
                    label: Text(s.text),
                    onPressed: () => _send(s.text,
                        source: AnalyticsValue.suggested, suggestionId: s.id),
                  ))
              .toList(),
        ),
      ],
    );
  }

  Widget _bubble(ChatMessage m, ColorScheme scheme) {
    final isUser = m.role == MessageRole.user;
    return Column(
      crossAxisAlignment:
          isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.all(12),
          constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.78),
          decoration: BoxDecoration(
            color: isUser ? scheme.primary : scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            // Stored text keeps the personal-detail tokens (it is sent back
            // as history); only the bubble shows the real values.
            isUser ? m.text : widget.ctx.piiPlaceholders.reveal(m.text),
            style: TextStyle(
                fontSize: 14,
                color: isUser ? Colors.white : scheme.onSurface),
          ),
        ),
        if (m.actions.isNotEmpty) _actionBar(m.actions, scheme),
      ],
    );
  }

  Widget _actionBar(List<AssistantAction> actions, ColorScheme scheme) {
    final visible = widget.ctx.isDeceased
        ? actions
            .where((a) => a.type != AssistantActionType.startVisit)
            .toList()
        : actions;
    if (visible.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: visible.map((a) {
          return FilledButton.tonalIcon(
            onPressed: () => _runAction(a.type),
            icon: Icon(_actionIcon(a.type), size: 16),
            // The label is the model's, so it may carry a token too.
            label: Text(widget.ctx.piiPlaceholders.reveal(a.label)),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              visualDensity: VisualDensity.compact,
            ),
          );
        }).toList(),
      ),
    );
  }

  IconData _actionIcon(AssistantActionType t) {
    switch (t) {
      case AssistantActionType.startVisit:
        return Icons.play_arrow_rounded;
      case AssistantActionType.openReferral:
        return Icons.send_rounded;
      case AssistantActionType.callPatient:
        return Icons.call;
      case AssistantActionType.scheduleFollowUp:
        return Icons.event_outlined;
      case AssistantActionType.none:
        return Icons.circle;
    }
  }

  Widget _errorBar(ColorScheme scheme) {
    return Container(
      width: double.infinity,
      color: scheme.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 18, color: scheme.error),
          const SizedBox(width: 8),
          Expanded(
              child: Text(_error!,
                  style: TextStyle(color: scheme.onErrorContainer, fontSize: 12))),
          TextButton(
            onPressed: () {
              final last = _messages.lastWhere(
                (m) => m.role == MessageRole.user,
                orElse: () => ChatMessage(
                    role: MessageRole.user, text: '', timestamp: DateTime.now()),
              );
              if (last.text.isNotEmpty) {
                setState(() => _error = null);
                _send(last.text, source: AnalyticsValue.retry);
              }
            },
            child: Text(AssistantStrings.retryLabel),
          ),
        ],
      ),
    );
  }

  Widget _inputBar(ColorScheme scheme, double bottomInset) {
    final borderColor = _listening ? Colors.red : scheme.outline;
    return Container(
      padding: EdgeInsets.fromLTRB(12, 8, 12, 10 + bottomInset),
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  readOnly: _listening,
                  enabled: !_loading,
                  textInputAction: TextInputAction.send,
                  onSubmitted: _send,
                  decoration: InputDecoration(
                    hintText: _listening
                        ? AssistantStrings.voiceListening
                        : PatientAiStrings.inputHint,
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide(color: borderColor),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide(color: borderColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide(
                        color: _listening ? Colors.red : scheme.primary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (_speechAvail)
                GestureDetector(
                  onTap: _listening ? _stopListening : _startListening,
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: _listening ? Colors.red : scheme.primary,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _listening ? Icons.stop_rounded : Icons.mic_none_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
              if (_speechAvail) const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _loading ? null : () => _send(_input.text),
                style: IconButton.styleFrom(
                  backgroundColor: scheme.primary,
                  foregroundColor: scheme.onPrimary,
                ),
                icon: const Icon(Icons.send_rounded),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(PatientAiStrings.scopeNote,
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}
