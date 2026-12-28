import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/search/member_search_repository.dart';
import 'package:uhis_next/features/search/scan_search.dart';
import 'package:uhis_next/features/search/scan_search_results_screen.dart';

/// LEAP-300 — results of a scan: the members found, or "No member found"
/// with Scan again / Search by name.
void main() {
  final rahima = MemberHit(
    id: 'p-1',
    memberLocalId: '1',
    name: 'Rahima Begum',
    householdName: 'Begum household',
  );

  /// Pumps the screen over a host route and returns what it popped with.
  Future<ScanResultsAction? Function()> pump(
    WidgetTester tester,
    ScanSearchOutcome outcome,
    List<MemberHit> hits,
  ) async {
    ScanResultsAction? popped;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            popped = await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) =>
                  ScanSearchResultsScreen(outcome: outcome, hits: hits),
            ));
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return () => popped;
  }

  testWidgets('lists the members found and opens the one tapped',
      (tester) async {
    final popped = await pump(
      tester,
      const ScanSearchOutcome(match: ScanMatch.qr, members: []),
      [rahima],
    );

    expect(find.text(SearchStrings.qrCardChip), findsOneWidget);
    expect(find.text(SearchStrings.membersFound(1)), findsOneWidget);
    await tester.tap(find.text('Rahima Begum'));
    await tester.pumpAndSettle();

    expect(popped()?.open?.id, 'p-1');
  });

  testWidgets('an NID search shows the NID on the chip', (tester) async {
    await pump(
      tester,
      const ScanSearchOutcome(
        match: ScanMatch.nid,
        nid: '1990123456789',
        members: [],
      ),
      [rahima],
    );

    expect(find.text(SearchStrings.nid('1990123456789')), findsOneWidget);
  });

  testWidgets('nothing found offers Scan again and Search by name',
      (tester) async {
    final popped = await pump(
      tester,
      const ScanSearchOutcome(match: ScanMatch.qr, members: []),
      const [],
    );

    expect(find.text(SearchStrings.noMemberFound), findsOneWidget);
    await tester.tap(find.byKey(const Key('scanSearchAgain')));
    await tester.pumpAndSettle();
    expect(popped()?.scanAgain, isTrue);
  });

  testWidgets('Search by name leaves the scan results', (tester) async {
    final popped = await pump(
      tester,
      const ScanSearchOutcome(match: ScanMatch.qr, members: []),
      const [],
    );

    await tester.tap(find.byKey(const Key('scanSearchResultsByName')));
    await tester.pumpAndSettle();
    expect(popped()?.searchByName, isTrue);
  });

  testWidgets("the chip's clear button goes back to the name search",
      (tester) async {
    final popped = await pump(
      tester,
      const ScanSearchOutcome(match: ScanMatch.qr, members: []),
      [rahima],
    );

    await tester.tap(find.byTooltip(SearchStrings.clearScan));
    await tester.pumpAndSettle();
    expect(popped()?.searchByName, isTrue);
  });
}
