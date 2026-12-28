import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/analytics/analytics.dart';
import '../../core/analytics/analytics_events.dart';
import '../../core/constants/app_strings.dart';
import '../../core/db/household_dao.dart';
import '../../core/db/member_dao.dart';
import '../../core/theme/app_theme.dart';
import '../../core/time/calendar_day.dart';
import 'member_search_repository.dart';
import 'scan_search.dart';
import 'scan_search_screen.dart';
import 'search_member_tile.dart';

/// Scan to search (LEAP-300): the scanner, then the members on this phone
/// with that NID or QR card. Search only; Add Household stays on the home +
/// button. [onSearchByName] runs when the SK switches to the name search.
Future<void> startScanSearch(
  BuildContext context, {
  VoidCallback? onSearchByName,
}) async {
  final nav = Navigator.of(context);
  // The scanner covers the whole screen, bottom bar included.
  final rootNav = Navigator.of(context, rootNavigator: true);
  final members = context.read<MemberDao>();
  final households = context.read<HouseholdDao>();
  while (true) {
    final card = await rootNav.push<ScannedCard>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const ScanSearchScreen(),
      ),
    );
    if (card == null) return;
    final outcome = await searchScannedCard(members, card);
    final hits = await _hitsFor(outcome.members, households);
    Analytics.event(AnalyticsEvent.scanSearch, {
      AnalyticsParam.result:
          hits.isEmpty ? AnalyticsValue.none : outcome.match.name,
    });
    if (!context.mounted) return;
    final action = await nav.push<ScanResultsAction>(
      MaterialPageRoute(
        builder: (_) => ScanSearchResultsScreen(outcome: outcome, hits: hits),
      ),
    );
    if (!context.mounted) return;
    switch (action) {
      case ScanResultsAction(scanAgain: true):
        continue;
      case ScanResultsAction(open: final hit?):
        // Opened from here, not from the results route: member details
        // lives inside the tab shell, under any route pushed above it.
        openMemberFromSearch(context, hit);
      case ScanResultsAction(searchByName: true):
        onSearchByName?.call();
      default:
        break;
    }
    return;
  }
}

Future<List<MemberHit>> _hitsFor(
  List<HouseholdMemberEntity> members,
  HouseholdDao households,
) async {
  final names = <String, String?>{};
  for (final id in members.map((m) => m.householdId).whereType<String>()) {
    names[id] ??= (await households.getById(id))?.name;
  }
  return [
    for (final m in members)
      MemberHit(
        id: m.patientId ?? m.id,
        memberLocalId: m.id,
        name: m.name,
        age: CalendarDay.ageFromDob(m.dob)?.toString(),
        gender: m.gender,
        phone: m.phone,
        nid: m.nationalId,
        householdId: m.householdId,
        householdName: names[m.householdId],
        isActive: m.isActive,
        deceasedReason: m.deceasedReason,
      ),
  ];
}

/// What the SK did on the results screen.
class ScanResultsAction {
  const ScanResultsAction.scanAgain()
      : scanAgain = true,
        searchByName = false,
        open = null;
  const ScanResultsAction.searchByName()
      : scanAgain = false,
        searchByName = true,
        open = null;
  const ScanResultsAction.open(MemberHit this.open)
      : scanAgain = false,
        searchByName = false;

  final bool scanAgain;
  final bool searchByName;
  final MemberHit? open;
}

/// The members a scanned card belongs to, or "No member found".
class ScanSearchResultsScreen extends StatelessWidget {
  const ScanSearchResultsScreen({
    required this.outcome,
    required this.hits,
    super.key,
  });

  final ScanSearchOutcome outcome;
  final List<MemberHit> hits;

  @override
  Widget build(BuildContext context) {
    final nid = outcome.nid;
    final isNid = outcome.match == ScanMatch.nid && nid != null;
    final chip = InputChip(
      key: const Key('scanSearchChip'),
      avatar: Icon(
        isNid ? Icons.badge_outlined : Icons.qr_code_2_rounded,
        size: 18,
        color: AppColors.navy,
      ),
      label: Text(isNid ? SearchStrings.nid(nid) : SearchStrings.qrCardChip),
      deleteButtonTooltipMessage: SearchStrings.clearScan,
      onDeleted: () =>
          Navigator.of(context).pop(const ScanResultsAction.searchByName()),
    );
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Align(alignment: Alignment.centerLeft, child: chip),
      ),
      body: hits.isEmpty ? const _NoMemberFound() : _Results(hits: hits),
    );
  }
}

class _Results extends StatelessWidget {
  const _Results({required this.hits});

  final List<MemberHit> hits;

  @override
  Widget build(BuildContext context) {
    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(
            SearchStrings.membersFound(hits.length),
            style: const TextStyle(fontSize: 13, color: AppColors.textMuted),
          ),
        ),
        for (final hit in hits)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: SearchMemberTile(
              hit: hit,
              bordered: true,
              onTap: () =>
                  Navigator.of(context).pop(ScanResultsAction.open(hit)),
            ),
          ),
      ],
    );
  }
}

class _NoMemberFound extends StatelessWidget {
  const _NoMemberFound();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircleAvatar(
              radius: 36,
              backgroundColor: AppColors.border,
              child: Icon(Icons.search_off, size: 32, color: AppColors.navy),
            ),
            const SizedBox(height: 12),
            Text(
              SearchStrings.noMemberFound,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const Key('scanSearchAgain'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: () => Navigator.of(context)
                    .pop(const ScanResultsAction.scanAgain()),
                child: Text(SearchStrings.scanAgain),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                key: const Key('scanSearchResultsByName'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: () => Navigator.of(context)
                    .pop(const ScanResultsAction.searchByName()),
                child: Text(SearchStrings.byName),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
