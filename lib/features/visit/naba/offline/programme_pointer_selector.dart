import '../../../../core/clinical/guidelines/guideline_models.dart';
import '../naba_models.dart';

/// How soon a selected action should happen; actions are listed Now, Today,
/// then This week.
enum ActionUrgency { now, today, thisWeek }

/// One guideline-backed action: why it fired ([trigger], a stable key the
/// composer maps to copy) and the pointers that support it, in document order.
class SelectedAction {
  const SelectedAction({
    required this.trigger,
    required this.urgency,
    required this.pointerIds,
  });

  final String trigger;
  final ActionUrgency urgency;
  final List<String> pointerIds;
}

/// The pointers a selector chose for one visit. Ids only: the composer
/// resolves text from the pack. Every list is in document order, without
/// duplicates, and holds only ids that exist in the visit's pack.
class PointerSelection {
  const PointerSelection({
    this.checklist = const [],
    this.counselling = const [],
    this.dangerSigns = const [],
    this.unmatchedDangerSigns = const [],
    this.actions = const [],
    this.referralGuidelineId,
    this.gestationalWeeks,
    this.missingIds = const {},
  });

  /// Stage-specific counselling the visit must convey (rule 21 parity).
  final List<String> checklist;
  final List<String> counselling;
  final List<String> dangerSigns;

  /// Option names of the danger signs the SK ticked that map to no pointer,
  /// as ticked, once each. Uncited: the composer shows their own labels.
  final List<String> unmatchedDangerSigns;
  final List<SelectedAction> actions;
  final String? referralGuidelineId;
  final int? gestationalWeeks;

  /// Ids a rule wanted that the whole pack does not contain. They are dropped
  /// from every list; the caller decides whether to log them.
  final Set<String> missingIds;
}

/// Chooses guideline pointers for one programme from a [NabaRequest] alone,
/// so it needs no widget state and can be replayed from a recorded request.
abstract interface class ProgrammePointerSelector {
  /// The programme this selector serves, e.g. `ANC`.
  String get programme;

  PointerSelection select(NabaRequest req, GuidelinePack pack);
}
