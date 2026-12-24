import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/household/enrollment/enrollment_controller.dart';
import 'package:uhis_next/features/household/enrollment/models/household_enrollment_models.dart';

/// LEAP-306 — QR codes held by members of a new household that are not
/// saved yet (the members table cannot see them before Submit).
void main() {
  late EnrollmentController controller;

  void setHead({String? qrCode}) => controller.updateHead(
        name: 'Karim',
        age: 40,
        gender: 'Male',
        dateOfBirth: '1986-01-01',
        idType: 'NID',
        maritalStatus: 'Married',
        disabilityStatus: 'No',
        qrCode: qrCode,
      );

  HouseholdMember member({String? qrCode}) => HouseholdMember(
        name: 'Rahima',
        age: 30,
        gender: 'Female',
        dateOfBirth: '1996-01-01',
        idType: 'NID',
        maritalStatus: 'Married',
        disabilityStatus: 'No',
        relationshipToHead: 'Other',
        qrCode: qrCode,
      );

  setUp(() async {
    controller = EnrollmentController();
    await controller.initializeHousehold(
      healthWorkerId: '1',
      villageId: '5',
    );
  });

  test("the head's code counts for the members added after it", () {
    setHead(qrCode: 'QR-1');
    expect(controller.qrCodeInBatch('QR-1'), isTrue);
    expect(controller.qrCodeInBatch(' QR-1 '), isTrue);
    expect(controller.qrCodeInBatch('QR-2'), isFalse);
  });

  test("the head form does not clash with the head's own code", () {
    setHead(qrCode: 'QR-1');
    expect(controller.qrCodeInBatch('QR-1', includeHead: false), isFalse);
  });

  test('an added member holding the code counts on either form', () {
    setHead();
    controller.addMember(member(qrCode: 'QR-7'));
    expect(controller.qrCodeInBatch('QR-7'), isTrue);
    expect(controller.qrCodeInBatch('QR-7', includeHead: false), isTrue);
  });

  test('no code or members without one never clash', () {
    setHead();
    controller.addMember(member());
    expect(controller.qrCodeInBatch(''), isFalse);
    expect(controller.qrCodeInBatch('QR-1'), isFalse);
  });
}
