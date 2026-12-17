/// Why a card-header LMP read off an ANC scan was not put into the PW Profile
/// `lmp` field, so the UI can tell the SK to enter it manually instead of
/// leaving the field blank without explanation (LEAP-116).
enum ScannedLmpSkip {
  /// The card service returned no LMP (illegible, or its reads disagreed).
  notRead,

  /// The LMP is under `FieldVisibilityRules.lmpThresholdDays` old, or in the
  /// future. Always rejected, whatever `AppConfig.ancScanRejectImplausibleLmp`
  /// says: the PW Profile treats an LMP this recent as "too early" and clears
  /// the pregnancy details the SK typed, and the visit is then not saved.
  tooRecent,

  /// The LMP is older than the LMP field's own limit
  /// (`FieldVisibilityRules.lmpMinDaysBefore`).
  tooOld,

  /// The card's EDD does not agree with its LMP, so one of them is misread.
  eddMismatch,
}

/// Why a scanned LMP that *was* put into the PW Profile `lmp` field may be
/// misread, so the UI can tell the SK to check it against the card. Raised in
/// place of the matching [ScannedLmpSkip] while
/// `AppConfig.ancScanRejectImplausibleLmp` is off. A misread here only leaves
/// a wrong date the SK can correct; [ScannedLmpSkip.tooRecent] has no warning
/// because filling that date in would clear data.
enum ScannedLmpWarning {
  /// The LMP is older than the LMP field's own limit.
  tooOld,

  /// The card's EDD does not agree with its LMP.
  eddMismatch,
}
