import 'package:flutter/material.dart';

import '../card_result.dart';
import '../cell_box.dart';

/// How a cell was read, for its border colour: read and plausible, read but worth a second look, or blank.
enum CellStatus { read, check, blank }

CellStatus cellStatus(CellResult c) => c.blank ? CellStatus.blank : (c.plausible ? CellStatus.read : CellStatus.check);

Color cellColor(CellStatus s) => switch (s) {
      CellStatus.read => const Color(0xFF15803D),
      CellStatus.check => const Color(0xFFD97706),
      CellStatus.blank => const Color(0xFF9CA3AF),
    };

/// The cell under [p] (a point in the straightened card's own pixels), or null. Later cells win where boxes overlap by their margins.
CellResult? cellAt(Iterable<CellResult> cells, Offset p) {
  CellResult? hit;
  for (final c in cells) {
    final b = c.box;
    if (b != null && p.dx >= b.x && p.dx <= b.x + b.w && p.dy >= b.y && p.dy <= b.y + b.h) hit = c;
  }
  return hit;
}

Rect _rect(CellBox b, double scale) => Rect.fromLTWH(b.x * scale, b.y * scale, b.w * scale, b.h * scale);

/// Draws a border round every cell on the card and, on the cells that were read, the text that was read.
class CardOverlayPainter extends CustomPainter {
  final List<CellResult> cells;
  final int cardWidth;
  final CellResult? selected;
  const CardOverlayPainter(this.cells, this.cardWidth, {this.selected});

  @override
  void paint(Canvas canvas, Size size) {
    if (cardWidth <= 0) return;
    final scale = size.width / cardWidth;
    for (final c in cells) {
      final b = c.box;
      if (b == null) continue;
      final status = cellStatus(c);
      final color = cellColor(status);
      final r = _rect(b, scale);
      canvas.drawRect(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = status == CellStatus.blank ? 0.8 : 1.8
          ..color = status == CellStatus.blank ? color.withValues(alpha: 0.55) : color,
      );
      if (identical(c, selected)) {
        canvas.drawRect(r.inflate(1), Paint()..style = PaintingStyle.stroke..strokeWidth = 3..color = const Color(0xFF2563EB));
      }
      if (c.blank) continue;
      final fontSize = (r.height * 0.5).clamp(8.0, 16.0);
      final tp = TextPainter(
        text: TextSpan(text: c.text, style: TextStyle(color: Colors.white, fontSize: fontSize, fontWeight: FontWeight.w700)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final chip = Rect.fromLTWH(r.left, r.top, tp.width + 6, tp.height + 2);
      canvas.drawRect(chip, Paint()..color = color.withValues(alpha: 0.92));
      tp.paint(canvas, Offset(chip.left + 3, chip.top + 1));
    }
  }

  @override
  bool shouldRepaint(CardOverlayPainter old) => old.cells != cells || old.cardWidth != cardWidth || old.selected != selected;
}

/// The straightened card with every cell bordered and labelled with what was read. Pinch to zoom; tap a cell for its details.
class CardOverlay extends StatefulWidget {
  final CardResult result;
  final ValueChanged<CellResult>? onCellTap;
  const CardOverlay(this.result, {super.key, this.onCellTap});

  @override
  State<CardOverlay> createState() => _CardOverlayState();
}

class _CardOverlayState extends State<CardOverlay> {
  CellResult? _selected;

  @override
  Widget build(BuildContext context) {
    final r = widget.result;
    final image = r.cardImage;
    if (image == null || r.cardWidth <= 0 || r.cardHeight <= 0) {
      return const Center(child: Text('No picture of the card to draw on'));
    }
    return InteractiveViewer(
      minScale: 1,
      maxScale: 8,
      child: Center(
        child: AspectRatio(
          aspectRatio: r.cardWidth / r.cardHeight,
          child: LayoutBuilder(
            builder: (context, box) => GestureDetector(
              key: const ValueKey('card-overlay-tap'),
              onTapUp: (d) {
                final hit = cellAt(r.cells, d.localPosition / (box.maxWidth / r.cardWidth));
                setState(() => _selected = hit);
                if (hit != null) widget.onCellTap?.call(hit);
              },
              child: Stack(fit: StackFit.expand, children: [
                Image.memory(image, fit: BoxFit.fill, gaplessPlayback: true),
                CustomPaint(painter: CardOverlayPainter(r.cells, r.cardWidth, selected: _selected)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the three border colours mean.
class CellLegend extends StatelessWidget {
  const CellLegend({super.key});

  @override
  Widget build(BuildContext context) {
    Widget item(CellStatus s, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 14, height: 10, decoration: BoxDecoration(border: Border.all(color: cellColor(s), width: 2))),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontSize: 12)),
        ]);
    return Wrap(spacing: 14, children: [
      item(CellStatus.read, 'read'),
      item(CellStatus.check, 'check against the card'),
      item(CellStatus.blank, 'blank'),
    ]);
  }
}
