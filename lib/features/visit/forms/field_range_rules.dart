/// Allowed numeric ranges the form enforces before submit, from the field
/// library's `minValue` / `maxValue` (Spice's EditText range checks).
///
/// Narrow on purpose: only fields whose range UHIS QA confirmed are listed,
/// so other forms keep their current behaviour (LEAP-260).
abstract final class FieldRangeRules {
  static const Map<String, (num min, num max)> _ranges = {
    // Pregnancy outcome, abortion: 1–5 months ("must be less than 6
    // months"). 0 also hid Type of Abortion, so it was never sent.
    'gestationMonthAtAbortion': (1, 5),
  };

  /// True when [fieldId] has a range and [value] is a number outside it.
  /// Empty values are left to the mandatory check.
  static bool outOfRange(String fieldId, Object? value) {
    final range = _ranges[fieldId];
    if (range == null || value == null) return false;
    final text = value.toString().trim();
    if (text.isEmpty) return false;
    final n = num.tryParse(text);
    if (n == null) return true;
    return n < range.$1 || n > range.$2;
  }
}
