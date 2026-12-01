/// A plan item with the guideline pointer ids that cite it (empty when it
/// comes from app copy rather than the pack).
class CitedItem<T> {
  const CitedItem(this.value, this.ids);

  final T value;
  final List<String> ids;
}
