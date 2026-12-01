import '../../../../core/constants/app_strings.dart';
import '../../../../core/i18n/app_locale.dart';
import '../../../../core/models/programme.dart';
import '../naba_models.dart';
import '../rule_based/rule_based_naba_builder.dart';
import '../rule_based/rule_based_naba_input.dart';
import 'anc_offline_section.dart';
import 'offline_naba_service.dart';

/// Combines the offline ANC guideline plan with the rule-based template for a
/// visit's other programmes, so a mixed visit (ANC + NCD, EPI, PNC, IMCI, TB)
/// keeps every programme's section when the device is offline.
///
/// The ANC section comes from the guideline [AncOfflineSection] and replaces
/// the template's ANC section in place ([RuleBasedNabaBuilder.build] `overrides`); order,
/// fallback, summary, referral and the family-message frame stay with the
/// builder. Response-level guideline fields (pack versions, checklist,
/// rationale, danger signs, citations) come from the ANC result; template
/// lines cite nothing.
class OfflineNabaPlanMerger {
  const OfflineNabaPlanMerger();

  /// The plan to show for [offline], the offline ANC guideline plan.
  ///
  /// - ANC is not in the plan (pregnancy-outcome-only or PNC-mother visit, or
  ///   no ANC at all): the template whole, with no ANC content.
  /// - ANC is the only programme: the ANC response unchanged.
  /// - Otherwise: ANC guideline section plus the other programmes' template.
  NabaResponse merge(OfflineNabaResult offline, RuleBasedNabaBuilder builder) {
    final anc = offline.response;
    final section = offline.ancSection;
    final programmes = builder.programmes;
    if (!programmes.anc) return builder.build();
    final others = RuleBasedNabaBuilder.programmeOrder
        .where((p) => p != Programme.anc && programmes.contains(p))
        .isNotEmpty;
    if (!others) return anc;

    final overrides = {
      Programme.anc: RuleBasedSection(
        actions: [for (final a in section.nextActions) a.value],
        counselling: [for (final c in section.counselling) c.value],
        followUp: [for (final f in section.followUp) f.value],
        // The template's own blocks open with a blank line.
        whatsappLines: ['', for (final l in section.familyLines) l.value],
      ),
    };
    final template = builder.build(overrides: overrides);
    // The family message is always Bangla, so the template sections for the
    // other programmes are built under the same language.
    final whatsapp = AppLocale.runAs(
      AppLanguage.bangla,
      () => builder.whatsappMessage(overrides: overrides),
    );
    final referral =
        anc.referralRecommendation ?? template.referralRecommendation;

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
      referralRecommendation: referral,
      citations: {
        ...anc.citations,
        'next_actions': _lead(section.nextActions, template.nextActions.length),
        'follow_up': _lead(section.followUp, template.followUp.length),
        'counselling': _lead(section.counselling, template.counselling.length),
        'whatsapp_summary': _whatsappCitations(section, whatsapp),
        'referral_recommendation': anc.referralRecommendation != null
            ? anc.citations['referral_recommendation'] ?? const []
            : [if (referral != null) const <String>[]],
      },
      guidelinePacks: anc.guidelinePacks,
      trimesterChecklist: anc.trimesterChecklist,
      provisional: anc.provisional,
    );
  }

  /// ANC is first in plan order, so its items lead each merged list and the
  /// rest are template items with no citation.
  List<List<String>> _lead(List<CitedItem<Object>> own, int total) => [
    for (final item in own) item.ids,
    for (var i = own.length; i < total; i++) const <String>[],
  ];

  /// One row per non-empty line: the greeting, then the ANC lines with their
  /// ids, then the template's lines.
  List<List<String>> _whatsappCitations(
    AncOfflineSection section,
    String whatsapp,
  ) {
    final greeting = AppLocale.runAs(
      AppLanguage.bangla,
      () => _lineCount(VisitFlowStrings.whatsappGreeting),
    );
    final own = [
      for (final l in section.familyLines)
        if (l.value.isNotEmpty) l.ids,
    ];
    final total = _lineCount(whatsapp);
    return [
      for (var i = 0; i < greeting; i++) const <String>[],
      ...own,
      for (var i = greeting + own.length; i < total; i++) const <String>[],
    ];
  }

  static int _lineCount(String text) =>
      text.split('\n').where((l) => l.trim().isNotEmpty).length;
}
