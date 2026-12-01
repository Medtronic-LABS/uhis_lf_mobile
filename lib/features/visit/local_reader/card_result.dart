import 'dart:typed_data';

import 'card_pack.dart';
import 'cell_box.dart';
import 'normalization.dart';

/// One cell of the card's table, as read.
class CellResult {
  final int field, visit; // table position: field down the side, visit across (0-based)
  final String text; // empty == blank cell
  final double confidence;
  final bool plausible;
  final double margin; // how sure the read is (higher = surer); -99 for a cell that was not read
  final bool byGrammar; // read against the values the field can hold
  final Uint8List cropPng; // the cell as cut from the card
  final CellBox? box; // where the cell sits on [CardResult.cardImage]
  const CellResult(this.field, this.visit, this.text, this.confidence, this.plausible, this.cropPng, {this.margin = -99, this.byGrammar = false, this.box});
  bool get blank => text.isEmpty;
}

class CardResult {
  final CardPack pack; // which card this was recognised as
  final List<String> fields; // field keys, in table order
  final List<CellResult> cells;
  final NormalizeMethod normalizeUsed;
  final int inliers; // how many template features agreed with the photo: the match strength
  final Duration findCard, readCells; // time to match and straighten the card and cut its cells / time to read them
  final Uint8List? cardImage; // the straightened card (JPEG), the picture [CellResult.box] refers to
  final int cardWidth, cardHeight;
  const CardResult(this.pack, this.fields, this.cells, this.normalizeUsed, this.inliers, this.findCard, this.readCells,
      {this.cardImage, this.cardWidth = 0, this.cardHeight = 0});
}
