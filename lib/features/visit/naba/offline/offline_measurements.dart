import '../../../../core/clinical/guidelines/measurements_line.dart';
import '../naba_models.dart';

/// The visit's vitals and labs as the pure-Dart measurements-line inputs.
///
/// `currentVitals` wins; gaps are filled from each assessment's
/// `referralInputs`, as the server's `_fold_referral_inputs` does with its
/// `service.py _VITAL_ALIASES` key set mirrored below (glucose is
/// taken from labs only, never from the unit-less referral input).
({MeasurementVitals? vitals, List<MeasurementLab> labs}) offlineMeasurements(
  NabaRequest req,
) {
  final v = req.currentVitals;
  num? systolic = v?.bloodPressureSystolic;
  num? diastolic = v?.bloodPressureDiastolic;
  num? weight = v?.weight;
  num? temperature = v?.temperature;
  num? heartRate = v?.heartRate;
  final spO2 = v?.spO2;
  for (final a in req.assessments) {
    final inputs = a.referralInputs;
    systolic ??= _number(inputs['bloodPressureSystolic'] ?? inputs['systolic']);
    diastolic ??= _number(
      inputs['bloodPressureDiastolic'] ?? inputs['diastolic'],
    );
    weight ??= _number(inputs['weight']);
    temperature ??= _number(inputs['temperatureCelsius']);
    heartRate ??= _number(inputs['pulse']);
  }
  final any = [
    systolic,
    diastolic,
    weight,
    temperature,
    heartRate,
    spO2,
  ].any((x) => x != null);
  return (
    vitals: any
        ? MeasurementVitals(
            bloodPressureSystolic: systolic,
            bloodPressureDiastolic: diastolic,
            weight: weight,
            temperature: temperature,
            heartRate: heartRate,
            spO2: spO2,
          )
        : null,
    labs: [
      for (final l in req.labResults)
        MeasurementLab(name: l.name, value: l.value, unit: l.unit),
    ],
  );
}

num? _number(Object? v) =>
    v is num ? v : num.tryParse(v?.toString().trim() ?? '');
