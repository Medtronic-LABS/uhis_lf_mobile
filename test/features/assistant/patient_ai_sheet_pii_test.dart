import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uhis_next/features/assistant/assistant_models.dart';
import 'package:uhis_next/features/assistant/assistant_pii_placeholders.dart';
import 'package:uhis_next/features/assistant/assistant_repository.dart';
import 'package:uhis_next/features/assistant/patient_ai_sheet.dart';

/// The sheet sends only tokens, and shows the real values on screen only:
/// in the answer and on the model's action buttons. Fake data.
class _FakeRepository implements AssistantRepository {
  String? asked;

  @override
  Future<AssistantAnswer> ask(
    String question, {
    Map<String, dynamic>? patientContext,
    List<Map<String, String>>? history,
  }) async {
    asked = question;
    return const AssistantAnswer(
      text: '{{PATIENT_NAME}} lives in {{PATIENT_VILLAGE}}.',
      actions: [
        AssistantAction(
          type: AssistantActionType.callPatient,
          label: 'Call {{PATIENT_NAME}}',
        ),
      ],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const name = 'Testa Fakename';
  const village = 'Fakegram';

  setUp(() {
    // No speech plugin in tests: report it as unavailable.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugin.csdcorp.com/speech_to_text'),
          (_) async => false,
        );
  });

  testWidgets('sends tokens and shows the real values in the answer and on '
      'the action button', (tester) async {
    final repo = _FakeRepository();
    await tester.pumpWidget(
      Provider<AssistantRepository>.value(
        value: repo,
        child: MaterialApp(
          home: Scaffold(
            body: PatientAiSheet(
              ctx: PatientAiContext(
                patientId: 'p-1',
                patientName: name,
                chipLine: '',
                summary: '',
                apiContext: const {},
                piiPlaceholders: AssistantPiiPlaceholders(
                  name: name,
                  village: village,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Where does Testa live?');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(repo.asked, 'Where does {{PATIENT_NAME}} live?');
    expect(find.text('$name lives in $village.'), findsOneWidget);
    expect(find.text('Call $name'), findsOneWidget);
    expect(find.textContaining('{{'), findsNothing);
  });
}
