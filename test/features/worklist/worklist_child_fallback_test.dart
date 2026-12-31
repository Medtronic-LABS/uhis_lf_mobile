import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/models/patient.dart';
import 'package:uhis_next/core/models/programme.dart';
import 'package:uhis_next/features/worklist/worklist_repository.dart';

// LEAP-298: a child enrolled on this phone has no programme until sync, so
// Home (which skips patients with none) treats an under-5 as IMCI.
void main() {
  final now = DateTime.now();
  String dobYearsAgo(int years) =>
      DateTime(now.year - years, now.month, now.day).toIso8601String();
  Patient patient({String? dob, int? age}) =>
      Patient(id: 'p1', dob: dob, age: age, rawJson: '{}');
  Set<Programme> resolve(Patient p, [Set<Programme>? stored]) =>
      WorklistRepository.programmesOrChildFallback(p, stored);

  test('under 5 with no programme counts as IMCI', () {
    final baby = patient(
      dob: DateTime(now.year, now.month - 4, now.day).toIso8601String(),
    );
    expect(resolve(baby), {Programme.imci});
    expect(resolve(baby, const {}), {Programme.imci});
    expect(resolve(patient(dob: dobYearsAgo(4))), {Programme.imci});
  });

  test('5 and over, or no age at all: still no programme', () {
    expect(resolve(patient(dob: dobYearsAgo(5))), isEmpty);
    expect(resolve(patient(dob: dobYearsAgo(30))), isEmpty);
    expect(resolve(patient()), isEmpty);
  });

  test('stored programmes are kept as they are', () {
    expect(
      resolve(patient(dob: dobYearsAgo(2)), const {Programme.epi}),
      {Programme.epi},
    );
  });

  test('stored age is used when there is no date of birth', () {
    expect(resolve(patient(age: 3)), {Programme.imci});
    expect(resolve(patient(age: 6)), isEmpty);
  });
}
