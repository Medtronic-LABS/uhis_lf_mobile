import '../../../../core/clinical/guidelines/guideline_engine.dart';
import '../../../../core/clinical/guidelines/guideline_models.dart';
import '../../../../core/clinical/guidelines/measurements_line.dart';
import '../../../../core/constants/app_strings.dart';
import '../../../../core/i18n/app_locale.dart';
import '../anc_visit_summary.dart';
import '../cited_item.dart';
import '../family_message_frame.dart';
import '../naba_models.dart';
import 'anc_offline_contract.dart';
import 'anc_offline_section.dart';
import 'anc_pointer_selector.dart';
import 'danger_sign_labels.dart';
import 'offline_measurements.dart';
import 'offline_naba_result.dart';
import 'programme_pointer_selector.dart';

/// Builds the offline ANC [NabaResponse] (spec §9) from a [PointerSelection].
/// Guideline text comes from the pack only; the rest is existing app copy.
class AncOfflineNabaComposer {
  AncOfflineNabaComposer({DateTime Function()? now, this.dangerSignLabels})
    : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// Where the label of a ticked sign with no pointer comes from; without
  /// it those signs add no line.
  final DangerSignLabels? dangerSignLabels;

  static const _programme = 'ANC';

  /// The ANC part of the plan as data: next actions, counselling, follow-up
  /// and the family-message lines, each with the guideline ids that cite it.
  /// No greeting, referral warning or closing: [compose] frames it for an
  /// ANC-only visit and the mixed-plan merger frames it with the template's.
  AncOfflineSection _buildSection(
    NabaRequest req, {
    required GuidelinePack pack,
    required PointerSelection selection,
  }) {
    final bangla = req.appLanguage == 'bn';
    String text(String id) =>
        GuidelineEngine.pointerText(pack.byId(id)!, bangla);
    return AncOfflineSection(
      nextActions: _nextActions(selection, text, req.gestationalWeeks),
      counselling: [
        for (final id in selection.counselling)
          CitedItem(GuidelineEngine.checklistLine(pack.byId(id)!, bangla), [
            id,
          ]),
      ],
      followUp: [CitedItem(ancBaselineFollowUp(), const [])],
      familyLines: _familyLines(req, pack, selection),
    );
  }

  /// The offline ANC plan for [req]: the framed [NabaResponse] and the
  /// [AncOfflineSection] it was built from. [visitPack] is the pack the visit
  /// was grounded in (scope and stage applied); [pack] is the whole stored
  /// pack.
  OfflineNabaResult compose(
    NabaRequest req, {
    required GuidelinePack pack,
    required GuidelinePack visitPack,
    required PointerSelection selection,
  }) {
    final section = _buildSection(req, pack: pack, selection: selection);
    return OfflineNabaResult(
      _response(
        req,
        pack: pack,
        visitPack: visitPack,
        selection: selection,
        section: section,
      ),
      section,
    );
  }

  NabaResponse _response(
    NabaRequest req, {
    required GuidelinePack pack,
    required GuidelinePack visitPack,
    required PointerSelection selection,
    required AncOfflineSection section,
  }) {
    final bangla = req.appLanguage == 'bn';
    String text(String id) =>
        GuidelineEngine.pointerText(pack.byId(id)!, bangla);

    // The ticked signs the pack has no pointer for lead, as their own
    // (uncited) labels, then the cited pointer lines.
    final ownSigns = _ownSignLabels(selection, bangla);
    final dangerSigns = [
      ...ownSigns,
      for (final id in selection.dangerSigns) text(id),
    ];
    final whatsapp = AppLocale.runAs(
      AppLanguage.bangla,
      () => familyMessageFrame(section.familyLines, referred: req.isReferred),
    );
    final referral = _referral(req, selection);

    final citations = <String, List<List<String>>>{
      'visit_summary': [const []],
      'next_actions': [for (final a in section.nextActions) a.ids],
      'danger_signs': [
        for (final _ in ownSigns) const <String>[],
        for (final id in selection.dangerSigns) [id],
      ],
      'follow_up': [for (final f in section.followUp) f.ids],
      'counselling': [for (final c in section.counselling) c.ids],
      'whatsapp_summary': familyMessageCitations(whatsapp),
      'referral_recommendation': [
        if (referral != null)
          [
            if (selection.referralGuidelineId != null)
              selection.referralGuidelineId!,
          ],
      ],
    };
    final cited = <String>{
      for (final rows in citations.values)
        for (final row in rows) ...row,
    };
    final order = {
      for (var i = 0; i < pack.pointers.length; i++) pack.pointers[i].id: i,
    };
    final guidelineIds = cited.toList()
      ..sort((a, b) => order[a]!.compareTo(order[b]!));

    final weeks = req.gestationalWeeks;
    final trimester = trimesterOf(weeks);
    return NabaResponse(
      requestId: req.requestId,
      modelVersion: NabaModelVersion.offlineGuideline,
      generatedAt: _now().toIso8601String(),
      rationale: NabaRationale(
        guidelineIds: guidelineIds,
        sourceObservations: const [],
        modelVersion: NabaModelVersion.offlineGuideline,
        // Required by the model; nothing reads it for an offline plan, which
        // is always flagged for human review.
        confidence: 0.7,
        humanReviewRequired: true,
      ),
      visitSummary: NabaVisitSummary(
        title: VisitFlowStrings.summaryTitleAnc,
        summary: ancVitalsSummary(req.currentVitals, req.labResults),
      ),
      nextActions: [for (final a in section.nextActions) a.value],
      dangerSigns: dangerSigns,
      followUp: [for (final f in section.followUp) f.value],
      counselling: [for (final c in section.counselling) c.value],
      whatsappSummary: familyMessageText(whatsapp),
      referralRecommendation: referral,
      citations: citations,
      guidelinePacks: [
        for (final s in GuidelineEngine.packSummary([visitPack]))
          NabaGuidelinePackRef(
            programme: s['programme']! as String,
            packVersion: s['packVersion']! as String,
            pointerCount: s['pointerCount']! as int,
            fullPointerCount: s['fullPointerCount']! as int,
            packHash: s['packHash'] as String?,
            fetchedAt: visitPack.fetchedAt,
          ),
      ],
      trimesterChecklist:
          weeks != null && trimester != null && selection.checklist.isNotEmpty
          ? NabaTrimesterChecklist(
              gestationalWeeks: weeks,
              trimester: trimester,
              pointerIds: selection.checklist,
            )
          : null,
      provisional: true,
    );
  }

  /// The app's own label for each ticked sign with no pointer, in [bangla] or
  /// English; a sign the app has no label for is left out.
  List<String> _ownSignLabels(PointerSelection selection, bool bangla) {
    final labels = dangerSignLabels;
    if (labels == null) return const [];
    return [
      for (final option in selection.unmatchedDangerSigns)
        ?labels.labelFor(option, bangla: bangla),
    ];
  }

  /// Today's ANC action copy plus the selector's pointer-backed actions, in
  /// urgency order, each with the ids that cite it.
  List<CitedItem<NabaNextAction>> _nextActions(
    PointerSelection selection,
    String Function(String id) text,
    int? weeks,
  ) {
    const rank = {'Now': 0, 'Today': 1, 'This week': 2};
    final items = <(String action, String urgency, List<String> ids)>[
      for (final a in selection.actions)
        if (a.pointerIds.isEmpty)
          (_triggerLabel(a.trigger), _urgency(a.urgency), const <String>[])
        else
          for (final id in a.pointerIds) (text(id), _urgency(a.urgency), [id]),
      for (final a in ancBaselineActions(weeks))
        (a.action, a.urgency, const <String>[]),
    ];
    final ordered = [
      for (final r in rank.values) ...items.where((i) => rank[i.$2] == r),
    ];
    return [
      for (var i = 0; i < ordered.length; i++)
        CitedItem(
          NabaNextAction(
            priority: i + 1,
            action: ordered[i].$1,
            urgency: ordered[i].$2,
            programme: _programme,
          ),
          ordered[i].$3,
        ),
    ];
  }

  static String _urgency(ActionUrgency u) => switch (u) {
    ActionUrgency.now => 'Now',
    ActionUrgency.today => 'Today',
    ActionUrgency.thisWeek => 'This week',
  };

  /// Label for an action the pack does not cover for this visit. Reuses the
  /// referral-reason copy the app already translates.
  static String _triggerLabel(String trigger) => switch (trigger) {
    AncActionTriggers.dangerSigns => VisitFlowStrings.reasonDangerSignsPresent,
    AncActionTriggers.highBloodPressure =>
      VisitFlowStrings.reasonHighBloodPressure,
    AncActionTriggers.anaemia => VisitFlowStrings.reasonLowHaemoglobin,
    AncActionTriggers.highRisk => VisitFlowStrings.reasonHighRiskPregnantWoman,
    _ => VisitFlowStrings.reasonGapsInAntenatalCare,
  };

  /// Step 2's verdict, unchanged, plus the guideline that supports it.
  NabaReferralRecommendation? _referral(
    NabaRequest req,
    PointerSelection selection,
  ) {
    if (!req.isReferred) return null;
    final given = req.referralReason?.trim();
    final reason = (given != null && given.isNotEmpty)
        ? given
        : req.referredReasons.isNotEmpty
        ? req.referredReasons.join('\n')
        : VisitFlowStrings.referralRecommendedFallback;
    return NabaReferralRecommendation(
      required_: true,
      destination: VisitFlowStrings.referralDestinationUpazilaHealthComplex,
      urgency: 'Today',
      reason: reason,
      guidelineId: selection.referralGuidelineId,
    );
  }

  /// The ANC block of the family message, always Bangla, one cited line per
  /// entry; an empty value is a blank separator line. Opens with a blank line
  /// like every programme block.
  List<CitedItem<String>> _familyLines(
    NabaRequest req,
    GuidelinePack pack,
    PointerSelection selection,
  ) {
    return AppLocale.runAs(AppLanguage.bangla, () {
      final lines = <CitedItem<String>>[];
      void blank() => lines.add(const CitedItem('', []));
      blank();
      void add(String text, [List<String> ids = const []]) {
        // One cited unit per non-empty line, as the server aligns them.
        for (final part in text.split('\n')) {
          if (part.trim().isEmpty) continue;
          lines.add(CitedItem(part.trim(), ids));
        }
      }

      String pointerLine(String id) =>
          GuidelineEngine.checklistLine(pack.byId(id)!, true);

      add(VisitFlowStrings.whatsappAncHeader);
      final weeks = req.gestationalWeeks;
      if (weeks != null) add(VisitFlowStrings.whatsappAncGestationalAge(weeks));
      final measured = offlineMeasurements(req);
      final measurements = buildMeasurementsLine(
        measured.vitals,
        measured.labs,
      );
      if (measurements != null) add(measurements);

      // The trimester checklist reaches the family only from the sections
      // [AncOfflineContract.checklistSections] allows; the SK's counselling
      // list keeps every checklist line.
      final familyChecklist = [
        for (final id in selection.checklist)
          if (AncOfflineContract.isChecklistFamilyFacing(pack.byId(id)!)) id,
      ];
      final checklist = selection.checklist.toSet();
      final findings = [
        for (final id in selection.counselling)
          if (!checklist.contains(id)) id,
      ];
      final ordered = [
        ...familyChecklist,
        for (final id in [...findings, ...selection.dangerSigns])
          if (AncOfflineContract.isFamilyFacing(pack.byId(id)!)) id,
      ];
      final seen = <String>{};
      final unique = [
        for (final id in ordered)
          if (seen.add(id)) id,
      ];
      if (unique.isNotEmpty) {
        blank();
        for (final id in unique) {
          add(pointerLine(id), [id]);
        }
      }
      blank();
      add(VisitFlowStrings.whatsappAncNextVisit);
      return lines;
    });
  }
}
