import '../../../../core/models/programme.dart';
import '../../forms/visit_summary_details.dart';
import '../../immunisation/epi_visit_summary.dart';
import '../naba_models.dart';

/// Everything the rule-based NABA template reads about the visit. A plain
/// value, so the template can be built without a widget.
class RuleBasedNabaInput {
  const RuleBasedNabaInput({
    required this.visitId,
    required this.confirmedProgrammes,
    required this.primaryProgramme,
    required this.submittedAssessmentTypes,
    required this.referralRecommended,
    required this.referralReason,
    this.gestationalWeeks,
    this.vitals,
    this.labs = const [],
    this.epiVisitSummary,
  });

  final String visitId;
  final Set<Programme> confirmedProgrammes;
  final Programme primaryProgramme;
  final List<String> submittedAssessmentTypes;

  /// Resolved gestational weeks (see `resolveNabaGestationalWeeks`).
  final int? gestationalWeeks;
  final NabaVitalSnapshot? vitals;
  final List<NabaLabResult> labs;
  final EpiVisitSummary? epiVisitSummary;
  final bool referralRecommended;

  /// The offline referral card copy, used when [referralRecommended].
  final String referralReason;
}

/// Which programmes' template sections apply to a visit.
class ProgrammeSet {
  const ProgrammeSet({
    required this.anc,
    required this.ncd,
    required this.pnc,
    required this.imci,
    required this.tb,
    required this.epi,
  });

  /// The plan's programmes. ANC is excluded when the visit is a
  /// pregnancy-outcome-only visit or carries a PNC-mother assessment, and a
  /// PNC-mother assessment counts as PNC.
  factory ProgrammeSet.forPlan(RuleBasedNabaInput input) {
    final types = input.submittedAssessmentTypes;
    final poOnly = VisitSummaryDetails.isPregnancyOutcomeOnlyVisit(
      assessmentTypes: types,
    );
    final pncMother = VisitSummaryDetails.includesPncMotherAssessment(
      assessmentTypes: types,
    );
    final progs = input.confirmedProgrammes;
    return ProgrammeSet(
      anc: progs.contains(Programme.anc) && !poOnly && !pncMother,
      ncd: progs.contains(Programme.ncd),
      pnc: progs.contains(Programme.pnc) || pncMother,
      imci: progs.contains(Programme.imci),
      tb: progs.contains(Programme.tb),
      epi: _hasEpi(input),
    );
  }

  /// The programmes exactly as confirmed, without the pregnancy-outcome
  /// rule: what the family WhatsApp message has always been built from.
  factory ProgrammeSet.confirmed(RuleBasedNabaInput input) {
    final progs = input.confirmedProgrammes;
    return ProgrammeSet(
      anc: progs.contains(Programme.anc),
      ncd: progs.contains(Programme.ncd),
      pnc: progs.contains(Programme.pnc),
      imci: progs.contains(Programme.imci),
      tb: progs.contains(Programme.tb),
      epi: _hasEpi(input),
    );
  }

  // confirmedProgrammes is deliberately emptied for a vaccination-only tap
  // (so the auto-activated IMCI pathway does not trigger the child health
  // form), so Programme.epi never lands in that set for exactly the visit
  // type this must recognise. primaryProgramme is already Programme.epi for
  // that case, so check both.
  static bool _hasEpi(RuleBasedNabaInput input) =>
      input.confirmedProgrammes.contains(Programme.epi) ||
      input.primaryProgramme == Programme.epi;

  final bool anc;
  final bool ncd;
  final bool pnc;
  final bool imci;
  final bool tb;
  final bool epi;

  bool get isEmpty => !anc && !ncd && !pnc && !imci && !tb && !epi;

  bool contains(Programme p) => switch (p) {
    Programme.anc => anc,
    Programme.ncd => ncd,
    Programme.pnc => pnc,
    Programme.imci => imci,
    Programme.tb => tb,
    Programme.epi => epi,
    _ => false,
  };
}

/// One programme's share of the template plan.
class RuleBasedSection {
  const RuleBasedSection({
    this.actions = const [],
    this.counselling = const [],
    this.followUp = const [],
    this.whatsappLines = const [],
  });

  static const empty = RuleBasedSection();

  final List<NabaNextAction> actions;
  final List<String> counselling;
  final List<NabaFollowUpItem> followUp;

  /// The programme's block of the family message, one entry per line (an
  /// empty string is a blank line). Empty when the programme adds none.
  final List<String> whatsappLines;
}
