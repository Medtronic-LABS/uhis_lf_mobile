import 'package:flutter/material.dart';

import '../../../../core/constants/app_strings.dart';
import '../../../../core/theme/app_theme.dart';

/// "Scan QR Code" field on the member form (Spice `QRView`).
///
/// Empty: one outlined scan button. Linked: "QR code linked successfully"
/// with Rescan and Remove. As in UHIS, the scanned value itself is not shown.
/// Without [onRemove] (member edit) the code can only be replaced, as in
/// Spice: no Remove, and a "Scan New QR Code?" link in place of Rescan.
/// [mandatory] comes from `EnrollmentFormConfig.qrCodeMandatory`; the
/// "Optional" hint is only shown when the field is optional.
/// The field only shows state — the screen scans and decides whether a code
/// may be used, then passes [qrCode] / [errorText] back in.
class MemberQrField extends StatelessWidget {
  const MemberQrField({
    required this.qrCode,
    required this.onScan,
    this.onRemove,
    this.errorText,
    this.scanning = false,
    this.mandatory = false,
    super.key,
  });

  /// The linked code, or null when none is assigned.
  final String? qrCode;
  final VoidCallback onScan;

  /// Null hides Remove, so a linked code can be replaced but not unlinked.
  final VoidCallback? onRemove;

  /// Shown under the field, e.g. when the scanned code belongs to someone
  /// else.
  final String? errorText;

  /// The scanner is open or the code is being checked.
  final bool scanning;

  /// Linking a code is required (form config `isMandatory`).
  final bool mandatory;

  @override
  Widget build(BuildContext context) {
    final code = qrCode;
    final linked = code != null && code.isNotEmpty;
    final error = errorText;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (linked)
          _LinkedCode(
            onRescan: scanning ? null : onScan,
            onRemove: scanning ? null : onRemove,
            canRemove: onRemove != null,
          )
        else
          OutlinedButton.icon(
            key: const Key('memberQrScanButton'),
            onPressed: scanning ? null : onScan,
            icon: const Icon(Icons.qr_code_scanner, size: 20),
            label: Text(EnrollmentStrings.memberQrLabel),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
              foregroundColor: AppColors.navy,
              side: const BorderSide(color: AppColors.navy),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.button),
              ),
            ),
          ),
        const SizedBox(height: 6),
        if (error != null)
          Text(
            error,
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.statusCritical,
            ),
          )
        else if (!mandatory)
          Text(
            EnrollmentStrings.memberQrHint,
            style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
          ),
      ],
    );
  }
}

class _LinkedCode extends StatelessWidget {
  const _LinkedCode({
    required this.onRescan,
    required this.onRemove,
    required this.canRemove,
  });

  final VoidCallback? onRescan;
  final VoidCallback? onRemove;
  final bool canRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.statusSuccess.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.field),
        border: Border.all(
          color: AppColors.statusSuccess.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.check_circle,
                color: AppColors.statusSuccess,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  EnrollmentStrings.memberQrLinked,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (canRemove)
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: onRemove,
                  child: Text(CommonStrings.remove),
                ),
                TextButton(
                  onPressed: onRescan,
                  child: Text(EnrollmentStrings.memberQrRescan),
                ),
              ],
            )
          else
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('memberQrScanNew'),
                onPressed: onRescan,
                child: Text(EnrollmentStrings.memberQrScanNew),
              ),
            ),
        ],
      ),
    );
  }
}
