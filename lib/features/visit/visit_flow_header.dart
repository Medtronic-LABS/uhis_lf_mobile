import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/app_strings.dart';
import '../../core/models/programme.dart';
import '../../core/theme/app_theme.dart';

/// Burgundy 3-step visit progress header used by [VisitFlowScreen].
class VisitFlowHeader extends StatelessWidget {
  const VisitFlowHeader({
    super.key,
    required this.step,
    required this.onBack,
    this.showBackButton = true,
    this.onPatientTap,
    this.patientId,
    this.patientName,
    this.ageDisplay,
    this.householdId,
    this.patientGender,
    this.visitNumber,
    this.primaryProgramme = Programme.unknown,
    this.activeFormTypes = const [],
  });

  final int step;
  final VoidCallback onBack;
  final bool showBackButton;

  /// Handles a tap on the patient name; by default it opens the patient.
  final VoidCallback? onPatientTap;
  final String? patientId;
  final String? patientName;
  final String? ageDisplay;
  final String? householdId;
  final String? patientGender;
  /// 1-based ANC / PNC / childhood visit number — appended to the programme
  /// badge, mirroring Spice's "(Visit N)" service history label.
  final int? visitNumber;
  final Programme primaryProgramme;
  /// Programme keys active in the current visit — shown as pills on step 2.
  final List<String> activeFormTypes;

  static const Color headerColor = Color(0xFF831843);

  /// Shared status-bar style for both screens using this header (issue #89)
  /// — transparent so the maroon header paints through, light icons since
  /// the background is dark. Single home for this literal; both consuming
  /// screens wrap their body in `AnnotatedRegion<SystemUiOverlayStyle>`
  /// with this value.
  static const statusBarStyle = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    statusBarBrightness: Brightness.dark,
  );

  String get _initials {
    final name = (patientName ?? '').trim();
    if (name.isEmpty) return '?';
    final parts = name.split(RegExp(r'\s+'));
    if (parts.length >= 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return name.substring(0, name.length >= 2 ? 2 : 1).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    // Prefer active visit programmes (what the SK is actually filling) over
    // pathway ranking — pathways.first can still be ANC/PNC while the form
    // is NCD-only, which wrongly showed "Pregnancy checks".
    final activeProgrammes = activeFormTypes
        .map(Programme.fromTag)
        .whereType<Programme>()
        .where((p) => p != Programme.unknown);
    final isPregnancyChecks = activeProgrammes.isNotEmpty
        ? activeProgrammes
            .any((p) => p == Programme.anc || p == Programme.pnc)
        : (primaryProgramme == Programme.anc ||
            primaryProgramme == Programme.pnc);
    final step2Title = isPregnancyChecks
        ? VisitFlowStrings.step2TitlePregnancyChecks
        : VisitFlowStrings.step2Title;
    final stepLabels = <String>[
      '1. ${VisitFlowStrings.step1Title}',
      '2. $step2Title',
      '3. ${VisitFlowStrings.step3Title}',
    ];

    final genderInitial = (patientGender != null && patientGender!.isNotEmpty)
        ? patientGender![0].toUpperCase()
        : null;
    final numericAge = ageDisplay
        ?.replaceAll(' yrs', '')
        .replaceAll(' yr', '')
        .replaceAll(' months', 'm')
        .replaceAll(' month', 'm')
        .trim();
    final ageGender = numericAge != null && genderInitial != null
        ? '$numericAge/$genderInitial'
        : numericAge ?? genderInitial;
    final displayName = ageGender != null
        ? '${patientName ?? '—'} $ageGender'
        : patientName ?? '—';
    final subtitle = householdId != null && householdId!.isNotEmpty
        ? '#$householdId'
        : null;

    return Material(
      color: headerColor,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (showBackButton)
                    GestureDetector(
                      onTap: onBack,
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.15),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: const Icon(
                          Icons.arrow_back_rounded,
                          color: Colors.white,
                          size: 16,
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 30, height: 30),
                  const SizedBox(width: 10),
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.18),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      _initials,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GestureDetector(
                          onTap: patientId != null
                              ? onPatientTap ??
                                    () => context.push('/patients/$patientId')
                              : null,
                          child: Text(
                            displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              decoration: patientId != null
                                  ? TextDecoration.underline
                                  : TextDecoration.none,
                              decorationColor: Colors.white,
                            ),
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.75),
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  // ── Visit-type badge — step 0 and step 1 ─────────────
                  if ((step == 0 || step == 1) && activeFormTypes.isNotEmpty)
                    Builder(
                      builder: (_) {
                        final primary = activeFormTypes
                            .map(Programme.fromTag)
                            .whereType<Programme>()
                            .where((p) => p != Programme.unknown)
                            .firstOrNull;
                        final baseName = primary != null
                            ? ProgrammeLabels.of(primary)
                            : activeFormTypes.first.toUpperCase();
                        final label = visitNumber != null &&
                                (primary == Programme.anc ||
                                    primary == Programme.pnc ||
                                    primary == Programme.imci)
                            ? '$baseName $visitNumber'
                            : baseName;
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 9, vertical: 3),
                              decoration: BoxDecoration(
                                color: Colors.transparent,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.6),
                                  width: 1,
                                ),
                              ),
                              child: Text(
                                label,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.9),
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: List.generate(stepLabels.length, (i) {
                      final filled = i <= step;
                      return Expanded(
                        child: Container(
                          height: 3,
                          margin: EdgeInsets.only(
                            right: i == stepLabels.length - 1 ? 0 : AppSpacing.sm,
                          ),
                          decoration: BoxDecoration(
                            color: filled
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.3),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: List.generate(stepLabels.length, (i) {
                      final active = i == step;
                      return Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(
                            right: i == stepLabels.length - 1 ? 0 : AppSpacing.sm,
                          ),
                          child: Text(
                            stepLabels[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight:
                                  active ? FontWeight.w800 : FontWeight.w500,
                              color: Colors.white.withValues(
                                alpha: active ? 1.0 : 0.6,
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
