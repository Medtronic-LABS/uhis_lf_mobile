/// Field rules for the household / member enrollment forms.
///
/// UHIS (Spice) renders these forms from `assets/member_registration.json`,
/// bundled in the app, and reads `isMandatory` per field. Leapwell builds the
/// forms in code, so the flags it needs from that config live here: change a
/// value to match the form config and the screens and validation follow.
abstract final class EnrollmentFormConfig {
  /// `member_registration.json` → `qrCode` (`QRView`) → `isMandatory`.
  ///
  /// When true, a QR card must be linked before the head or a member can be
  /// saved ("Linking QR code is mandatory"); when false the field is optional.
  static const bool qrCodeMandatory = false;
}
