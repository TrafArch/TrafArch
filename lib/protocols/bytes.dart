bool bytesEqual(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

/// 大端整数。仅累积实际存在的字节，不为缺失的尾部补零。
/// 与 TU 原有解码一致，不对输入做掩码。定长字段由调用处先校验完整性。
int readBigEndian(List<int> data, int offset, int length) {
  var value = 0;
  for (var i = offset; i < offset + length && i < data.length; i++) {
    value = (value << 8) | data[i];
  }
  return value;
}

String formatHexByte(int value) =>
    value.toRadixString(16).padLeft(2, '0').toUpperCase();

String compactHex(List<int> bytes) => bytes.map(formatHexByte).join();

/// 兼容可能携带符号位的传输值，仅保留每项的低八位。
String compactMaskedHex(List<int> bytes) => bytes
    .map((b) => (b & 0xFF).toRadixString(16).padLeft(2, '0'))
    .join()
    .toUpperCase();

int bcdByteValue(int value) => ((value >> 4) & 0x0F) * 10 + (value & 0x0F);

/// BCD 数字串保留前导零，空输入或非法半字节返回 null。
String? bcdDigits(List<int> bytes) {
  if (bytes.isEmpty) return null;
  final digits = StringBuffer();
  for (final byte in bytes) {
    final high = byte >> 4;
    final low = byte & 0x0F;
    if (high > 9 || low > 9) return null;
    digits
      ..write(high)
      ..write(low);
  }
  return digits.toString();
}

/// TU/CU 文件中的填充字节允许混用 00 和 FF。
bool isPaddingOnly(List<int> bytes) => bytes.every((b) => b == 0 || b == 0xFF);
