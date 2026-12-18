import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/clinical/cvd_risk_calculator.dart';
import 'package:uhis_next/features/visit/forms/unified_payload_mapper.dart';

import '../../../helpers/fake_form_deps.dart';

/// PR #816 review: a BMI left over from cleared measurements must not be
/// sent, or scored for CVD risk.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('clearing weight drops the BMI and the CVD score', () async {
    final table = await CvdRiskCalculator.loadTable();
    final n = buildTestNotifier(draftDao: FakeAssessmentDraftDao())
      ..updateField('height', 160)
      ..updateField('weight', 60)
      ..updateField('systolic', 145)
      ..updateField('diastolic', 90);
    expect(n.data.getValue('bmi'), 23.44);

    n.updateField('weight', null);
    expect(n.data.getValue('bmi'), isNull);

    final ncd = UnifiedPayloadMapper.decompose(
      n.data,
      {'ncd'},
      cvdRiskTable: table,
      memberDateOfBirth: DateTime(1974, 6, 1),
      memberGender: 'Male',
    ).single.details;
    final flat = ncd.toString();
    expect(flat.contains('bmi:'), isFalse, reason: flat);
    expect(flat.contains('cvdRiskScore'), isFalse, reason: flat);
  });
}
