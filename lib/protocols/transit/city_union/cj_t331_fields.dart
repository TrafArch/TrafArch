import 'city_union_codec.dart';
import 'city_union_models.dart';

/// 校验字节值范围（0~255），防止调用方传入越界整数。
List<int> validatedWalletBytes(List<int> input) {
  for (var i = 0; i < input.length; i++) {
    if (input[i] < 0 || input[i] > 255) {
      throw FormatException('第${i + 1}字节超出有效范围：${input[i]}（应为 0-255）');
    }
  }
  return List<int>.unmodifiable(input);
}

/// HEX 字段：原始字节转连续大写 HEX，可选附加可读说明。
CjField hexField(
  List<int> data,
  int offset,
  int length,
  String key,
  String name, {
  String? note,
}) {
  final segment = data.sublist(offset, offset + length);
  return CjField(
    key: key,
    name: name,
    offset: offset,
    length: length,
    format: CjFieldFormat.hex,
    rawHex: CityUnionCodec.hexSpaced(segment),
    decoded: CityUnionCodec.hex(segment),
    note: note,
  );
}

/// BCD 字段：数字字符串解码（保留前导零），非法半字节标记异常。
CjField bcdField(
  List<int> data,
  int offset,
  int length,
  String key,
  String name,
) {
  final segment = data.sublist(offset, offset + length);
  final digits = CityUnionCodec.bcdString(segment);
  return CjField(
    key: key,
    name: name,
    offset: offset,
    length: length,
    format: CjFieldFormat.bcd,
    rawHex: CityUnionCodec.hexSpaced(segment),
    decoded: digits,
    error: digits == null ? 'BCD 编码非法' : null,
  );
}

/// 日期字段（4 字节 BCD YYYYMMDD）：
/// - BCD 非法：decoded 为 null，标记 "BCD 编码非法"；
/// - 日期非法（如 13 月 / 非闰年 2-29）：decoded 保留 BCD 数字串，
///   标记 "日期非法"（不猜测修正，原始字节保留在 rawHex）。
CjField bcdDateField(List<int> data, int offset, String key, String name) {
  final segment = data.sublist(offset, offset + 4);
  final digits = CityUnionCodec.bcdString(segment);
  if (digits == null) {
    return CjField(
      key: key,
      name: name,
      offset: offset,
      length: 4,
      format: CjFieldFormat.bcd,
      rawHex: CityUnionCodec.hexSpaced(segment),
      error: 'BCD 编码非法',
    );
  }
  final valid = CityUnionCodec.isValidDateDigits(digits);
  return CjField(
    key: key,
    name: name,
    offset: offset,
    length: 4,
    format: CjFieldFormat.bcd,
    rawHex: CityUnionCodec.hexSpaced(segment),
    decoded: valid ? CityUnionCodec.formatDateDigits(digits) : digits,
    error: valid ? null : '日期非法',
  );
}

/// 时间字段（3 字节 BCD HHMMSS）：
/// - BCD 非法：decoded 为 null，标记 "BCD 编码非法"；
/// - 时刻非法（时 > 23 / 分秒 > 59）：decoded 保留 BCD 数字串，
///   标记 "时间非法"（不猜测修正，原始字节保留在 rawHex）。
CjField bcdTimeField(List<int> data, int offset, String key, String name) {
  final segment = data.sublist(offset, offset + 3);
  final digits = CityUnionCodec.bcdString(segment);
  if (digits == null) {
    return CjField(
      key: key,
      name: name,
      offset: offset,
      length: 3,
      format: CjFieldFormat.bcd,
      rawHex: CityUnionCodec.hexSpaced(segment),
      error: 'BCD 编码非法',
    );
  }
  final valid = CityUnionCodec.isValidTimeDigits(digits);
  return CjField(
    key: key,
    name: name,
    offset: offset,
    length: 3,
    format: CjFieldFormat.bcd,
    rawHex: CityUnionCodec.hexSpaced(segment),
    decoded: valid ? CityUnionCodec.formatTimeDigits(digits) : digits,
    error: valid ? null : '时间非法',
  );
}
