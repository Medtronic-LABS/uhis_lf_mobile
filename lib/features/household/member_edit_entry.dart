import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/constants/app_strings.dart';
import '../../core/db/member_dao.dart';
import 'member_deceased_dialog.dart' show memberDisplayLabel;

/// Opens the member form in edit mode for a saved member. Completes with
/// true when the edit was saved, so the caller can reload what it shows.
Future<bool> openMemberEdit(
  BuildContext context, {
  required HouseholdMemberEntity member,
  String? householdName,
}) async {
  final saved = await context.push<bool>(
    '/household/enrollment/edit-member',
    extra: <String, dynamic>{
      'memberId': member.id,
      'householdId': member.householdId,
      'householdName': householdName,
    },
  );
  return saved == true;
}

/// Household menu → Edit Member: pick one of the household's active
/// members (Spice `MemberEditDialogFragment`). Null when cancelled.
Future<HouseholdMemberEntity?> showSelectMemberToEditDialog(
  BuildContext context, {
  required List<HouseholdMemberEntity> activeMembers,
}) {
  if (activeMembers.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(MemberDeceasedStrings.noActiveMembers)),
    );
    return Future.value(null);
  }
  return showDialog<HouseholdMemberEntity>(
    context: context,
    builder: (ctx) => Dialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.card),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(ctx).size.height * 0.7,
          maxWidth: 420,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.h5xl,
                AppSpacing.xxxl,
                AppSpacing.md,
                AppSpacing.sm,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      MemberEditStrings.title,
                      style: AppTextStyles.aiTitle,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.close_rounded,
                      color: AppColors.textMuted,
                    ),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.h5xl),
              child: Text(
                MemberEditStrings.selectMember,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textMuted,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: AppSpacing.xl),
                children: [
                  for (final m in activeMembers)
                    ListTile(
                      key: ValueKey('edit-member-pick-${m.id}'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.h5xl,
                      ),
                      leading: Icon(
                        m.isHouseholdHead
                            ? Icons.home_outlined
                            : Icons.person_outline,
                        color: AppColors.navy,
                      ),
                      title: Text(memberDisplayLabel(m)),
                      trailing: const Icon(
                        Icons.chevron_right,
                        color: AppColors.textMuted,
                      ),
                      onTap: () => Navigator.of(ctx).pop(m),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
