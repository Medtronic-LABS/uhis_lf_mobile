import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/visit/forms/form_bound_text_field.dart';
import 'package:uhis_next/features/visit/forms/unified_form_screen.dart';

/// Two AI-filled numeric fields. Editing one clears its AI badge, as
/// [UnifiedFormNotifier.updateField] does when the source becomes aiModified.
class _TwoAiFields extends StatefulWidget {
  const _TwoAiFields();

  @override
  State<_TwoAiFields> createState() => _TwoAiFieldsState();
}

class _TwoAiFieldsState extends State<_TwoAiFields> {
  final values = {'weight': '58', 'height': '162'};
  final pending = {'weight', 'height'};

  Widget _field(String id) => AiFilledBadgeWrap(
        showBadge: pending.contains(id),
        child: FormBoundTextField(
          key: ValueKey(id),
          value: values[id],
          keyboardType: TextInputType.number,
          onChanged: (v) => setState(() {
            values[id] = v;
            pending.remove(id);
          }),
        ),
      );

  @override
  Widget build(BuildContext context) => MaterialApp(
        home: Scaffold(
          body: Column(children: [_field('weight'), _field('height')]),
        ),
      );
}

EditableText _editable(WidgetTester tester, String id) => tester.widget(
    find.descendant(of: find.byKey(ValueKey(id)), matching: find.byType(EditableText)));

void main() {
  testWidgets('editing an AI-filled field keeps the cursor in that field',
      (tester) async {
    await tester.pumpWidget(const _TwoAiFields());
    final weight = find.byKey(const ValueKey('weight'));
    final height = find.byKey(const ValueKey('height'));

    // The tester's steps: edit the 1st AI-filled field...
    await tester.tap(weight);
    await tester.enterText(weight, '60');
    await tester.pump();
    expect(_editable(tester, 'weight').focusNode.hasFocus, isTrue);

    // ...then the 2nd. Before the fix, the badge clearing rebuilt the 2nd
    // field and focus fell back to the 1st.
    await tester.tap(height);
    await tester.pump();
    await tester.enterText(height, '165');
    await tester.pump();

    expect(_editable(tester, 'height').focusNode.hasFocus, isTrue);
    expect(_editable(tester, 'weight').focusNode.hasFocus, isFalse);
    expect(_editable(tester, 'height').controller.text, '165');
    expect(_editable(tester, 'weight').controller.text, '60');
  });
}
