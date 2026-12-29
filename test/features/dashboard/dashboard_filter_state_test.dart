import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/dashboard/dashboard_filter_state.dart';
import 'package:uhis_next/features/search/scan_search_screen.dart';

/// LEAP-300 — a scan fills Home's search box until the SK edits it.
void main() {
  const scan = ScanSearchResult(text: 'QR-1', hits: []);

  test('a scan puts its value in the search box', () {
    final state = DashboardFilterState()..setScan(scan);

    expect(state.searchQuery, 'QR-1');
    expect(state.scan, same(scan));
  });

  test('the same text keeps the scan', () {
    final state = DashboardFilterState()
      ..setScan(scan)
      ..setSearchQuery('QR-1');

    expect(state.scan, same(scan));
  });

  test('editing the text drops the scan', () {
    final state = DashboardFilterState()
      ..setScan(scan)
      ..setSearchQuery('QR-');

    expect(state.scan, isNull);
    expect(state.searchQuery, 'QR-');
  });

  test('clearing the filters drops the scan', () {
    final state = DashboardFilterState()
      ..setScan(scan)
      ..clear();

    expect(state.scan, isNull);
    expect(state.searchQuery, isEmpty);
  });
}
