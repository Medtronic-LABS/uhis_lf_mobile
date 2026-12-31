/// Where one cell sits on the straightened card image, in that image's pixels. Pure data so the overlay can be drawn and tested
/// without OpenCV.
class CellBox {
  final int x, y, w, h;
  const CellBox(this.x, this.y, this.w, this.h);
}
