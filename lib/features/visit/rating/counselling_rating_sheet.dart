import 'package:flutter/material.dart';

import '../../../core/constants/app_strings.dart';
import '../../../core/telemetry/visit_content_entry.dart';
import '../../../core/theme/app_theme.dart';

/// What the SK submitted: a `VisitContentHelpfulnessVote` and, with a down
/// vote only, `VisitContentHelpfulnessReason` codes.
typedef CounsellingRating = ({String vote, List<String>? reasons});

/// Asks the SK to rate the counselling message. Returns null when the sheet is
/// closed without Submit. [required] marks a rating that is owed.
Future<CounsellingRating?> showCounsellingRatingSheet(
  BuildContext context, {
  required bool required,
  required VoidCallback onBackToMessage,
  String? initialVote,
  List<String>? initialReasons,
}) => showModalBottomSheet<CounsellingRating>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => CounsellingRatingSheet(
    required: required,
    onBackToMessage: onBackToMessage,
    initialVote: initialVote,
    initialReasons: initialReasons,
  ),
);

class CounsellingRatingSheet extends StatefulWidget {
  const CounsellingRatingSheet({
    super.key,
    required this.required,
    required this.onBackToMessage,
    this.initialVote,
    this.initialReasons,
  });

  final bool required;
  final VoidCallback onBackToMessage;
  final String? initialVote;
  final List<String>? initialReasons;

  @override
  State<CounsellingRatingSheet> createState() => _CounsellingRatingSheetState();
}

class _CounsellingRatingSheetState extends State<CounsellingRatingSheet> {
  static const double _pinnedMaxTextScale = 1.6;

  late String? _vote = widget.initialVote;

  /// Kept while Helpful is selected, so switching back does not lose them.
  late final Set<String> _reasons = {...?widget.initialReasons};

  bool get _down => _vote == VisitContentHelpfulnessVote.down;

  bool get _ready => _vote != null && (!_down || _reasons.isNotEmpty);

  /// A second tap during the closing animation must not pop the screen too.
  void _close([CounsellingRating? rating]) {
    if (ModalRoute.of(context)?.isCurrent ?? false) {
      Navigator.of(context).pop(rating);
    }
  }

  void _submit() => _close((
    vote: _vote!,
    reasons: _down ? VisitContentHelpfulnessReason.canonical(_reasons) : null,
  ));

  void _backToMessage() {
    widget.onBackToMessage();
    _close();
  }

  String get _buttonLabel {
    if (_vote == null) return NabaStrings.ratingChooseVote;
    if (!_ready) return NabaStrings.ratingChooseReason;
    return EnrollmentStrings.submit;
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xxxl,
          0,
          AppSpacing.xxxl,
          AppSpacing.md,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.required) const _RequiredTag(),
                      const _Question(),
                      const SizedBox(height: AppSpacing.xl),
                      _options(),
                      if (_down) ..._reasonPicker(),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              _pinned(
                FilledButton(
                  onPressed: _ready ? _submit : null,
                  child: Text(_buttonLabel, textAlign: TextAlign.center),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              // With large text only the footnote scrolls, so the body keeps
              // room and the link stays on screen.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight / 8,
                ),
                child: SingleChildScrollView(child: _footnote(context)),
              ),
              _pinned(
                TextButton.icon(
                  onPressed: _backToMessage,
                  icon: const Icon(Icons.arrow_back),
                  label: Text(NabaStrings.ratingBackToMessage),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The pinned controls stop growing here, or they would fill a small screen
  /// and leave no room for the choices.
  static Widget _pinned(Widget control) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: _pinnedMaxTextScale,
    child: control,
  );

  Widget _footnote(BuildContext context) => Text(
    NabaStrings.ratingFootnote,
    textAlign: TextAlign.center,
    style: AppTextStyles.chip.copyWith(
      fontWeight: FontWeight.w400,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );

  Widget _options() => IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: _option(
            vote: VisitContentHelpfulnessVote.up,
            glyph: NabaStrings.thumbsUpGlyph,
            lines: NabaStrings.helpfulOption,
            accent: AppColors.rangeNormal,
            fill: AppColors.rangeNormalSurface,
          ),
        ),
        const SizedBox(width: AppSpacing.xl),
        Expanded(
          child: _option(
            vote: VisitContentHelpfulnessVote.down,
            glyph: NabaStrings.thumbsDownGlyph,
            lines: NabaStrings.notHelpfulOption,
            accent: AppColors.rangeCritical,
            fill: AppColors.rangeCriticalSurface,
          ),
        ),
      ],
    ),
  );

  Widget _option({
    required String vote,
    required String glyph,
    required List<String> lines,
    required Color accent,
    required Color fill,
  }) => _VoteCard(
    glyph: glyph,
    lines: lines,
    accent: accent,
    fill: fill,
    selected: _vote == vote,
    onTap: () => setState(() => _vote = vote),
  );

  List<Widget> _reasonPicker() => [
    const SizedBox(height: AppSpacing.xxxl),
    Text.rich(
      TextSpan(
        text: NabaStrings.ratingWhatWasWrong,
        style: AppTextStyles.chip.copyWith(fontWeight: FontWeight.w800),
        children: [
          TextSpan(
            text: ' ${NabaStrings.requiredMark} ',
            style: const TextStyle(color: AppColors.rangeCritical),
          ),
          TextSpan(
            text: NabaStrings.ratingChooseAtLeastOne,
            style: const TextStyle(fontWeight: FontWeight.w400),
          ),
        ],
      ),
    ),
    const SizedBox(height: AppSpacing.md),
    Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.xs,
      children: [
        for (final reason in VisitContentHelpfulnessReason.all) _chip(reason),
      ],
    ),
  ];

  Widget _chip(String reason) {
    final selected = _reasons.contains(reason);
    return FilterChip(
      label: Text(_label(reason), softWrap: true),
      selected: selected,
      selectedColor: AppColors.followUpIconBg,
      checkmarkColor: AppColors.followUpIconFg,
      side: selected
          ? const BorderSide(color: AppColors.followUpIconFg, width: 1.5)
          : null,
      labelStyle: selected
          ? AppTextStyles.chip.copyWith(color: AppColors.followUpIconFg)
          : null,
      onSelected: (chosen) => setState(
        () => chosen ? _reasons.add(reason) : _reasons.remove(reason),
      ),
    );
  }

  static String _label(String reason) => switch (reason) {
    VisitContentHelpfulnessReason.tooLong => NabaStrings.reasonTooLong,
    VisitContentHelpfulnessReason.languageIssue =>
      NabaStrings.reasonLanguageIssue,
    VisitContentHelpfulnessReason.hardToUnderstand =>
      NabaStrings.reasonHardToUnderstand,
    VisitContentHelpfulnessReason.notRelevant => NabaStrings.reasonNotRelevant,
    VisitContentHelpfulnessReason.moreDetailsNeeded =>
      NabaStrings.reasonMoreDetails,
    VisitContentHelpfulnessReason.incorrect => NabaStrings.reasonIncorrect,
    _ => NabaStrings.reasonOther,
  };
}

/// Says the rating is owed.
class _RequiredTag extends StatelessWidget {
  const _RequiredTag();

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xl,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: AppColors.statusWarningSurface,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.star_rounded,
            size: 14,
            color: AppColors.statusWarningText,
          ),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              NabaStrings.ratingRequiredTag,
              style: AppTextStyles.chip.copyWith(
                color: AppColors.statusWarningText,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// The question, in both languages.
class _Question extends StatelessWidget {
  const _Question();

  @override
  Widget build(BuildContext context) {
    final lines = NabaStrings.ratingQuestion;
    final theme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(lines.first, style: theme.titleMedium),
        for (final line in lines.skip(1)) Text(line, style: theme.bodyMedium),
      ],
    );
  }
}

/// One of the two votes, as a large card.
class _VoteCard extends StatelessWidget {
  const _VoteCard({
    required this.glyph,
    required this.lines,
    required this.accent,
    required this.fill,
    required this.selected,
    required this.onTap,
  });

  final String glyph;
  final List<String> lines;
  final Color accent;
  final Color fill;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // The selected fill is pale in both themes, so its text stays dark.
    final text = selected ? AppColors.textPrimary : scheme.onSurface;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      child: Material(
        color: selected ? fill : scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.button),
          side: BorderSide(
            color: selected ? accent : scheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.button),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ExcludeSemantics(
                  child: Text(glyph, style: const TextStyle(fontSize: 28)),
                ),
                for (final line in lines)
                  Text(
                    line,
                    textAlign: TextAlign.center,
                    style: AppTextStyles.chip.copyWith(color: text),
                  ),
                // Not colour alone; the space is held so the card stays put.
                SizedBox.square(
                  dimension: 18,
                  child: selected
                      ? Icon(Icons.check_circle, size: 18, color: accent)
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
