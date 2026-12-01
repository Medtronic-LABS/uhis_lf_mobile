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
    if (token.isEmpty) return null;
    for (final options in _fieldOptions) {
      for (final option in options) {
        if (_isNamed(option, token)) {
          return bangla && !_hasBangla(option)
              ? null
              : option.labelIn(bangla: bangla);
        }
      }
    }
    return null;
  }

  // Names only: option ids restart in every gestation-band field.
  static bool _isNamed(FieldOption option, String token) =>
      AncPointerSelector.normaliseOption(option.name) == token ||
      (_hasBangla(option) &&
          AncPointerSelector.normaliseOption(option.cultureValue!) == token);

  static bool _hasBangla(FieldOption option) =>
      option.cultureValue?.trim().isNotEmpty ?? false;
}
