import 'package:flutter/material.dart';

import '../../../../core/constants/app_strings.dart';
import '../../../../core/theme/app_theme.dart';

/// Optional "Scan QR Code" field on the member form (Spice `QRView`).
///
/// Empty: one outlined scan button. Linked: the code with Rescan and Remove.
/// The field only shows state — the screen scans and decides whether a code
/// may be used, then passes [qrCode] / [errorText] back in.
class MemberQrField extends StatelessWidget {
  const MemberQrField({
    required this.qrCode,
    required this.onScan,
    required this.onRemove,
    this.errorText,
    this.scanning = false,
    super.key,
  });

  /// The linked code, or null when none is assigned.
  final String? qrCode;
  final VoidCallback onScan;
  final VoidCallback onRemove;

  /// Shown under the field, e.g. when the scanned code belongs to someone
  /// else.
  final String? errorText;

  /// The scanner is open or the code is being checked.
  final bool scanning;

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
            code: code,
            onRescan: scanning ? null : onScan,
            onRemove: scanning ? null : onRemove,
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
        else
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
    required this.code,
    required this.onRescan,
    required this.onRemove,
  });

  final String code;
  final VoidCallback? onRescan;
  final VoidCallback? onRemove;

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
          const SizedBox(height: 6),
          Text(
            code,
            key: const Key('memberQrValue'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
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
          ),
        ],
      ),
    );
  }
}
