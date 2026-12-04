import '../../../core/constants/app_strings.dart';
import 'cited_item.dart';

/// The family WhatsApp message frame, written once for every plan source: the
/// greeting, the programme [blocks], the referral warning when [referred] and
/// the closing. Frame lines cite nothing; the blocks keep their own ids.
///
/// Returns one entry per line (an empty value is a blank line). A block value
/// holding several lines is split so each line has its own citation. The
/// caller runs this under the language the family message is written in.
List<CitedItem<String>> familyMessageFrame(
  List<CitedItem<String>> blocks, {
  required bool referred,
}) {
  final lines = <CitedItem<String>>[];
  void add(CitedItem<String> item) {
    for (final part in item.value.split('\n')) {
      lines.add(
        CitedItem(part.trim(), part.trim().isEmpty ? const [] : item.ids),
      );
    }
  }

  const blank = CitedItem<String>('', []);
  add(CitedItem(VisitFlowStrings.whatsappGreeting, []));
  blocks.forEach(add);
  if (referred) {
    add(blank);
    add(CitedItem(VisitFlowStrings.whatsappReferralWarning, []));
  }
  add(blank);
  add(CitedItem(VisitFlowStrings.whatsappClosing, []));
  return lines;
}

/// The message text of [lines].
String familyMessageText(List<CitedItem<String>> lines) =>
    lines.map((l) => l.value).join('\n').trim();

/// One citation row per non-empty line of [lines], matching the server's
/// alignment of `whatsapp_summary` citations to lines.
List<List<String>> familyMessageCitations(List<CitedItem<String>> lines) => [
  for (final l in lines)
    if (l.value.isNotEmpty) l.ids,
];
