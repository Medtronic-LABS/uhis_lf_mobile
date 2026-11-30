import '../../../../core/clinical/guidelines/guideline_engine.dart';
import '../../../../core/clinical/guidelines/guideline_models.dart';
import '../../../../core/clinical/guidelines/measurements_line.dart';
import '../../../../core/constants/app_strings.dart';
import '../../../../core/i18n/app_locale.dart';
import '../naba_models.dart';
import 'anc_pointer_selector.dart';
import 'anc_visit_summary.dart';
import 'offline_measurements.dart';
import 'programme_pointer_selector.dart';

/// Builds the offline ANC [NabaResponse] (spec §9) from a [PointerSelection].
/// Guideline text comes from the pack only; the rest is existing app copy.
class AncOfflineNabaComposer {
  AncOfflineNabaComposer({DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  static const _programme = 'ANC';

  /// `anc.md` sections whose findings may go to the family on WhatsApp:
  /// supplements and rest (5), nutrition (6), danger signs (7) and birth
  /// preparedness (8). Risk assessment (3) and examination (4) stay in the
  /// SK's lists only. The trimester checklist is always sent. A clinical lead
  /// may widen this (spec Open decision 15).
  static const _familyFacingSections = ['ANC-5', 'ANC-6', 'ANC-7', 'ANC-8'];

  static bool _familyFacing(String id) =>
      _familyFacingSections.any((section) => id.startsWith('$section.'));

  /// [visitPack] is the pack the visit was grounded in (scope and stage
  /// applied); [pack] is the whole stored pack.
  NabaResponse compose(
    NabaRequest req, {
    required GuidelinePack pack,
    required GuidelinePack visitPack,
    required PointerSelection selection,
  }) {
    final bangla = req.appLanguage == 'bn';
    GuidelinePointer pointer(String id) => pack.byId(id)!;
    String text(String id) => GuidelineEngine.pointerText(pointer(id), bangla);
    String line(String id) =>
        GuidelineEngine.checklistLine(pointer(id), bangla);

    final counselling = [for (final id in selection.counselling) line(id)];
    final dangerSigns = [for (final id in selection.dangerSigns) text(id)];
    final nextActions = _nextActions(selection, text, req.gestationalWeeks);
    final followUp = [
      NabaFollowUpItem(
        activity: VisitFlowStrings.ancFollowUpActivity,
        timeline: VisitFlowStrings.followUpTimelineFourWeeks,
        programme: _programme,
      ),
    ];
    final whatsapp = _whatsapp(req, pack, selection);
    final referral = _referral(req, selection);

    final citations = <String, List<List<String>>>{
      'visit_summary': [const []],
      'next_actions': [for (final a in nextActions) a.$2],
      'danger_signs': [
        for (final id in selection.dangerSigns) [id],
      ],
      'follow_up': [for (final _ in followUp) const <String>[]],
      'counselling': [
        for (final id in selection.counselling) [id],
      ],
      'whatsapp_summary': [for (final l in whatsapp.lines) l.ids],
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
        confidence: 0.7,
        humanReviewRequired: true,
      ),
      visitSummary: NabaVisitSummary(
        title: VisitFlowStrings.summaryTitleAnc,
        summary: ancVitalsSummary(req.currentVitals, req.labResults),
      ),
      nextActions: [for (final a in nextActions) a.$1],
      dangerSigns: dangerSigns,
      followUp: followUp,
      counselling: counselling,
      whatsappSummary: whatsapp.text,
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

  /// Today's ANC action copy plus the selector's pointer-backed actions, in
  /// urgency order, each with the ids that cite it.
  List<(NabaNextAction, List<String>)> _nextActions(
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
      if (weeks != null && weeks >= 36)
        (VisitFlowStrings.ancActionNearTerm, 'Now', const <String>[]),
      (VisitFlowStrings.ancAction1, 'Today', const <String>[]),
      (VisitFlowStrings.ancAction2, 'Today', const <String>[]),
      (VisitFlowStrings.ancAction3, 'Today', const <String>[]),
      (VisitFlowStrings.ancAction4, 'This week', const <String>[]),
    ];
    final ordered = [
      for (final r in rank.values) ...items.where((i) => rank[i.$2] == r),
    ];
    return [
      for (var i = 0; i < ordered.length; i++)
        (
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

  /// The family message: always Bangla, whatever the app language is.
  ({String text, List<_Line> lines}) _whatsapp(
    NabaRequest req,
    GuidelinePack pack,
    PointerSelection selection,
  ) {
    return AppLocale.runAs(AppLanguage.bangla, () {
      final lines = <_Line>[];
      final buffer = StringBuffer();
      void blank() {
        if (buffer.isNotEmpty) buffer.writeln();
      }

      void add(String text, [List<String> ids = const []]) {
        // One cited unit per non-empty line, as the server aligns them.
        for (final part in text.split('\n')) {
          if (part.trim().isEmpty) continue;
          buffer.writeln(part.trim());
          lines.add(_Line(part.trim(), ids));
        }
      }

      String pointerLine(String id) =>
          GuidelineEngine.checklistLine(pack.byId(id)!, true);

      add(VisitFlowStrings.whatsappGreeting);
      blank();
      add(VisitFlowStrings.whatsappAncHeader);
      final weeks = req.gestationalWeeks;
      if (weeks != null) add(VisitFlowStrings.whatsappAncGestationalAge(weeks));
      final measured = offlineMeasurements(req);
      final measurements = buildMeasurementsLine(
        measured.vitals,
        measured.labs,
      );
      if (measurements != null) add(measurements);

      final checklist = selection.checklist.toSet();
      final findings = [
        for (final id in selection.counselling)
          if (!checklist.contains(id)) id,
      ];
      final ordered = [
        ...selection.checklist,
        for (final id in [...findings, ...selection.dangerSigns])
          if (_familyFacing(id)) id,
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
      if (req.isReferred) {
        blank();
        add(VisitFlowStrings.whatsappReferralWarning);
      }
      blank();
      add(VisitFlowStrings.whatsappClosing);
      return (text: buffer.toString().trim(), lines: lines);
    });
  }
}

class _Line {
  const _Line(this.text, this.ids);
  final String text;
  final List<String> ids;
}
