/// Plausibility check for the photo -> template homography found by RANSAC.
///
/// Inlier count alone can be fooled: a blank or textured image can produce a collapsed homography that still
/// "explains" 50+ matches (seen in banglahandwriting/studio/idtest.py: two non-card images scored 55 inliers against
/// the ANC template, floor 40). A real card photo maps to a convex, upright quadrilateral of sane size.
///
/// Pure Dart on purpose (no OpenCV types) so it can be tested outside the Flutter native-asset build.
library;

/// Returns null when the homography is plausible, otherwise a short reason.
///
/// [h] maps photo pixels to template pixels (row-major 3x3). [photoW]/[photoH] are the size of the image the
/// matches were found in; [templateW]/[templateH] the size of the template image they were matched against.
/// The mapped photo outline must be convex, not mirrored, and cover between [minAreaRatio] and [maxAreaRatio]
/// times the template area (a photo normally shows the card plus some table, so it maps to more than 1x).
String? homographyProblem(
  List<List<double>> h,
  double photoW,
  double photoH,
  double templateW,
  double templateH, {
  double minAreaRatio = 0.2,
  double maxAreaRatio = 10.0,
}) {
  final corners = [
    [0.0, 0.0],
    [photoW, 0.0],
    [photoW, photoH],
    [0.0, photoH],
  ];
  final quad = <List<double>>[];
  var wPositive = 0;
  for (final c in corners) {
    final w = h[2][0] * c[0] + h[2][1] * c[1] + h[2][2];
    if (w.abs() < 1e-9) return 'degenerate (corner at infinity)';
    if (w > 0) wPositive++;
    quad.add([
      (h[0][0] * c[0] + h[0][1] * c[1] + h[0][2]) / w,
      (h[1][0] * c[0] + h[1][1] * c[1] + h[1][2]) / w,
    ]);
  }
  if (wPositive != 0 && wPositive != 4) return 'folded (photo plane crosses the horizon)';
  for (final p in quad) {
    if (p[0].isNaN || p[1].isNaN || p[0].isInfinite || p[1].isInfinite) return 'degenerate (non-finite corner)';
  }
  final cross = <double>[
    for (var i = 0; i < 4; i++)
      (quad[(i + 1) % 4][0] - quad[i][0]) * (quad[(i + 2) % 4][1] - quad[(i + 1) % 4][1]) -
          (quad[(i + 1) % 4][1] - quad[i][1]) * (quad[(i + 2) % 4][0] - quad[(i + 1) % 4][0]),
  ];
  final allPos = cross.every((c) => c > 0), allNeg = cross.every((c) => c < 0);
  if (!allPos && !allNeg) return 'not convex';
  if (allNeg) return 'mirrored';
  var area = 0.0;
  for (var i = 0; i < 4; i++) {
    area += quad[i][0] * quad[(i + 1) % 4][1] - quad[(i + 1) % 4][0] * quad[i][1];
  }
  final ratio = area.abs() / 2 / (templateW * templateH);
  if (ratio < minAreaRatio || ratio > maxAreaRatio) return 'implausible size (${ratio.toStringAsFixed(2)}x the template)';
  return null;
}
