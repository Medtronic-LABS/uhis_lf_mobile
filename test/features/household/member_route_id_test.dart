import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/household/member_route_id.dart';

void main() {
  group('memberRouteId', () {
    test('prefers the local member id over the national patient id', () {
      expect(memberRouteId(localId: '382', patientId: '06401932853901'), '382');
    });

    test('falls back to the national patient id when there is no local id', () {
      expect(memberRouteId(localId: null, patientId: '06401932853901'),
          '06401932853901');
      expect(memberRouteId(localId: '  ', patientId: '06401932853901'),
          '06401932853901');
    });

    test('returns null when neither id is usable', () {
      expect(memberRouteId(localId: '', patientId: null), isNull);
    });
  });
}
