import '../naba_models.dart';

/// A plan item with the guideline pointer ids that cite it (empty when it
/// comes from app copy rather than the pack).
class CitedItem<T> {
  const CitedItem(this.value, this.ids);

  final T value;
  final List<String> ids;
}

/// The ANC part of an offline plan as data, before any framing: what the
/// composer frames for an ANC-only visit and the mixed-plan merger frames with
/// the template's other programmes.
class AncOfflineSection {
  const AncOfflineSection({
    required this.nextActions,
    required this.counselling,
    required this.followUp,
    required this.familyLines,
  });

  final List<CitedItem<NabaNextAction>> nextActions;
  final List<CitedItem<String>> counselling;
  final List<CitedItem<NabaFollowUpItem>> followUp;

  /// The family-message lines (always Bangla), one cited unit per line; an
  /// empty value is a blank separator. No greeting, referral warning or
  /// closing.
  final List<CitedItem<String>> familyLines;
}
