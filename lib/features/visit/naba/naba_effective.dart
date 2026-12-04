import '../../../core/preferences/ai_feature_toggles_notifier.dart';
import 'naba_models.dart';

/// Blends [fetched] with the purely local [local] plan per Step 3 toggle, so
/// a disabled sub-toggle substitutes local content for that specific card even
/// when the response already contains a value for it.
///
/// The offline guideline plan is itself the local content, so it is returned
/// as is. [local] is only built when a swap is needed.
NabaResponse effectiveNaba(
  NabaResponse fetched,
  AiFeatureToggles toggles,
  NabaResponse Function() local,
) {
  if (toggles.step3SummaryEnabled &&
      toggles.step3ReferralAlertEnabled &&
      toggles.step3WhatsAppEnabled) {
    return fetched;
  }
  if (fetched.modelVersion == NabaModelVersion.offlineGuideline) return fetched;
  final localPlan = local();
  return NabaResponse(
    requestId: fetched.requestId,
    modelVersion: fetched.modelVersion,
    generatedAt: fetched.generatedAt,
    rationale: fetched.rationale,
    visitSummary: toggles.step3SummaryEnabled
        ? fetched.visitSummary
        : localPlan.visitSummary,
    clinicalFindings: toggles.step3SummaryEnabled
        ? fetched.clinicalFindings
        : localPlan.clinicalFindings,
    nextActions: toggles.step3SummaryEnabled
        ? fetched.nextActions
        : localPlan.nextActions,
    dangerSigns: toggles.step3ReferralAlertEnabled
        ? fetched.dangerSigns
        : localPlan.dangerSigns,
    followUp: toggles.step3SummaryEnabled
        ? fetched.followUp
        : localPlan.followUp,
    counselling: toggles.step3SummaryEnabled
        ? fetched.counselling
        : localPlan.counselling,
    familyCounselling: toggles.step3SummaryEnabled
        ? fetched.familyCounselling
        : localPlan.familyCounselling,
    medicationAdvice: toggles.step3SummaryEnabled
        ? fetched.medicationAdvice
        : localPlan.medicationAdvice,
    whatsappSummary: toggles.step3WhatsAppEnabled
        ? fetched.whatsappSummary
        : localPlan.whatsappSummary,
    doctorHandover: toggles.step3SummaryEnabled
        ? fetched.doctorHandover
        : localPlan.doctorHandover,
    referralRecommendation: toggles.step3ReferralAlertEnabled
        ? fetched.referralRecommendation
        : localPlan.referralRecommendation,
    contextTruncated: fetched.contextTruncated,
    // Guideline pictures illustrate the AI summary; with that card replaced
    // by local content, AI-cited pictures would no longer match it.
    citations: toggles.step3SummaryEnabled ? fetched.citations : const {},
    visuals: toggles.step3SummaryEnabled ? fetched.visuals : const {},
    guidelinePacks: fetched.guidelinePacks,
    // The checklist belongs to the AI summary, like its citations.
    trimesterChecklist: toggles.step3SummaryEnabled
        ? fetched.trimesterChecklist
        : null,
    provisional: fetched.provisional,
  );
}
