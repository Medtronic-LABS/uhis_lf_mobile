import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/core/clinical/anc_conditions.dart';
import 'package:uhis_next/core/clinical/referral_evaluator.dart';

/// These strings travel to the backend as `referredReasons` / `gapsInAnc`,
/// so they must never change without a coordinated backend change.
void main() {
  test('emergency labels are pinned', () {
    expect(AncConditions.dangerSigns, 'Danger signs present');
    expect(AncConditions.suspectedPreEclampsia, 'Suspected pre-eclampsia');
    expect(AncConditions.highFever, 'High fever (≥102°F)');
    expect(AncConditions.abnormalFundalHeight, 'Abnormal fundal height');
    expect(AncConditions.abnormalPulse, 'Abnormal pulse');
    expect(AncConditions.severeAnaemia, 'Severe anaemia (Hb <8 g/dL)');
    expect(AncConditions.urinaryBilirubin, 'Urinary bilirubin present');
    expect(AncConditions.chronicIllnessUntreated, 'Chronic illness untreated');
    expect(AncConditions.abnormalWeightGain, 'Abnormal weight gain');
  });

  test('non-emergency labels are pinned', () {
    expect(AncConditions.highRiskAge, 'High-risk age (<18 or >35 years)');
    expect(AncConditions.highParity, 'High parity (>3 births)');
    expect(AncConditions.shortBirthSpacing, 'Birth spacing <2 years');
    expect(AncConditions.moderateAnaemia, 'Moderate anaemia (Hb 8–10 g/dL)');
    expect(AncConditions.mildAnaemia, 'Mild anaemia (Hb 10–11 g/dL)');
    expect(AncConditions.suspectedDiabetes, 'Suspected diabetes');
    expect(AncConditions.mildFever, 'Mild fever (100–101.9°F)');
    expect(AncConditions.lowHeight, 'Low height (<145 cm)');
    expect(AncConditions.lowWeight, 'Low weight (<45 kg)');
    expect(AncConditions.highBloodPressure, 'High blood pressure');
    expect(AncConditions.risingBpTrend,
        'Rising blood pressure trend across visits');
    expect(AncConditions.historyConvulsions, 'H/O Convulsions');
    expect(AncConditions.historyPph, 'H/O Postpartum haemorrhage');
    expect(AncConditions.historySevereAnaemia, 'H/O Severe anaemia');
    expect(AncConditions.historyGdm, 'H/O Gestational diabetes');
  });

  test('gap labels are pinned', () {
    expect(AncConditions.gapTtIncomplete,
        'TT vaccination incomplete (>20 weeks)');
    expect(AncConditions.gapUsgNotDone, 'USG not done (>36 weeks)');
    expect(AncConditions.gapNoDoctorAnc,
        'ANC with doctor not done (>36 weeks)');
    expect(AncConditions.gapFewAncVisits,
        'Less than 3 ANCs completed by 36 weeks');
    expect(AncConditions.gapInadequateIfa,
        'Inadequate IFA consumption (<30 tablets)');
    expect(AncConditions.gapInadequateCalcium,
        'Inadequate Calcium consumption (<30 tablets)');
    expect(AncConditions.gapDeliveryFacilityNotIdentified,
        'Delivery facility not identified');
    expect(AncConditions.gapPlannedHomeDelivery, 'Planned home delivery');
  });

  test('legacy rising-BP constant is the shared one', () {
    expect(kAncRisingBpTrendCondition, AncConditions.risingBpTrend);
  });
}
