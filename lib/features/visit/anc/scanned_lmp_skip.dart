/// Why a card-header LMP read off an ANC scan was not put into the PW Profile
/// `lmp` field, so the UI can tell the SK to enter it manually instead of
/// leaving the field blank without explanation (LEAP-116).
enum ScannedLmpSkip {
  /// The card service returned no LMP (illegible, or its reads disagreed).
  notRead,

  /// The LMP is too recent or older than the LMP field's own limit.
  outOfRange,

  /// The card's EDD does not agree with its LMP, so one of them is misread.
  eddMismatch,
}
