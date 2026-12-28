import '../../core/db/member_dao.dart';
import '../household/enrollment/nid_ocr_service.dart';

/// What the search scanner read from a card (LEAP-300).
class ScannedCard {
  const ScannedCard({this.nid, this.code});

  /// NID number read from the card's printed text.
  final String? nid;

  /// Raw value of a QR code or barcode: a member's QR card, or the 2D
  /// barcode on the back of an NID card.
  final String? code;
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
/// The NID is tried first (from the card text, then from a barcode that
/// holds one), then the raw code as a QR card. A QR card whose value happens
/// to look like an NID still finds its member through the QR lookup.
Future<ScanSearchOutcome> searchScannedCard(
  MemberDao members,
  ScannedCard card,
) async {
  final code = card.code?.trim() ?? '';
  final codeNid =
      code.isEmpty ? null : NidOcrService.parseNidBarcode(code)?.nidNumber;

  for (final nid in {card.nid, codeNid}.whereType<String>()) {
    final found = await members.findByNationalId(nid);
    if (found.isNotEmpty) {
      return ScanSearchOutcome(match: ScanMatch.nid, nid: nid, members: found);
    }
  }
  if (code.isNotEmpty) {
    final found = await members.findByQrCode(code);
    if (found.isNotEmpty) {
      return ScanSearchOutcome(match: ScanMatch.qr, members: found);
    }
  }

  // Nothing found: label the search by what the card most likely was. A
  // bare number is as likely a QR card as an NID, so only a barcode that
  // carries more than the number (an NID card's) counts as an NID.
  final nid = card.nid ?? (codeNid != null && code != codeNid ? codeNid : null);
  return nid != null
      ? ScanSearchOutcome(match: ScanMatch.nid, nid: nid, members: const [])
      : const ScanSearchOutcome(match: ScanMatch.qr, members: []);
}
