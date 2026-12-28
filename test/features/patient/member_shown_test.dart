import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/db/member_dao.dart';
import 'package:uhis_next/features/patient/member_shown.dart';

/// Which saved member a details page may offer Edit for (LEAP-305/325).
void main() {
  HouseholdMemberEntity member({
    String id = '12',
    String? patientId,
    String? fhirId,
  }) =>
      HouseholdMemberEntity(
        id: id,
        name: 'Rahim',
        patientId: patientId,
        fhirId: fhirId,
        syncStatus: 'Success',
      );

  test('opened by its patient id (household page, Home)', () {
    expect(isMemberShown(member(patientId: '9001'), '9001'), isTrue);
  });

  test('opened by its FHIR id', () {
    expect(isMemberShown(member(fhirId: '77'), '77'), isTrue);
  });

  test('opened by its local id while it has no patient id', () {
    expect(isMemberShown(member(), '12'), isTrue);
  });

  test('LEAP-325: the Members list opens a member that has a patient id by '
      'its local id, and passes that patient id', () {
    expect(
      isMemberShown(
        member(patientId: '9001'),
        '12',
        callerPatientId: '9001',
      ),
      isTrue,
    );
  });

  test("search's server id equal to another member's local id is not that "
      'member', () {
    // Search opens a member that isn't on this phone by its server id 12,
    // and passes it as the patient id; local row 12 is someone else.
    expect(
      isMemberShown(
        member(patientId: '9001'),
        '12',
        callerPatientId: '12',
      ),
      isFalse,
    );
  });

  test('a local-id match with no patient id from the caller is not enough '
      'once the member has one', () {
    expect(isMemberShown(member(patientId: '9001'), '12'), isFalse);
  });

  test('a different member is never shown', () {
    expect(
      isMemberShown(member(patientId: '9001'), '13', callerPatientId: '9001'),
      isFalse,
    );
  });
}
