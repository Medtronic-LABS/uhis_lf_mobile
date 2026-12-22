import 'package:flutter/foundation.dart';

import '../../../core/models/programme.dart';
import '../triage/patient_context_builder.dart';
import 'pathway_rules_v1.dart';

/// Source of the pathway activation.
enum PathwayTrigger {
  /// Activated by rule-based engine (WHO-derived, deterministic).
  rule,

  /// Activated by AI suggestion (server-side, confidence < 1.0).
  ai,

  /// Manually added by the SK.
  manual,
}

/// An activated pathway for the assessment.
class ActivatedPathway {
  const ActivatedPathway({
    required this.programme,
    required this.priority,
    required this.confidence,
    required this.trigger,
    required this.rationaleKey,
    this.triggerSymptoms = const {},
    this.triggerConditions = const {},
    this.triggerFlags = const {},
  });

  /// The programme to assess.
  final Programme programme;

  /// Priority order (lower = higher priority, acute before scheduled).
  final int priority;

  /// Confidence score (1.0 for rules, < 1.0 for AI).
  final double confidence;

  /// What triggered this pathway activation.
  final PathwayTrigger trigger;

  /// Localization key for explaining why this pathway was activated.
  final String rationaleKey;

  /// Symptom codes that triggered this pathway (for explainability).
  final Set<String> triggerSymptoms;

  /// Condition codes from history that triggered this pathway.
  final Set<String> triggerConditions;

  /// Open flags that triggered this pathway.
  final Set<String> triggerFlags;

  /// Whether this is a rule-based activation (not AI or manual).
  bool get isRuleBased => trigger == PathwayTrigger.rule;

  /// Whether this is a scheduled pathway (EPI, FP, etc.) vs acute.
  bool get isScheduled => priority >= 100;

  @override
  bool operator ==(Object other) =>
      other is ActivatedPathway &&
      other.programme == programme &&
      other.priority == priority;

  @override
  int get hashCode => Object.hash(programme, priority);

  @override
  String toString() =>
      'ActivatedPathway(${programme.name}, priority=$priority, '
      'confidence=$confidence, trigger=${trigger.name})';
}

/// Pathway activation engine — pure function.
///
/// Evaluates symptoms and patient context against WHO-derived rules
/// to determine which programmes should be assessed.
///
/// This is a pure function with no I/O or clock access for testability.
/// Pass [now] explicitly for date-based calculations.
class PathwayEngine {
  PathwayEngine._();

  /// Activate pathways based on symptoms and patient context.
  ///
  /// Returns a list of [ActivatedPathway] sorted by priority
  /// (lower number = higher priority, assessed first).
  ///
  /// Pure function: pass [now] for date-based calculations.
  static List<ActivatedPathway> activate(
    Set<String> symptoms,
    PatientContext ctx, {
    DateTime? now,
  }) {
    debugPrint('[PathwayEngine] activate() called with ${symptoms.length} symptoms: $symptoms');
    debugPrint('[PathwayEngine] Patient context: age=${ctx.ageMonths}mo, pregnant=${ctx.isPregnant}, '
        'htn=${ctx.hasKnownHypertension}, dm=${ctx.hasKnownDiabetes}, tb=${ctx.hasPriorTb}');

    final activated = <ActivatedPathway>[];
    final now_ = now ?? DateTime.now();

    // Evaluate each rule
    for (final rule in PathwayRulesV1.all) {
      final result = _evaluateRule(rule, symptoms, ctx, now_);
      if (result != null) {
        activated.add(result);
      }
    }

    // Add EPI pathway if immunizations are overdue (scheduled pathway)
    if (ctx.isEpiDue && ctx.isYoungChild) {
      activated.add(ActivatedPathway(
        programme: Programme.imci, // EPI uses IMCI programme type
        priority: 100, // Scheduled pathways have priority >= 100
        confidence: 1.0,
        trigger: PathwayTrigger.rule,
        rationaleKey: 'pathwayEpiRationale',
        triggerFlags: {'EPI_DUE'},
      ));
    }

    // Check for elevated BP triggering NCD. This synthetic pathway bypasses
    // PathwayRule's DemographicGate entirely, so it needs its own explicit
    // age check — otherwise a toddler with a mis-cuffed/artifactual BP
    // reading would activate NCD through here even with the rule table gated.
    if (!activated.any((a) => a.programme == Programme.ncd) &&
        ctx.hasElevatedBp &&
        ctx.ageMonths >= PathwayThresholds.adultMinAgeMonths) {
      activated.add(ActivatedPathway(
        programme: Programme.ncd,
        priority: 40,
        confidence: 1.0,
        trigger: PathwayTrigger.rule,
        rationaleKey: 'pathwayNcdHtnRationale',
        triggerConditions: {'ELEVATED_BP'},
      ));
    }

    // Paused programmes (LEAP-308) leave before suppression: a cataract
    // match must not suppress Eye Care and then be dropped later, leaving
    // the patient with no eye service. Its findings become Eye Care.
    _redirectPaused(activated);

    // Apply suppression rules (neonate suppresses ICCM)
    final suppressed = <ActivatedPathway>[];
    for (final pathway in activated) {
      // Find the rule that activated this pathway. Synthetic pathways added
      // outside the rule table (the EPI-due and elevated-BP NCD pathways
      // above) have no matching entry — skip suppression entirely for those
      // rather than falling back to an unrelated rule's suppression config.
      PathwayRule? rule;
      for (final r in PathwayRulesV1.all) {
        if (r.programme == pathway.programme && r.priority == pathway.priority) {
          rule = r;
          break;
        }
      }

      if (rule?.suppressedBy != null) {
        // Check if the suppressing programme is also activated
        if (activated.any((a) => a.programme == rule!.suppressedBy)) {
          suppressed.add(pathway);
        }
      }
    }
    activated.removeWhere((a) => suppressed.contains(a));

    // Special case: neonate (age < 2 months) suppresses ICCM
    if (ctx.isNeonate) {
      // Remove all ICCM pathways with priority > 1 (keep neonate)
      activated.removeWhere(
          (a) => a.programme == Programme.imci && a.priority > 1);
    }

    // Deduplicate by programme (keep lowest priority = highest urgency)
    final deduped = <Programme, ActivatedPathway>{};
    for (final pathway in activated) {
      final existing = deduped[pathway.programme];
      if (existing == null || pathway.priority < existing.priority) {
        deduped[pathway.programme] = pathway;
      }
    }

    // Sort by priority (ascending = higher priority first)
    final result = deduped.values.toList()
      ..sort((a, b) => a.priority.compareTo(b.priority));

    debugPrint('[PathwayEngine] Activated ${result.length} pathways: '
        '${result.map((p) => '${p.programme.name}(pri=${p.priority})').join(', ')}');
    for (final pathway in result) {
      debugPrint('[PathwayEngine]   → ${pathway.programme.name}: '
          'symptoms=${pathway.triggerSymptoms}, '
          'conditions=${pathway.triggerConditions}, '
          'flags=${pathway.triggerFlags}');
    }

    return result;
  }

  /// Replaces each paused activation with one for its fallback programme,
  /// or drops it when there is none. The replacement takes the fallback
  /// rule's priority and rationale (the SK sees "Eye Care" reasons, not
  /// cataract ones) and keeps what triggered it. When the fallback is
  /// already active, the triggers are merged into that entry instead.
  static void _redirectPaused(List<ActivatedPathway> activated) {
    for (var i = activated.length - 1; i >= 0; i--) {
      final a = activated[i];
      if (!a.programme.isPaused) continue;
      final fallback = Programme.kPausedFallback[a.programme];
      final rule = fallback == null || fallback.isPaused
          ? null
          : PathwayRulesV1.all
              .where((r) => r.programme == fallback)
              .firstOrNull;
      if (rule == null) {
        activated.removeAt(i);
        continue;
      }
      // The fallback may already be active in its own right (e.g. both
      // Cataract and Eye Care signs): merge the reasons into that entry
      // rather than keep two at one priority and lose one's triggers in
      // the dedupe.
      final j = activated.indexWhere((o) => o.programme == rule.programme);
      if (j >= 0) {
        final o = activated[j];
        activated[j] = ActivatedPathway(
          programme: o.programme,
          priority: o.priority,
          confidence: o.confidence > a.confidence ? o.confidence : a.confidence,
          trigger: o.trigger,
          rationaleKey: o.rationaleKey,
          triggerSymptoms: {...o.triggerSymptoms, ...a.triggerSymptoms},
          triggerConditions: {...o.triggerConditions, ...a.triggerConditions},
          triggerFlags: {...o.triggerFlags, ...a.triggerFlags},
        );
        activated.removeAt(i);
        continue;
      }
      activated[i] = ActivatedPathway(
        programme: rule.programme,
        priority: rule.priority,
        confidence: a.confidence,
        trigger: a.trigger,
        rationaleKey: rule.rationaleKey,
        triggerSymptoms: a.triggerSymptoms,
        triggerConditions: a.triggerConditions,
        triggerFlags: a.triggerFlags,
      );
    }
  }

  static ActivatedPathway? _evaluateRule(
    PathwayRule rule,
    Set<String> symptoms,
    PatientContext ctx,
    DateTime now,
  ) {
    // Check demographic gate
    if (!rule.gate.evaluate(ctx)) return null;

    final triggerSymptoms = <String>{};
    final triggerConditions = <String>{};
    final triggerFlags = <String>{};
    var triggered = false;

    // Check anyOf symptoms (OR logic)
    if (rule.anyOf.isNotEmpty) {
      for (final symptom in symptoms) {
        if (rule.anyOf.contains(symptom)) {
          triggerSymptoms.add(symptom);
          triggered = true;
        }
      }
    }

    // Check combinations (all-of within set, OR across sets)
    for (final combo in rule.combinations) {
      if (combo.every((s) => symptoms.contains(s))) {
        triggerSymptoms.addAll(combo);
        triggered = true;
        break; // One combo match is enough
      }
    }

    // Check history triggers
    if (rule.historyTriggers.isNotEmpty) {
      // Check known conditions
      for (final condition in ctx.knownConditions) {
        if (rule.historyTriggers.contains(condition)) {
          triggerConditions.add(condition);
          triggered = true;
        }
      }

      // Check open flags
      for (final flag in ctx.openFlags) {
        if (rule.historyTriggers.contains(flag)) {
          triggerFlags.add(flag);
          triggered = true;
        }
      }

      // Check active programmes
      for (final prog in ctx.activeProgrammes) {
        if (rule.historyTriggers.contains(prog.wireTag)) {
          triggerConditions.add(prog.wireTag);
          triggered = true;
        }
      }
    }

    // Special case: ANC requires eligible pregnancy (LMP ≥ 6 weeks) from
    // context — mirrors Android getANCPNCStatus(), not bare isPregnant.
    if (rule.programme == Programme.anc) {
      if (ctx.isAncEligible) {
        triggered = true;
        triggerConditions.add('PREGNANCY');
      }
    }

    // Special case: PNC requires postpartum from context
    if (rule.programme == Programme.pnc) {
      if (ctx.isPostpartum) {
        triggered = true;
        triggerConditions.add('POSTPARTUM');
      }
    }

    if (!triggered) return null;

    // Android never surfaces ANC before the 6-week LMP threshold.
    if (rule.programme == Programme.anc && !ctx.isAncEligible) {
      return null;
    }

    return ActivatedPathway(
      programme: rule.programme,
      priority: rule.priority,
      confidence: 1.0, // Rules have 100% confidence
      trigger: PathwayTrigger.rule,
      rationaleKey: rule.rationaleKey,
      triggerSymptoms: triggerSymptoms,
      triggerConditions: triggerConditions,
      triggerFlags: triggerFlags,
    );
  }

  /// Add a manually selected pathway to the list.
  static List<ActivatedPathway> addManual(
    List<ActivatedPathway> existing,
    Programme programme,
  ) {
    // Check if already in the list
    if (existing.any((a) => a.programme == programme)) {
      return existing;
    }

    final manual = ActivatedPathway(
      programme: programme,
      priority: 90, // Manual additions go before scheduled but after acute
      confidence: 1.0,
      trigger: PathwayTrigger.manual,
      rationaleKey: 'pathwayManualRationale',
    );

    final result = [...existing, manual];
    result.sort((a, b) => a.priority.compareTo(b.priority));
    return result;
  }

  /// Remove a pathway from the list.
  ///
  /// Returns the removed pathway (for skip tracking) or null if not found.
  static (List<ActivatedPathway>, ActivatedPathway?) remove(
    List<ActivatedPathway> existing,
    Programme programme,
  ) {
    final index = existing.indexWhere((a) => a.programme == programme);
    if (index < 0) {
      return (existing, null);
    }

    final removed = existing[index];
    final result = List<ActivatedPathway>.from(existing)..removeAt(index);
    return (result, removed);
  }
}
