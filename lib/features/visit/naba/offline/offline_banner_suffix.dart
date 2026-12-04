import '../../../../core/constants/app_strings.dart';
import '../../../../core/i18n/app_date_format.dart';
import '../naba_models.dart';

/// Text appended to the existing offline banner for the offline guideline
/// plan: the pack version it was composed from and the date it was
/// downloaded (`' · 2026.2 · 01-12-2026'`). Null for the legacy fallback and
/// for online responses.
String? offlineBannerSuffix(NabaResponse naba) {
  if (naba.modelVersion != NabaModelVersion.offlineGuideline) return null;
  if (naba.guidelinePacks.isEmpty) return null;
  final pack = naba.guidelinePacks.first;
  final downloaded = pack.fetchedAt;
  return ComposerStrings.offlineBannerPackSuffix(
    pack.packVersion,
    downloaded == null
        ? null
        : AppDateFormat.dayMonthYearNumericFmt.format(downloaded),
  );
}
