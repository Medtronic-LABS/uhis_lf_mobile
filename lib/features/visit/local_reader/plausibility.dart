/// Sanity checks on a model read, so a person only has to look at the cells most likely to be wrong.
///
/// A cell is flagged for review when its confidence is below the cutoff OR the value cannot be right for the field.
/// Per-field rules (kind, range, valid marks, cutoff) no longer live here: they come from the card pack in use
/// (`CardPack.check`, card_pack.dart). What stays here is the result type and the date rule shared with the EPI reader.
class CellCheck {
  /// null = looks fine.
  final String? reason;
  const CellCheck.ok() : reason = null;
  const CellCheck.review(String this.reason);
  bool get needsReview => reason != null;
}

/// Confidence below this sends an EPI date to a person (ANC cutoffs come from the pack's fields.json).
const double kMinConfidence = 0.7;

final RegExp _date = RegExp(r'^(\d{1,2})[./](\d{1,2})[./](\d{2,4})$');

/// D/M/YY (or D.M.YY) with a real day and month.
CellCheck checkDate(String text) {
  final m = _date.firstMatch(text.replaceAll(' ', ''));
  if (m == null) return CellCheck.review('date should look like D/M/YY, got "$text"');
  final d = int.parse(m.group(1)!), mo = int.parse(m.group(2)!);
  if (mo < 1 || mo > 12) return CellCheck.review('month $mo is not 1-12');
  if (d < 1 || d > 31) return CellCheck.review('day $d is not 1-31');
  return const CellCheck.ok();
}
