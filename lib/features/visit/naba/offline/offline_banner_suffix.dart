import '../../../../core/constants/app_strings.dart';
import '../naba_models.dart';

/// Text appended to the existing offline banner for the offline guideline
/// plan: the pack version it was composed from (`' · 2026.2'`). Null for the
/// legacy fallback and for online responses.
String? offlineBannerSuffix(NabaResponse naba) {
  if (naba.modelVersion != NabaModelVersion.offlineGuideline) return null;
  if (naba.guidelinePacks.isEmpty) return null;
  return ComposerStrings.offlineBannerPackSuffix(
    naba.guidelinePacks.first.packVersion,
  );
}
