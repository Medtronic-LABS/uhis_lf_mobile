import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/features/visit/naba/cited_item.dart';
import 'package:uhis_next/features/visit/naba/family_message_frame.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadTranslations);

  const blocks = [
    CitedItem('', []),
    CitedItem('block line', ['ANC-5.1']),
    CitedItem('two\nlines', ['ANC-6.1']),
  ];

  test('greeting, blocks, closing; frame lines cite nothing', () {
    final lines = familyMessageFrame(blocks, referred: false);
    expect(lines.first.value, VisitFlowStrings.whatsappGreeting);
    expect(lines.first.ids, isEmpty);
    expect(lines.last.value, VisitFlowStrings.whatsappClosing);
    expect(lines.last.ids, isEmpty);
    expect(lines.map((l) => l.value), isNot(contains('two\nlines')));
    expect(
      lines.map((l) => l.value),
      isNot(contains(VisitFlowStrings.whatsappReferralWarning)),
    );
  });

  test('referred adds the warning before the closing', () {
    final values = familyMessageFrame(
      blocks,
      referred: true,
    ).map((l) => l.value).toList();
    expect(
      values.indexOf(VisitFlowStrings.whatsappReferralWarning),
      lessThan(values.indexOf(VisitFlowStrings.whatsappClosing)),
    );
  });

  test('one citation row per non-empty line, multi-line values split', () {
    final lines = familyMessageFrame(blocks, referred: false);
    final text = familyMessageText(lines);
    final rows = familyMessageCitations(lines);
    expect(rows.length, text.split('\n').where((l) => l.isNotEmpty).length);
    expect(rows.where((r) => r.isNotEmpty).toList(), [
      ['ANC-5.1'],
      ['ANC-6.1'],
      ['ANC-6.1'],
    ]);
  });
}
