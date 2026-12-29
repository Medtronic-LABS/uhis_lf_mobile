import '../../core/db/member_dao.dart';
import '../household/enrollment/nid_ocr_service.dart';

/// What the search scanner read from a card (LEAP-300).
class ScannedCard {
  const ScannedCard({this.nid, this.code, this.nidBarcode = false});

  /// NID number read from the card's printed text.
  final String? nid;

  /// Raw value of a QR code or barcode: a member's QR card, or the 2D
  /// barcode on the back of an NID card.
  final String? code;

  /// [code] came from a PDF417 barcode, the kind on the back of an NID card
  /// (a member's QR card is a QR code).
  final bool nidBarcode;
}

/// Which kind of card the search matched, or is shown as when nothing did.
enum ScanMatch { nid, qr }

class ScanSearchOutcome {
  const ScanSearchOutcome({
    required this.match,
    required this.members,
    this.nid,
  });

  final ScanMatch match;

  /// The NID searched for; set when [match] is [ScanMatch.nid].
  final String? nid;

  /// Members on this phone with that NID or QR card; empty when none.
  final List<HouseholdMemberEntity> members;
}

/// Finds the members a scanned card belongs to, on this phone only: the SK
/// role can't use the server's patient search.
///
/// A code is first matched exactly against the QR cards linked on this
/// phone: that match is unambiguous, while an NID read out of a code is a
/// guess (any 10, 13 or 17 digits), and could belong to someone else. Then
/// the NID is tried: from the card text, then from a barcode that holds one.
Future<ScanSearchOutcome> searchScannedCard(
  MemberDao members,
  ScannedCard card,
) async {
  final code = card.code?.trim() ?? '';
  if (code.isNotEmpty) {
    final found = await members.findByQrCode(code);
    if (found.isNotEmpty) {
      return ScanSearchOutcome(match: ScanMatch.qr, members: found);
    }
  }

  final codeNid =
      code.isEmpty ? null : NidOcrService.parseNidBarcode(code)?.nidNumber;
  for (final nid in {card.nid, codeNid}.whereType<String>()) {
    final found = await members.findByNationalId(nid);
    if (found.isNotEmpty) {
      return ScanSearchOutcome(match: ScanMatch.nid, nid: nid, members: found);
    }
  }

  // Nothing found: label the search by what the card was. A code counts as
  // an NID only when it came from an NID card's barcode.
  final nid = card.nid ?? (card.nidBarcode ? codeNid : null);
  return nid != null
      ? ScanSearchOutcome(match: ScanMatch.nid, nid: nid, members: const [])
      : const ScanSearchOutcome(match: ScanMatch.qr, members: []);
}

/// What the search box shows for a scan: the NID searched for, else the
/// card's code.
String scanSearchText(ScannedCard card, ScanSearchOutcome outcome) =>
    outcome.nid ?? card.nid ?? card.code?.trim() ?? '';
