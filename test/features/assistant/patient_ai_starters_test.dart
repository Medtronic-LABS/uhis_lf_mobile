import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/core/constants/app_strings.dart';
import 'package:uhis_next/core/i18n/app_locale.dart';
import 'package:uhis_next/features/assistant/assistant_models.dart';
import 'package:uhis_next/features/assistant/patient_ai_sheet.dart';

PatientAiContext _ctx(Map<String, dynamic> api) => PatientAiContext(
  patientId: 'p-1',
  patientName: 'Test Patient',
  chipLine: 'ANC',
  summary: '',
  apiContext: api,
);

/// Starter chips carry a fixed id for GA `suggestion_id` alongside the
/// localized text they send.
void main() {
  setUp(() => AppLocale.current = AppLanguage.english);
  tearDown(() => AppLocale.current = AppLanguage.english);

  test('no context falls back to the three general starters', () {
    expect(_ctx({}).suggestedStarters, [
      AssistantStarter(
        AssistantStarterId.generalDangerSigns,
        PatientAiStrings.starterGeneralDangerSigns,
      ),
      AssistantStarter(
        AssistantStarterId.generalThisVisit,
        PatientAiStrings.starterGeneralThisVisit,
      ),
      AssistantStarter(
        AssistantStarterId.generalReferral,
        PatientAiStrings.starterGeneralReferral,
      ),
    ]);
  });

  test('context-aware starters keep priority order and cap at 4', () {
    final starters = _ctx({
      'openFollowUps': [{}],
      'riskReasons': ['a', 'b', 'c'],
      'activeProgrammes': ['anc', 'epi'],
      'isPregnant': true,
      'visitCount': 2,
    }).suggestedStarters;

    expect(
      [for (final s in starters) s.id],
      [
        AssistantStarterId.followUpsOverdue,
        AssistantStarterId.dangerSigns,
        AssistantStarterId.ancProgress,
        AssistantStarterId.vaccines,
      ],
    );
    expect(starters.first.text, PatientAiStrings.starterFollowUpsOverdue);
  });

  test('ids are the same in Bangla; only the text changes', () {
    final api = {
      'activeProgrammes': ['ncd'],
      'visitCount': 1,
    };
    final en = _ctx(api).suggestedStarters;
    AppLocale.current = AppLanguage.bangla;
    final bn = _ctx(api).suggestedStarters;

    expect([for (final s in bn) s.id], [for (final s in en) s.id]);
    expect(
      [for (final s in en) s.id],
      [AssistantStarterId.bpDiabetes, AssistantStarterId.lastVisit],
    );
  });
}
