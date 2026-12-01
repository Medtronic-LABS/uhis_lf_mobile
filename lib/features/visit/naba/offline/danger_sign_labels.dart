import '../../forms/form_config.dart';
import 'anc_pointer_selector.dart';

/// The label the app already shows for a danger-sign option, by language.
abstract interface class DangerSignLabels {
  /// The label for the option named [optionName] (as stored on the
  /// assessment), or null when the app has no label for it in that language.
  String? labelFor(String optionName, {required bool bangla});
}

/// Danger-sign labels read from the form config (`field_library.json`),
/// resolved with the same option lookup and display rule the forms use
/// ([FieldOption.find], [FieldOption.labelIn]).
class FormConfigDangerSignLabels implements DangerSignLabels {
  FormConfigDangerSignLabels(FormConfig config)
    : _fieldOptions = [
        for (final field in config.fields.values)
          if (field.id.startsWith(_fieldPrefix)) field.options,
      ];

  static const _fieldPrefix = 'dangerSignsExperienced';

  // Per field: option ids repeat across the gestation-band fields.
  final List<List<FieldOption>> _fieldOptions;

  @override
  String? labelFor(String optionName, {required bool bangla}) {
    final token = AncPointerSelector.normaliseOption(optionName);
    final option = _fieldOptions
        .map((options) => FieldOption.find(token, options))
        .nonNulls
        .firstOrNull;
    if (option == null) return null;
    final label = option.labelIn(bangla: bangla);
    return bangla && label == option.name ? null : label;
  }
}
