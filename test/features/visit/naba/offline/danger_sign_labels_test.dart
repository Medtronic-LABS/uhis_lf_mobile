import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:uhis_next/features/visit/forms/form_config.dart';
import 'package:uhis_next/features/visit/naba/offline/anc_pointer_selector.dart';
import 'package:uhis_next/features/visit/naba/offline/danger_sign_labels.dart';

void main() {
  late FormConfigDangerSignLabels labels;

  setUpAll(() {
    final raw =
        jsonDecode(File('assets/forms/field_library.json').readAsStringSync())
            as Map<String, dynamic>;
    labels = FormConfigDangerSignLabels(
      FormConfig(
        fields: {
          for (final e in raw.entries)
            if (e.value is Map<String, dynamic>)
              e.key: FieldDef.fromJson(e.key, e.value as Map<String, dynamic>),
        },
        forms: const {},
      ),
    );
  });

  test('English is the option name, Bangla its culture value', () {
    expect(
      labels.labelFor('Severe abdominal pain', bangla: false),
      'Severe abdominal pain',
    );
    expect(
      labels.labelFor('Severe abdominal pain', bangla: true),
      'তীব্র পেট ব্যথা',
    );
  });

  test('matches the name the way the selector does', () {
    expect(
      labels.labelFor('  severe   ABDOMINAL pain', bangla: true),
      'তীব্র পেট ব্যথা',
    );
  });

  test('resolves a stored option id or a Bangla label like the forms do', () {
    expect(labels.labelFor('1', bangla: false), 'Severe abdominal pain');
    expect(labels.labelFor('1', bangla: true), 'তীব্র পেট ব্যথা');
    expect(
      labels.labelFor('তীব্র পেট ব্যথা', bangla: false),
      'Severe abdominal pain',
    );
  });

  test('null for a name that is not a danger-sign option', () {
    expect(labels.labelFor('Something new', bangla: true), isNull);
    expect(labels.labelFor('', bangla: false), isNull);
  });

  test('every sign the selector reports has a Bangla and English label', () {
    final noPointer = [
      for (final n in AncPointerSelector.noPointerDangerSignOptions)
        if (labels.labelFor(n, bangla: true) == null ||
            labels.labelFor(n, bangla: false) == null)
          n,
    ];
    expect(noPointer, isEmpty);
  });
}
