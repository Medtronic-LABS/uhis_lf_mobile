import '../../../../core/constants/app_strings.dart';
import '../../../../core/i18n/app_locale.dart';
import '../../../../core/models/programme.dart';
import '../naba_models.dart';
import '../rule_based/rule_based_naba_builder.dart';
import '../rule_based/rule_based_naba_input.dart';

/// Combines the offline ANC guideline plan with the rule-based template for a
/// visit's other programmes, so a mixed visit (ANC + NCD, EPI, PNC, IMCI, TB)
/// keeps every programme's section when the device is offline.
///
/// The ANC section comes from the guideline result and replaces the template's
/// ANC section in place ([RuleBasedNabaBuilder.build] `overrides`); order,
/// fallback, summary, referral and the family-message frame stay with the
/// builder. Response-level guideline fields (pack versions, checklist,
/// rationale, danger signs, citations) come from the ANC result; template
/// lines cite nothing.
class OfflineNabaPlanMerger {
  const OfflineNabaPlanMerger();

  /// The plan to show for [anc], the offline ANC guideline plan.
  ///
  /// - ANC is not in the plan (pregnancy-outcome-only or PNC-mother visit, or
  ///   no ANC at all): the template whole, with no ANC content.
  /// - ANC is the only programme: [anc] unchanged.
  /// - Otherwise: ANC guideline section plus the other programmes' template.
  NabaResponse merge(NabaResponse anc, RuleBasedNabaBuilder builder) {
    final programmes = builder.programmes;
    if (!programmes.anc) return builder.build();
    final others = RuleBasedNabaBuilder.programmeOrder
        .where((p) => p != Programme.anc && programmes.contains(p))
        .isNotEmpty;
    if (!others) return anc;

    final block = _AncWhatsappBlock.of(anc);
    final overrides = {
      Programme.anc: RuleBasedSection(
        actions: anc.nextActions,
        counselling: anc.counselling,
        followUp: anc.followUp,
        whatsappLines: block.lines,
      ),
    };
    final template = builder.build(overrides: overrides);
    // The family message is always Bangla, so the template sections for the
    // other programmes are built under the same language.
    final whatsapp = AppLocale.runAs(
      AppLanguage.bangla,
      () => builder.whatsappMessage(overrides: overrides),
    );

    return NabaResponse(
      requestId: template.requestId,
      modelVersion: anc.modelVersion,
      generatedAt: template.generatedAt,
      rationale: anc.rationale,
      visitSummary: template.visitSummary,
      nextActions: template.nextActions,
      dangerSigns: anc.dangerSigns,
      followUp: template.followUp,
      counselling: template.counselling,
      whatsappSummary: whatsapp,
      referralRecommendation:
          anc.referralRecommendation ?? template.referralRecommendation,
      citations: _citations(anc, template, whatsapp, block),
      guidelinePacks: anc.guidelinePacks,
      trimesterChecklist: anc.trimesterChecklist,
      provisional: anc.provisional,
    );
  }

  /// ANC is first in plan order, so its lines lead each merged list and the
  /// rest are template lines with no citation.
  Map<String, List<List<String>>> _citations(
    NabaResponse anc,
    NabaResponse template,
    String whatsapp,
    _AncWhatsappBlock block,
  ) {
    List<List<String>> lead(String field, int total) {
      final own = anc.citations[field] ?? const <List<String>>[];
      return [
        ...own,
        for (var i = own.length; i < total; i++) const <String>[],
      ];
    }

    final lines = whatsapp.split('\n').where((l) => l.trim().isNotEmpty).length;
    return {
      ...anc.citations,
      'next_actions': lead('next_actions', template.nextActions.length),
      'follow_up': lead('follow_up', template.followUp.length),
      'counselling': lead('counselling', template.counselling.length),
      'whatsapp_summary': [
        for (var i = 0; i < block.leadingLines; i++) const <String>[],
        ...block.ids,
        for (var i = block.leadingLines + block.ids.length; i < lines; i++)
          const <String>[],
      ],
    };
  }
}

/// The ANC part of the offline family message, lifted out of the finished
/// ANC message by removing the frame the template builder supplies itself
/// (greeting before, optional referral warning and closing after).
class _AncWhatsappBlock {
  _AncWhatsappBlock(this.lines, this.ids, this.leadingLines);

  /// Section lines for [RuleBasedSection.whatsappLines], blank lines kept.
  final List<String> lines;

  /// One citation list per non-empty entry of [lines].
  final List<List<String>> ids;

  /// Non-empty frame lines before the block (the greeting).
  final int leadingLines;

  static int _count(String text) =>
      text.split('\n').where((l) => l.trim().isNotEmpty).length;

  static _AncWhatsappBlock of(NabaResponse anc) {
    final (greeting, trailing) = AppLocale.runAs(AppLanguage.bangla, () {
      var tail = _count(VisitFlowStrings.whatsappClosing);
      if (anc.referralRecommendation != null) {
        tail += _count(VisitFlowStrings.whatsappReferralWarning);
      }
      return (_count(VisitFlowStrings.whatsappGreeting), tail);
    });
    final all = (anc.whatsappSummary ?? '').split('\n');
    final filled = [
      for (var i = 0; i < all.length; i++)
        if (all[i].trim().isNotEmpty) i,
    ];
    final cited = anc.citations['whatsapp_summary'] ?? const [];
    final end = filled.length - trailing;
    if (end <= greeting) return _AncWhatsappBlock(const [], const [], greeting);
    final first = filled[greeting];
    final last = filled[end - 1];
    return _AncWhatsappBlock(
      ['', ...all.sublist(first, last + 1).map((l) => l.trimRight())],
      [
        for (var i = greeting; i < end; i++)
          i < cited.length ? cited[i] : const <String>[],
      ],
      greeting,
    );
  }
}
