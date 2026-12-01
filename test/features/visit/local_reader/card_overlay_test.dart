import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:uhis_next/features/visit/local_reader/card_pack.dart';
import 'package:uhis_next/features/visit/local_reader/card_result.dart';
import 'package:uhis_next/features/visit/local_reader/cell_box.dart';
import 'package:uhis_next/features/visit/local_reader/normalization.dart';
import 'package:uhis_next/features/visit/local_reader/ui/card_overlay.dart';

CellResult cell(int field, int visit, String text, bool ok, CellBox box) =>
    CellResult(field, visit, text, text.isEmpty ? 0 : 0.9, ok, Uint8List(0), box: box);

void _tests() {
  final pack = CardPack.fromBytes(File('assets/packs/anc_v9.cardpack').readAsBytesSync());
  final read = cell(0, 0, '120/80', true, const CellBox(10, 10, 40, 20));
  final odd = cell(1, 0, '999', false, const CellBox(60, 10, 40, 20));
  final blank = cell(2, 0, '', false, const CellBox(10, 40, 40, 20));
  final png = Uint8List.fromList(img.encodePng(img.Image(width: 100, height: 60)));
  CardResult result({Uint8List? image}) => CardResult(pack, const ['a', 'b', 'c'], [read, odd, blank], NormalizeMethod.flatten, 90, Duration.zero, Duration.zero,
      cardImage: image ?? png, cardWidth: 100, cardHeight: 60);

  test('a cell is read, to check, or blank', () {
    expect(cellStatus(read), CellStatus.read);
    expect(cellStatus(odd), CellStatus.check);
    expect(cellStatus(blank), CellStatus.blank);
    expect(cellColor(CellStatus.read), isNot(cellColor(CellStatus.check)));
  });

  test('cellAt finds the cell under a point on the card, or none', () {
    final cells = [read, odd, blank];
    expect(cellAt(cells, const Offset(20, 20)), same(read));
    expect(cellAt(cells, const Offset(80, 20)), same(odd));
    expect(cellAt(cells, const Offset(20, 50)), same(blank));
    expect(cellAt(cells, const Offset(55, 35)), isNull);
  });

  test('the painter draws without error, including a card width of zero', () {
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    CardOverlayPainter([read, odd, blank], 100, selected: odd).paint(canvas, const Size(400, 240));
    CardOverlayPainter([read], 0).paint(canvas, const Size(400, 240));
    rec.endRecording();
  });

  testWidgets('tapping a cell on the card reports that cell', (tester) async {
    CellResult? tapped;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: SizedBox(width: 400, height: 240, child: CardOverlay(result(), onCellTap: (c) => tapped = c)))),
    ));
    final topLeft = tester.getTopLeft(find.byKey(const ValueKey('card-overlay-tap')));
    await tester.tapAt(topLeft + const Offset(320, 80)); // card (80, 20) at 4x: the middle of the second cell
    await tester.pump();
    expect(tapped, same(odd));
    await tester.tapAt(topLeft + const Offset(222, 140)); // card (55, 35): between cells
    await tester.pump();
    expect(tapped, same(odd)); // nothing new was reported
  });

  testWidgets('without a card picture it says so instead of failing', (tester) async {
    final r = CardResult(pack, const [], const [], NormalizeMethod.flatten, 0, Duration.zero, Duration.zero);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: CardOverlay(r))));
    expect(find.text('No picture of the card to draw on'), findsOneWidget);
  });
}

void main() {
  // These tests need the bundled ANC pack, which is kept out of git (trained on real cards): put it at assets/packs/anc_v9.cardpack to run them.
  if (!File('assets/packs/anc_v9.cardpack').existsSync()) {
    test('card overlay tests', () {}, skip: 'assets/packs/anc_v9.cardpack is not present');
    return;
  }
  _tests();
}
