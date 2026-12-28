import 'package:flutter/foundation.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/analytics/analytics_events.dart';
import '../../../core/config/app_config.dart';
import '../../../core/db/member_assessment_history_dao.dart';

typedef _Decision = ({String result, String reason});

/// Decides whether the SK must rate this visit's counselling message.
///
/// Anything unknown or failing means not required, so the SK is never trapped.
/// Only the decision and its reason are logged: no ids or totals, and no
/// exception text, which can carry query arguments.
class CounsellingRatingGate {
  CounsellingRatingGate({
    required MemberAssessmentHistoryDao history,
    required Future<String?> Function() userFhirId,
    int? everyNth,
    bool? captureEnabled,
  }) : _history = history,
       _userFhirId = userFhirId,
       _everyNth = everyNth ?? AppConfig.counsellingRatingEveryNth,
       _captureEnabled =
           captureEnabled ?? AppConfig.visitContentTelemetryEnabled;

  final MemberAssessmentHistoryDao _history;
  final Future<String?> Function() _userFhirId;
  final int _everyNth;
  final bool _captureEnabled;

  /// Whether the SK already had a visit with [patientId] today, or null when
  /// unknown or the feature is off. Read it before this visit saves anything.
  Future<bool?> hadVisitToday(String patientId) async {
    if (_offReason != null) return null;
    try {
      final practitionerId = await _practitionerId();
      if (practitionerId == null) return null;
      return await _history.hasOwnVisitToday(
        practitionerId: practitionerId,
        patientId: patientId,
      );
    } on Object catch (e) {
      debugPrint('[RatingGate] visit today read failed: ${e.runtimeType}');
      return null;
    }
  }

  /// Whether a rating is required for [visitId] with [patientId].
  /// [hadVisitToday] is what [CounsellingRatingGate.hadVisitToday] returned
  /// when the visit opened.
  Future<bool> isDue(
    String visitId, {
    required String patientId,
    required bool? hadVisitToday,
  }) async {
    final decision = await _decide(visitId, patientId, hadVisitToday);
    debugPrint('[RatingGate] ${decision.result}: ${decision.reason}');
    Analytics.event(AnalyticsEvent.ratingGate, {
      AnalyticsParam.result: decision.result,
      AnalyticsParam.reason: decision.reason,
    });
    return decision.result == AnalyticsValue.due;
  }

  Future<_Decision> _decide(
    String visitId,
    String patientId,
    bool? hadVisitToday,
  ) async {
    final offReason = _offReason;
    if (offReason != null) return _notDue(offReason);
    try {
      final practitionerId = await _practitionerId();
      if (practitionerId == null) {
        return _notDue(AnalyticsValue.noPractitioner);
      }
      if (hadVisitToday == null) return _failed(AnalyticsValue.todayUnknown);
      if (!await _history.isSavedOnDevice(visitId)) {
        return _notDue(AnalyticsValue.nothingSaved);
      }
      if (hadVisitToday) return _notDue(AnalyticsValue.visitedToday);
      // What this visit saved may not count, which leaves the total where an
      // earlier visit put it.
      if (!await _history.hasOwnVisitToday(
        practitionerId: practitionerId,
        patientId: patientId,
      )) {
        return _notDue(AnalyticsValue.noCountedVisit);
      }
      final total = await _history.countOwnVisits(
        practitionerId: practitionerId,
      );
      if (total <= 0 || total % _everyNth != 0) {
        return _notDue(AnalyticsValue.notNth);
      }
      return (result: AnalyticsValue.due, reason: AnalyticsValue.nth);
    } on Object catch (e) {
      debugPrint('[RatingGate] read failed: ${e.runtimeType}');
      return _failed(AnalyticsValue.error);
    }
  }

  /// Why no visit can need a rating on this build, or null when one can.
  String? get _offReason {
    if (_everyNth <= 0) return AnalyticsValue.off;
    if (!_captureEnabled) return AnalyticsValue.captureDisabled;
    return null;
  }

  Future<String?> _practitionerId() async {
    final id = (await _userFhirId())?.trim();
    return (id == null || id.isEmpty) ? null : id;
  }

  static _Decision _notDue(String reason) =>
      (result: AnalyticsValue.notDue, reason: reason);

  static _Decision _failed(String reason) =>
      (result: AnalyticsValue.failed, reason: reason);
}
