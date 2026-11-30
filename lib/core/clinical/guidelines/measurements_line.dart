/// The WhatsApp measurements line built from the visit's values, mirroring
/// the server's `measurements_line.py`. Pure Dart: no Flutter, no I/O.
///
/// Input types are defined here, not taken from `features/visit/naba`, so
/// `core/` does not import `features/` (and the app's NabaVitalSnapshot has
/// no respiratory rate).
library;

import 'dart:typed_data';

class MeasurementVitals {
  const MeasurementVitals({
    this.bloodPressureSystolic,
    this.bloodPressureDiastolic,
    this.weight,
    this.temperature,
    this.heartRate,
    this.spO2,
    this.respiratoryRate,
  });

  final num? bloodPressureSystolic;
  final num? bloodPressureDiastolic;
  final num? weight;
  final num? temperature;
  final num? heartRate;
  final num? spO2;
  final num? respiratoryRate;
}

class MeasurementLab {
  const MeasurementLab({required this.name, required this.value, this.unit});

  final String name;
  final String value;
  final String? unit;
}

/// Opens the line (rule 7's own wording).
const measurementsLinePrefix = 'আজকের পরিমাপ:';

typedef _Bounds = (double, double);

// Plausible ranges. DUPLICATE the server's field_units / visit_comparison
// bounds; they reject data-entry faults, never unusual real readings.
const _systolic = (50.0, 300.0);
const _diastolic = (30.0, 200.0);
const _weight = (1.0, 250.0);
const _heartRate = (20.0, 250.0);
const _temperature = (30.0, 45.0);
const _spO2 = (50.0, 100.0);
const _respiratoryRate = (5.0, 80.0);

const _haemoglobinBounds = (2.0, 25.0);
const _hba1cBounds = (3.0, 20.0);
const _glucoseBoundsByUnit = <String, _Bounds>{
  'mmol/l': (1.0, 50.0),
  'mg/dl': (18.0, 900.0),
};

const _haemoglobinLabel = 'হিমোগ্লোবিন';
const _hba1cLabel = 'HbA1c';
const _fastingGlucoseLabel = 'খালি পেটে রক্তে শর্করা';
const _glucoseLabel = 'রক্তে শর্করা';

final _labPatterns = <(RegExp, String)>[
  (RegExp('hba1c', caseSensitive: false), _hba1cLabel),
  (RegExp(r'h(a)?emoglobin|\bhb\b', caseSensitive: false), _haemoglobinLabel),
  (
    RegExp(r'glucose.*(fasting|\bfbs\b)', caseSensitive: false),
    _fastingGlucoseLabel,
  ),
  (RegExp('glucose', caseSensitive: false), _glucoseLabel),
];

/// The measurements line, or null when nothing usable was measured.
String? buildMeasurementsLine(
  MeasurementVitals? vitals,
  Iterable<MeasurementLab> labs,
) {
  final parts = <String>[];
  if (vitals != null) {
    final systolic = _usable(vitals.bloodPressureSystolic, _systolic);
    final diastolic = _usable(vitals.bloodPressureDiastolic, _diastolic);
    if (systolic != null && diastolic != null) {
      parts.add(
        'রক্তচাপ ${_format(systolic, 0)}/${_format(diastolic, 0)} mmHg',
      );
    }
    void add(num? raw, _Bounds? bounds, String label, String unit, int dp) {
      final value = _usable(raw, bounds);
      if (value != null) parts.add('$label ${_format(value, dp)}$unit');
    }

    add(vitals.weight, _weight, 'ওজন', ' কেজি', 1);
    add(vitals.temperature, _temperature, 'তাপমাত্রা', '°C', 1);
    add(vitals.heartRate, _heartRate, 'নাড়ি', '/মিনিট', 0);
    add(vitals.spO2, _spO2, 'অক্সিজেন (SpO2)', '%', 0);
    add(vitals.respiratoryRate, _respiratoryRate, 'শ্বাসের হার', '/মিনিট', 0);
  }
  final seen = <String>{};
  for (final lab in labs) {
    final found = _labPart(lab);
    if (found != null && seen.add(found.$1)) parts.add(found.$2);
  }
  if (parts.isEmpty) return null;
  return '$measurementsLinePrefix ${parts.join(', ')}';
}

/// [raw] as a double when it is a real, in-range measurement. Zero or
/// negative is the client's "not measured" placeholder.
double? _usable(num? raw, _Bounds? bounds) {
  if (raw == null) return null;
  final value = raw.toDouble();
  if (!value.isFinite || value <= 0) return null;
  if (bounds != null && (value < bounds.$1 || value > bounds.$2)) return null;
  return value;
}

(String, String)? _labPart(MeasurementLab lab) {
  final unit = (lab.unit ?? '').trim();
  if (unit.isEmpty) return null;
  String? label;
  for (final (pattern, candidate) in _labPatterns) {
    if (pattern.hasMatch(lab.name)) {
      label = candidate;
      break;
    }
  }
  if (label == null) return null;
  final value = double.tryParse(lab.value.trim());
  if (value == null || !value.isFinite) return null;
  final _Bounds? bounds = switch (label) {
    _haemoglobinLabel => _haemoglobinBounds,
    _hba1cLabel => _hba1cBounds,
    _ => _glucoseBoundsByUnit[unit.toLowerCase()],
  };
  if (bounds == null || value < bounds.$1 || value > bounds.$2) return null;
  final separator = unit.startsWith('%') ? '' : ' ';
  return (label, '$label ${_format(value, 1)}$separator$unit');
}

/// [value] to [decimals] places, rounding half to even on the exact binary
/// value, as Python's `round()` and `format(v, '.Nf')` do. [value] must be
/// finite and positive.
///
/// This code must stay dart2js-safe: read the IEEE-754 bits as two 32-bit
/// halves, never `getUint64` or int shifts beyond 32 bits.
String _format(double value, int decimals) {
  final bits = ByteData(8)..setFloat64(0, value);
  final hi = bits.getUint32(0);
  final lo = bits.getUint32(4);
  final exponentBits = (hi >> 20) & 0x7ff;
  var mantissa = (BigInt.from(hi & 0xfffff) << 32) | BigInt.from(lo);
  if (exponentBits != 0) mantissa |= BigInt.one << 52;
  final shift = (exponentBits == 0 ? 1 : exponentBits) - 1075;
  final scale = BigInt.from(10).pow(decimals);
  final BigInt scaled;
  if (shift >= 0) {
    scaled = _scaleExactInteger(mantissa, shift, scale);
  } else {
    scaled = _scaleRoundHalfEven(mantissa, -shift, scale);
  }
  final digits = scaled.toString().padLeft(decimals + 1, '0');
  if (decimals == 0) return digits;
  final split = digits.length - decimals;
  return '${digits.substring(0, split)}.${digits.substring(split)}';
}

/// `mantissa * 2^shift * scale`: the value is a whole number, nothing to round.
BigInt _scaleExactInteger(BigInt mantissa, int shift, BigInt scale) =>
    (mantissa << shift) * scale;

/// `mantissa / 2^halvings * scale`, rounded half to even.
BigInt _scaleRoundHalfEven(BigInt mantissa, int halvings, BigInt scale) {
  final numerator = mantissa * scale;
  final denominator = BigInt.one << halvings;
  var quotient = numerator ~/ denominator;
  final twiceRemainder = (numerator % denominator) * BigInt.two;
  final cmp = twiceRemainder.compareTo(denominator);
  if (cmp > 0 || (cmp == 0 && quotient.isOdd)) quotient += BigInt.one;
  return quotient;
}
