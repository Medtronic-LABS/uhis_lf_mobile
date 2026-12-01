/// A plan item with the guideline pointer ids that cite it (empty when it
/// comes from app copy rather than the pack).
class CitedItem<T> {
  const CitedItem(this.value, this.ids);

  final T value;
  final List<String> ids;
}

extension CitedItems<T> on List<CitedItem<T>> {
  /// The items without their citations.
  List<T> get values => [for (final i in this) i.value];

  /// One citation row per item, aligned with [values].
  List<List<String>> get ids => [for (final i in this) i.ids];
}

extension UncitedItems<T> on List<T> {
  /// These items as plan items that cite nothing (app copy, not the pack).
  List<CitedItem<T>> get uncited => [
    for (final i in this) CitedItem(i, const <String>[]),
  ];
}
