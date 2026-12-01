import '../../forms/form_config.dart';
import 'anc_pointer_selector.dart';

/// The label the app already shows for a danger-sign option, by language.
abstract interface class DangerSignLabels {
  /// The label for the option named [optionName] (as stored on the
  /// assessment), or null when the app has no label for it in that language.
  String? labelFor(String optionName, {required bool bangla});
}

/// Danger-sign labels read from the form config (`field_library.json`): the
/// option name is the English label, its `cultureValue` the Bangla one.
class FormConfigDangerSignLabels implements DangerSignLabels {
  FormConfigDangerSignLabels(FormConfig config)
    : _options = {
        for (final field in config.fields.values)
          if (field.id.startsWith(_fieldPrefix))
            for (final option in field.options)
              AncPointerSelector.normaliseOption(option.name): option,
      };

  static const _fieldPrefix = 'dangerSignsExperienced';

  final Map<String, FieldOption> _options;

  @override
  String? labelFor(String optionName, {required bool bangla}) {
    final option = _options[AncPointerSelector.normaliseOption(optionName)];
    if (option == null) return null;
    if (!bangla) return option.name;
    final culture = option.cultureValue?.trim();
    return culture == null || culture.isEmpty ? null : culture;
  }
}
