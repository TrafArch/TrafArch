/// Newest first, preserving capture order for ties and unknown times.
List<T> newestTransactions<T, K extends Comparable<K>>(
  Iterable<T> records,
  K? Function(T) timeOf,
) {
  final indexed = records.indexed.toList();
  indexed.sort((a, b) {
    final first = timeOf(a.$2);
    final second = timeOf(b.$2);
    if (first == null || second == null) {
      if (first == null && second == null) return a.$1.compareTo(b.$1);
      return first == null ? 1 : -1;
    }
    final timeOrder = second.compareTo(first);
    return timeOrder == 0 ? a.$1.compareTo(b.$1) : timeOrder;
  });
  return List.unmodifiable(indexed.map((entry) => entry.$2));
}
