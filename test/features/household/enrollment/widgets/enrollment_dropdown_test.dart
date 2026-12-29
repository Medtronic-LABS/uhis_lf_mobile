import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uhis_next/features/household/enrollment/widgets/enrollment_dropdown.dart';

/// LEAP-307: a locked dropdown (an external member's saved SS or Village
/// on edit) is greyed out and has no clear ✕.
void main() {
  Future<void> pump(WidgetTester tester, {required bool enabled}) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EnrollmentDropdown(
              label: 'Village',
              options: const ['Khengti-01'],
              value: 'Khengti-01',
              onChanged: (_) {},
              enabled: enabled,
            ),
          ),
        ),
      );

  testWidgets('an editable value has a clear button', (tester) async {
    await pump(tester, enabled: true);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
  });

  testWidgets('a locked value has no clear button and is greyed',
      (tester) async {
    await pump(tester, enabled: false);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(
      tester.widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .onChanged,
      isNull,
    );
    final box = tester.widget<Container>(
      find
          .ancestor(
            of: find.byType(DropdownButton<String>),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(
      (box.decoration! as BoxDecoration).color,
      const Color(0xFFF3F4F6),
    );
  });
}
