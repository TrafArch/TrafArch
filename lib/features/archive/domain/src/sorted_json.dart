/// Canonicalize archive evidence without changing array order. Historical
/// extensions may have a runtime Map type with untyped but textual keys.
Object? sortedArchiveJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return {for (final key in keys) key: sortedArchiveJson(value[key])};
  }
  if (value is List) return value.map(sortedArchiveJson).toList();
  return value;
}
