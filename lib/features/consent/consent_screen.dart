import 'package:flutter/material.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/auth/user_hierarchy_service.dart';
import '../../core/constants/app_strings.dart';
import '../../core/i18n/app_locale.dart';
import '../../core/theme/app_theme.dart';

/// Household Terms and Conditions, shown before every Add Household path
/// (LEAP-302; Spice `ConsentFormActivity` in household mode).
///
/// Shows the server's text (`static-data/user-data` → `consentForm`, kept
/// by [UserHierarchyService]) and, when none has loaded, the built-in
/// text. Spice's household mode has a single Accept button: it pops
/// `true`. Back pops nothing, so callers treat anything but `true` as
/// "not accepted".
///
/// ```dart
/// final ok = await router.push<bool>('/household/enrollment/consent');
/// if (ok == true) { /* proceed */ }
/// ```
class ConsentScreen extends StatelessWidget {
  const ConsentScreen({super.key});

  void _onAccept(BuildContext context) {
    debugPrint('[ConsentScreen] accepted');
    context.pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final hierarchy = context.watch<UserHierarchyService>();
    final html = hierarchy.householdConsent.htmlFor(
      bangla: AppLocale.isBangla,
      userName: hierarchy.skProfile?.name ?? '',
    );
    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        backgroundColor: AppColors.navy,
        foregroundColor: Colors.white,
        title: Text(
          ConsentStrings.termsTitle,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: html != null ? Html(data: html) : const _BuiltInText(),
              ),
            ),
            _AcceptBar(onAccept: () => _onAccept(context)),
          ],
        ),
      ),
    );
  }
}

/// Shown until the server's consent has loaded (never synced, or none set
/// up for the region), so the page is never blank.
class _BuiltInText extends StatelessWidget {
  const _BuiltInText();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _ProgrammeHeader(),
        const SizedBox(height: 20),
        Text(
          ConsentStrings.introText,
          style: const TextStyle(
            fontSize: 14,
            height: 1.6,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 24),
        _ConsentSection(
          title: ConsentStrings.section1Title,
          body: ConsentStrings.section1Body,
        ),
        _ConsentSection(
          title: ConsentStrings.section2Title,
          body: ConsentStrings.section2Body,
        ),
        _ConsentSection(
          title: ConsentStrings.section3Title,
          body: ConsentStrings.section3Body,
        ),
      ],
    );
  }
}

class _ProgrammeHeader extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.cardSurfaceMuted,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          const Icon(Icons.health_and_safety_outlined, color: AppColors.navy, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              ConsentStrings.subtitle,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppColors.navy,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConsentSection extends StatelessWidget {
  const _ConsentSection({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.navy,
              letterSpacing: 0.2,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            body,
            style: const TextStyle(
              fontSize: 13,
              height: 1.65,
              color: AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

class _AcceptBar extends StatelessWidget {
  const _AcceptBar({required this.onAccept});

  final VoidCallback onAccept;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: FilledButton(
        onPressed: onAccept,
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.navy,
          padding: const EdgeInsets.symmetric(vertical: 14),
        ),
        child: Text(ConsentStrings.acceptTerms),
      ),
    );
  }
}
