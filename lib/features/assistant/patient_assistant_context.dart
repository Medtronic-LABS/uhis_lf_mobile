/// Clinical history for the patient-scoped assistant's `patientContext`
/// payload: per-visit summaries (`recentEncounters`) and the child vaccine
/// schedule (`immunisations`).
///
/// Pure Dart: no DB, no Flutter. The backend (spice_next_ai `assistant.py`)
/// forwards `recentEncounters` entries unfiltered and allowlists the
/// `immunisations` item fields, so a key added here reaches the model only if
/// it is a `recentEncounters` field or is also in that allowlist.
library;

import '../../core/clinical/assessment_raw_normalizer.dart';
import '../../core/risk/pregnancy_outcome_status.dart';
import '../patient/member_detail_repository.dart';
import '../visit/immunisation/epi_schedule_engine.dart';

abstract final class PatientAssistantContext {
  /// The newest visits always sent, whatever their programme.
  static const int recentVisitCount = 5;

  /// Nested form groups whose fields are lifted to the top level, in order.
  /// `pregnancyOutcome` comes before `deliveryOutcomes` / `abortion` because
  /// lifting it is what brings those two up.
  static const List<String> _liftedGroups = [
    'eyeCare',
    'eye_care',
    'cataract',
    'pregnancyOutcome',
    'deliveryOutcomes',
    'abortion',
  ];

  /// Summary key -> raw keys tried in order (first non-empty wins).
  static const List<(String, List<String>)> _fields = [
    // Vitals
    ('bp', ['bp']),
    ('bloodGlucose', ['bg']),
    ('glucoseType', ['bgType']),
    ('hemoglobin', ['hemoglobin']),
    ('weight', ['weight']),
    ('height', ['height']),
    ('bmi', ['bmi']),
    // Pregnancy profile (PW registration): dating and obstetric history
    ('lmp', [
      'lmp',
      'lmpDate',
      'lastMenstrualPeriod',
      'lastMenstrualPeriodDate',
    ]),
    ('edd', ['edd', 'EDD', 'eddDate', 'estimatedDeliveryDate']),
    // gestationalAge: synced history and the ANC payload; gestationalWeeks:
    // the stored ANC form. The PW form's gestationalWeek is display-only.
    ('gestationalWeeks', [
      'gestationalAge',
      'gestationalWeeks',
      'gestationalWeek',
    ]),
    ('gravida', ['gravida']),
    ('parity', ['parity']),
    ('livingChildren', ['livingChildren', 'numberOfLivingChildren']),
    // ANC / PW obstetric
    ('ancVisitNumber', ['ancVisitNumber']),
    ('pncVisitNumber', ['pncVisitNumber']),
    ('fundalHeight', ['fundalHeight']),
    ('dangerSigns', ['dangerSignsDuringPregnancy']),
    ('highRisk', ['highRiskPregnantWoman']),
    // Pregnancy outcome / delivery
    ('pregnancyOutcome', ['deliveryOutcome']),
    ('modeOfDelivery', ['modeOfDelivery']),
    ('dateOfDelivery', ['dateOfDelivery', 'deliveryDate']),
    ('placeOfDelivery', ['placeOfDelivery']),
    ('liveBirths', ['liveBirthNumbers']),
    ('stillbirths', ['stillbirthNumbers']),
    ('deliveryComplications', ['anyComplicationsDuringDelivery']),
    ('complicationsDuringDelivery', ['complicationsDuringDelivery']),
    ('typeOfAbortion', ['typeOfAbortion']),
    // Eye care / cataract
    ('eyeTestOutcome', ['eyeTestOutcomes', 'eyeTestOutcome']),
    ('eyeDisease', ['eyeDisease']),
    ('glassPower', ['glassPower']),
    ('glassesSold', ['haveTheGlassesBeenSold']),
    ('typeOfGlass', ['typeOfGlass']),
    ('typeOfFrame', ['typeOfFrame']),
    ('firstTimeGlassesUser', ['firstTimeUser']),
    ('referredForOperation', ['patientReferredForOperation']),
    ('operationName', ['operationName']),
    ('postCataractSurgery', ['pseudophakiaPostCataractSurgery']),
    // NCD
    ('diagnosis', ['confirmDiagnosis']),
    ('symptoms', ['ncdSymptoms']),
    ('takingNcdMedication', ['ncdSymptomsMedication']),
    ('cvdRisk', ['cvdRisk']),
    // NCD history conditions (Yes / No), shown on the visit detail sheet
    ('heartAttack', ['heartAttack']),
    ('stroke', ['stroke']),
    ('kidneyDisease', ['kidneyDisease']),
    ('copd', ['copd']),
    // Any programme
    ('referredTo', ['referralFacilityType', 'referPlace']),
    ('followUpDate', ['followUpVisit']),
  ];

  /// Summary keys whose values are dates, sent as `yyyy-MM-dd`.
  static const Set<String> _dateKeys = {'lmp', 'edd'};

  /// The visits to summarise from [newestFirst]: the newest
  /// [recentVisitCount], plus the newest visit of every other visit type, so
  /// an older eye-care or delivery visit is not crowded out by recent ones.
  /// Keeps newest-first order.
  static List<MemberAssessment> selectEncounters(
    List<MemberAssessment> newestFirst,
  ) {
    final seenTypes = <String>{};
    final out = <MemberAssessment>[];
    for (var i = 0; i < newestFirst.length; i++) {
      final a = newestFirst[i];
      final isNewType = seenTypes.add(_typeKey(a.type));
      if (i < recentVisitCount || isNewType) out.add(a);
    }
    return out;
  }

  /// One visit's clinical fields, with only the keys that have a value.
  static Map<String, dynamic> encounterSummary(MemberAssessment a) {
    final raw = _liftGroups(normalizeAssessmentRaw(a.rawJson));
    final summary = <String, dynamic>{
      'date': _isoDate(a.date),
      'type': a.type,
      if (a.status != null) 'status': a.status,
    };
    for (final (key, rawKeys) in _fields) {
      final value = _firstValue(raw, rawKeys);
      if (value != null) {
        summary[key] = _dateKeys.contains(key) ? _asDate(value) : value;
      }
    }
    final outcome = _outcomeStatus(raw);
    if (outcome.isNotEmpty) summary['deliveryOutcomeStatus'] = outcome;
    return summary;
  }

  /// Every scheduled vaccine with its status, in schedule order.
  static List<Map<String, dynamic>> immunisations(
    List<VaccineMilestone> milestones,
  ) =>
      [
        for (final m in milestones)
          for (final v in m.vaccines)
            {
              'vaccine': v.display,
              'status': v.status.name,
              if (v.isOverdue) 'overdue': true,
              'scheduledDate': _isoDate(v.scheduledDate),
              if (v.givenDate != null) 'givenDate': _isoDate(v.givenDate!),
              'missedReason': ?_nonEmpty(v.missedReason),
              'referredTo': ?_nonEmpty(v.referralFacility),
            },
      ];

  static Map<String, dynamic> _liftGroups(Map<String, dynamic> raw) {
    final out = Map<String, dynamic>.from(raw);
    for (final group in _liftedGroups) {
      final sub = out[group];
      if (sub is! Map) continue;
      for (final e in sub.entries) {
        out.putIfAbsent(e.key.toString(), () => e.value);
      }
    }
    return out;
  }

  /// Delivery status tokens (e.g. NORMAL_DELIVERY, LIVE_BIRTH), only for a
  /// visit that carries a delivery-outcome or abortion group.
  static List<String> _outcomeStatus(Map<String, dynamic> raw) {
    final delivery = raw['deliveryOutcomes'];
    final abortion = raw['abortion'];
    if (delivery is! Map && abortion is! Map) return const [];
    // Only the groups the status reader looks at: it treats the mere presence
    // of an `abortion` key as an abortion, so a null one must not reach it.
    return PregnancyOutcomeStatus.status({
      if (abortion is Map) 'abortion': abortion,
      if (delivery is Map) 'deliveryOutcomes': delivery,
      'newbornDetails': raw['newbornDetails'],
    });
  }

  static String? _firstValue(Map<String, dynamic> raw, List<String> keys) {
    for (final k in keys) {
      final value = _nonEmpty(assessmentRawString(raw[k]));
      if (value != null) return value;
    }
    return null;
  }

  static String? _nonEmpty(String? s) {
    final trimmed = s?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  /// [value] as `yyyy-MM-dd` when it is an ISO date(-time) or epoch
  /// milliseconds; otherwise unchanged, so an unknown format still reaches
  /// the assistant as stored.
  static String _asDate(String value) {
    final iso = RegExp(r'^\d{4}-\d{2}-\d{2}').firstMatch(value);
    if (iso != null) return iso.group(0)!;
    final ms = int.tryParse(value);
    if (ms != null && ms > 100000000000) {
      return _isoDate(DateTime.fromMillisecondsSinceEpoch(ms));
    }
    return value;
  }

  static String _typeKey(String type) =>
      type.toUpperCase().replaceAll(RegExp(r'[\s_-]+'), '');

  static String _isoDate(DateTime d) => d.toIso8601String().split('T').first;
}
