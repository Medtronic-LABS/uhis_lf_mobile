import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/visit/naba/rule_based/rule_based_naba_builder.dart';
import 'package:uhis_next/features/visit/naba/rule_based/rule_based_naba_input.dart';

/// An ANC-only template builder for plan-source tests that do not care about
/// the template's content.
RuleBasedNabaBuilder ancRuleBasedBuilder() => RuleBasedNabaBuilder(
  const RuleBasedNabaInput(
    visitId: 'v',
    confirmedProgrammes: {Programme.anc},
    primaryProgramme: Programme.pw,
    submittedAssessmentTypes: [],
    referralRecommended: false,
    referralReason: '',
  ),
);
