/// ANC `encounter.customStatus` tokens + referred-reason wire strings, ported
/// from Android SPICE `AssessmentStatusGenerator` (ANC branch) and
/// `ReferralResultGenerator.calculateRMNCHReferralResult`.
abstract final class AncStatus {
  AncStatus._();

  /// PW registration's high-risk status (PwRiskFactors). An ANC visit
  /// never sends it — it reports [highRiskPwEmergency] /
  /// [highRiskPwNonEmergency] instead.
  static const String highRiskPw = 'HIGH_RISK_PW';
  static const String highRiskPwEmergency = 'HIGH_RISK_PW_EMERGENCY';
  static const String highRiskPwNonEmergency = 'HIGH_RISK_PW_NON_EMERGENCY';

  /// Any high-risk pregnancy status: PW's, or either ANC one (this device's
  /// or synced from UHIS Spice).
  static bool isHighRiskPw(String token) =>
      token == highRiskPw ||
      token == highRiskPwEmergency ||
      token == highRiskPwNonEmergency;
  static const String normalPregnancy = 'NORMAL_PREGNANCY';
  static const String gapsInAnc = 'GAPS_IN_ANC';

  /// Spice `LABEL_HIGH_RISK_PREGNANT_WOMAN` / `LABEL_GAPS_IN_ANC`.
  static const String reasonHighRisk = 'High risk pregnant woman';
  static const String reasonGaps = 'Gaps in ANC';

  /// Spice `RMNCH.ANC_VISIT_NO` — its trailing space plus the one
  /// `updateVisitCount` adds give `"ANC Visit  2"` (two spaces) on the wire.
  static const String visitLabelPrefix = 'ANC Visit ';

  /// Builds ANC customStatus from the mapper's (unwrapped) details map.
  ///
  /// Spice AssessmentStatusGenerator (ANC):
  /// - `HIGH_RISK_PW_EMERGENCY` when `summary.highRiskPregnantWoman` has
  ///   `URGENT`, else `HIGH_RISK_PW_NON_EMERGENCY` when it has `NON_URGENT`,
  ///   otherwise `NORMAL_PREGNANCY`
  /// - `GAPS_IN_ANC` when `summary.gapsInAnc` is present
  static List<String> status(Map<String, dynamic> details) {
    final summary = _summaryOf(details);
    final out = <String>[];
    final highRisk = summary?['highRiskPregnantWoman'];
    if (highRisk is Map && highRisk.containsKey('URGENT')) {
      out.add(highRiskPwEmergency);
    } else if (highRisk is Map && highRisk.containsKey('NON_URGENT')) {
      out.add(highRiskPwNonEmergency);
    } else {
      out.add(normalPregnancy);
    }
    final gaps = summary?['gapsInAnc'];
    if (gaps is List && gaps.isNotEmpty) {
      out.add(gapsInAnc);
    }
    return out;
  }

  /// Spice referredReasons for an ANC visit.
  ///
  /// - High risk and/or gaps → those labels, with ` - ANC Visit N` appended to
  ///   the last reason (Android `updateVisitCount`).
  /// - Neither → just `"ANC Visit N"` (still sent; patientStatus stays non-referred).
  static List<String> referredReasons({
    required bool hasHighRisk,
    required bool hasGaps,
    Object? visitNo,
  }) {
    final reasons = <String>[
      if (hasHighRisk) reasonHighRisk,
      if (hasGaps) reasonGaps,
    ];
    final visitInfo = visitNo == null || visitNo.toString().trim().isEmpty
        ? visitLabelPrefix.trim()
        : '$visitLabelPrefix $visitNo';
    if (reasons.isEmpty) return [visitInfo];
    reasons[reasons.length - 1] = '${reasons.last} - $visitInfo';
    return reasons;
  }

  static Map<String, dynamic>? _summaryOf(Map<String, dynamic> details) {
    final direct = details['summary'];
    if (direct is Map<String, dynamic>) return direct;
    if (direct is Map) return Map<String, dynamic>.from(direct);
    final nested = details['anc'];
    if (nested is Map) {
      final s = nested['summary'];
      if (s is Map<String, dynamic>) return s;
      if (s is Map) return Map<String, dynamic>.from(s);
    }
    return null;
  }
}
