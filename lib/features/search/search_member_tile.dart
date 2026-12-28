import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/app_strings.dart';
import '../../core/rmnch/deceased_reason.dart';
import '../../core/theme/app_theme.dart';
import 'member_search_repository.dart';

/// Opens a member found by search (text or scan) on the member details page.
void openMemberFromSearch(BuildContext context, MemberHit hit) {
  if (hit.id == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(SearchStrings.memberIdNotAvailable)),
    );
    return;
  }
  // Use /patients/ directly (not /patient/) to avoid redirect that loses
  // extra data.
  context.push('/patients/${hit.id}', extra: {
    // Local member PK — mirrors household_list_screen navigation so
    // assessment history resolves when [id] is the server patient_id.
    'id': hit.memberLocalId ?? hit.id,
    'patientId': hit.id,
    'name': hit.name,
    'age': hit.age != null ? int.tryParse(hit.age!) : null,
    'gender': hit.gender,
    'phoneNumber': hit.phone,
    'idCode': hit.nid,
    'householdId': hit.householdId,
    'householdName': hit.householdName,
    'householdNo': hit.householdNo,
    'isActive': hit.isActive,
    'deceasedReason': hit.deceasedReason,
  });
}

/// One member in search results; a deceased member is greyed out.
/// [bordered]: a card with a border and a chevron (scan results).
class SearchMemberTile extends StatelessWidget {
  const SearchMemberTile({
    required this.hit,
    this.onTap,
    this.bordered = false,
    super.key,
  });
  final MemberHit hit;
  final VoidCallback? onTap;
  final bool bordered;
  @override
  Widget build(BuildContext context) {
    final deceased = !hit.isActive;
    return ListTile(
      enabled: onTap != null,
      leading: CircleAvatar(
        backgroundColor: deceased ? Colors.grey.shade400 : null,
        child: const Icon(Icons.person),
      ),
      title: Text(
        deceased
            ? '${hit.name ?? CommonStrings.unnamed} '
                '(${MemberDeceasedStrings.deceased})'
            : (hit.name ?? CommonStrings.unnamed),
        style: TextStyle(color: deceased ? Colors.grey.shade700 : null),
      ),
      subtitle: Text(
        deceased
            ? DeceasedReason.formatForDisplay(hit.deceasedReason)
            : [
                if (hit.age != null) SearchStrings.age(hit.age!),
                if (hit.phone != null) hit.phone!,
                if (hit.nid != null) SearchStrings.nid(hit.nid!),
                if (hit.householdName != null) hit.householdName!,
              ].join(' · '),
      ),
      trailing: bordered ? const Icon(Icons.chevron_right) : null,
      shape: bordered
          ? RoundedRectangleBorder(
              side: const BorderSide(color: AppColors.border),
              borderRadius: BorderRadius.circular(12),
            )
          : null,
      tileColor: deceased
          ? Colors.grey.shade200
          : (bordered ? Colors.white : null),
      onTap: onTap,
    );
  }
}
