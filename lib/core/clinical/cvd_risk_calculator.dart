import 'dart:convert';

import 'package:flutter/services.dart';

/// One row of Spice's WHO non-lab CVD risk chart: an age band, sex and
/// smoker status, with the score for each BMI / systolic BP band.
class CvdRiskModel {
  const CvdRiskModel({
    required this.age,
    required this.isSmoker,
    required this.gender,
    required this.riskFactors,
  });

  factory CvdRiskModel.fromJson(Map<String, dynamic> j) => CvdRiskModel(
        age: j['age']?.toString() ?? '',
        isSmoker: j['is_smoker'] == true,
        gender: j['gender']?.toString() ?? '',
        riskFactors: [
          for (final f in (j['risk_factors'] as List? ?? const []))
            if (f is Map) CvdRiskFactor.fromJson(f.cast<String, dynamic>()),
        ],
      );

  /// e.g. "40-44".
  final String age;
  final bool isSmoker;

  /// "Male" / "Female".
  final String gender;
  final List<CvdRiskFactor> riskFactors;
}

class CvdRiskFactor {
  const CvdRiskFactor({
    required this.bmi,
    required this.sbp,
    required this.riskLevel,
    required this.riskScore,
  });

  factory CvdRiskFactor.fromJson(Map<String, dynamic> j) => CvdRiskFactor(
        bmi: j['bmi']?.toString() ?? '',
        sbp: j['sbp']?.toString() ?? '',
        riskLevel: j['risk_level']?.toString() ?? '',
        riskScore: int.tryParse(j['risk_score']?.toString() ?? '') ?? 0,
      );

  /// e.g. "<20", "20-24.99", ">=35".
  final String bmi;

  /// e.g. "<120", "140-159", ">=180".
  final String sbp;
  final String riskLevel;
  final int riskScore;
}

class CvdRiskResult {
  const CvdRiskResult({required this.score, required this.level});

  final int score;
  final String level;

  /// Spice `"${riskScore}% - ${riskLevel}"`, e.g. "8% - Low risk".
  String get display => '$score% - $level';
}

/// Port of Spice `CVDRiskCalculator` (common/CVDRiskCalculator.kt), which
/// Spice's NCD assessment runs before save and writes to the `ncd` map as
/// `cvdRiskScore`, `cvdRiskLevel` and `cvdRiskScoreDisplay`.
///
/// The chart is the backend's `risk_algorithm.non_lab` (static-data
/// meta-data "RiskAlgorithm"), bundled in assets/clinical/: the backend
/// seeds one global chart and it has not changed between releases. Source:
/// user-service migration V2026_12_03_000__NCD_CVD_RISK_ALGORITHM.sql
/// (same as V2026_03_12_000). Re-copy it if a later migration changes it.
abstract final class CvdRiskCalculator {
  CvdRiskCalculator._();

  static const assetPath = 'assets/clinical/cvd_risk_algorithm.json';

  static List<CvdRiskModel>? _cached;

  /// The bundled chart, parsed once.
  static Future<List<CvdRiskModel>> loadTable([AssetBundle? bundle]) async {
    final cached = _cached;
    if (cached != null) return cached;
    final raw = await (bundle ?? rootBundle).loadString(assetPath);
    return _cached = parseTable(raw);
  }

  static List<CvdRiskModel> parseTable(String raw) {
    final decoded = jsonDecode(raw);
    final rows = decoded is Map ? decoded['non_lab'] : null;
    if (rows is! List) return const [];
    return [
      for (final r in rows)
        if (r is Map) CvdRiskModel.fromJson(r.cast<String, dynamic>()),
    ];
  }

  /// Spice `calculateRiskFactor`: null when the chart is empty, or age,
  /// BMI or average systolic is missing, or no band matches.
  ///
  /// Also null when sex is unknown, BMI or systolic is not positive, or the
  /// date of birth is after [now]. Spice's ncd.json needs weight >= 10 kg
  /// and height >= 50 cm, so it never scores such inputs.
  ///
  /// Unknown smoking status ([isSmoker] null) scores as a non-smoker, as
  /// Spice does (`isRegularSmoker ?: false`). Spice hides the smoking
  /// question from the 2nd NCD visit on, so every follow-up is scored
  /// this way.
  static CvdRiskResult? calculate({
    required List<CvdRiskModel> table,
    required DateTime? dateOfBirth,
    required String? gender,
    required double? bmi,
    required int? avgSystolic,
    required bool? isSmoker,
    DateTime? now,
  }) {
    if (table.isEmpty || dateOfBirth == null) return null;
    final smoker = isSmoker ?? false;
    if (bmi == null || avgSystolic == null) return null;
    if (bmi <= 0 || avgSystolic <= 0) return null;
    final today = now ?? DateTime.now();
    if (dateOfBirth.isAfter(today)) return null;
    // Unknown sex: no score rather than the male rows by default.
    final sex = chartSex(gender);
    if (sex == null) return null;
    final age = completedYears(dateOfBirth, today);
    final model = _matchingModel(table, age, sex, smoker);
    if (model == null) return null;
    for (final f in model.riskFactors) {
      if (_inBand(f.bmi, bmi) && _inBand(f.sbp, avgSystolic.toDouble())) {
        return CvdRiskResult(score: f.riskScore, level: f.riskLevel);
      }
    }
    return null;
  }

  /// Spice `DateUtils.getV2YearMonthAndWeek(dob).years`.
  static int completedYears(DateTime dob, DateTime now) {
    var years = now.year - dob.year;
    if (now.month < dob.month ||
        (now.month == dob.month && now.day < dob.day)) {
      years--;
    }
    return years;
  }

  /// The chart's sex for a stored [gender]: `female` for `Female` or the
  /// short `F` (as the rest of the app reads it), otherwise `male` (Spice
  /// `normalizeGender`: anything but female). Null when no gender is
  /// known, so no score is given rather than a guessed one.
  static String? chartSex(String? gender) {
    final g = gender?.trim().toLowerCase();
    if (g == null || g.isEmpty) return null;
    return g == 'female' || g == 'f' ? 'female' : 'male';
  }

  /// Spice `findMatchingModel`: same smoker status and [sex], the band
  /// holding [age], else the nearest band.
  static CvdRiskModel? _matchingModel(
    List<CvdRiskModel> table,
    int age,
    String sex,
    bool isSmoker,
  ) {
    final candidates = [
      for (final m in table)
        if (m.isSmoker == isSmoker && m.gender.toLowerCase() == sex) m,
    ];
    if (candidates.isEmpty) return null;
    for (final m in candidates) {
      if (_ageDistance(age, m.age) == 0) return m;
    }
    CvdRiskModel? nearest;
    var best = double.infinity;
    for (final m in candidates) {
      final d = _ageDistance(age, m.age);
      if (d < best) {
        best = d;
        nearest = m;
      }
    }
    return nearest;
  }

  static double _ageDistance(int age, String band) {
    final parts = band.split('-');
    if (parts.length != 2) return double.infinity;
    final min = double.tryParse(parts[0].trim());
    final max = double.tryParse(parts[1].trim());
    if (min == null || max == null) return double.infinity;
    if (age < min) return min - age;
    if (age > max) return age - max;
    return 0;
  }

  /// Spice `checkBMIValue` / `checkSystolicBPValue`: ">=x", "<=x", ">x",
  /// "<x" or an inclusive "min-max" range.
  static bool _inBand(String band, double value) {
    final b = band.trim();
    double? n(String s) => double.tryParse(s.trim());
    if (b.startsWith('>=')) return _cmp(n(b.substring(2)), (x) => value >= x);
    if (b.startsWith('<=')) return _cmp(n(b.substring(2)), (x) => value <= x);
    if (b.startsWith('>')) return _cmp(n(b.substring(1)), (x) => value > x);
    if (b.startsWith('<')) return _cmp(n(b.substring(1)), (x) => value < x);
    final parts = b.split('-');
    if (parts.length != 2) return false;
    final min = n(parts[0]);
    final max = n(parts[1]);
    if (min == null || max == null) return false;
    return value >= min && value <= max;
  }

  static bool _cmp(double? limit, bool Function(double) test) =>
      limit != null && test(limit);
}
