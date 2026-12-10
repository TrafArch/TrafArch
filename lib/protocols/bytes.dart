bool bytesEqual(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

String formatHexByte(int value) =>
    value.toRadixString(16).padLeft(2, '0').toUpperCase();

String compactHex(List<int> bytes) => bytes.map(formatHexByte).join();
