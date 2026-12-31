import '../../bytes.dart';

/// 交通联合（T-Union）字节编解码工具（读取层与解析层共用）。
///
/// 集中 BCD / 整数字节序 / HEX 转换逻辑，避免读取器（TUnionParser）与
/// 各解析器重复实现导致的口径不一致。
class TUnionCodec {
  TUnionCodec._();

  /// 是否为合法 BCD 字节（高/低半字节均 ≤ 9）。
  static bool isBcdByte(int b) => (b >> 4) <= 9 && (b & 0x0F) <= 9;

  static int _decimal(int byte) => (byte >> 4) * 10 + (byte & 0x0F);

  /// BCD 字节数组转整数（如 [0x20, 0x24] -> 2024）。
  static int bcdToInt(List<int> bytes) =>
      bytes.fold(0, (acc, b) => acc * 100 + _decimal(b));

  /// BCD 字节数组转数字字符串（如 [0x12, 0x34] -> "1234"），
  /// 含非法 BCD 字节时返回 null。
  static String? bcdString(List<int> bytes) => bcdDigits(bytes);

  /// 终端、线路站点字段的 BCD 优先解码，非数字原样保留 HEX。
  static String bcdOrHex(List<int> bytes) =>
      bcdString(bytes) ?? compactHex(bytes);

  static bool _validDate(int year, int month, int day) =>
      year >= 2000 &&
      year <= 2100 &&
      month >= 1 &&
      month <= 12 &&
      day >= 1 &&
      day <= 31;

  /// 4 字节 BCD 日期（YYYYMMDD）转 DateTime，非法时返回 null。
  static DateTime? parseBcdDate(List<int> bytes) {
    if (bytes.length < 4 || !bytes.every(isBcdByte)) return null;
    final v = bcdToInt(bytes);
    final year = v ~/ 10000;
    final month = (v ~/ 100) % 100;
    final day = v % 100;
    if (!_validDate(year, month, day)) return null;
    final date = DateTime(year, month, day);
    return date.year == year && date.month == month && date.day == day
        ? date
        : null;
  }

  /// 7 字节 BCD 时间戳（YYYYMMDDhhmmss）转 DateTime，非法时返回 null。
  static DateTime? parseBcdDateTime(List<int> bytes, {int? utcOffsetMinutes}) {
    if (bytes.length < 7 || !bytes.every(isBcdByte)) return null;
    final year = _decimal(bytes[0]) * 100 + _decimal(bytes[1]);
    final month = _decimal(bytes[2]);
    final day = _decimal(bytes[3]);
    final hour = _decimal(bytes[4]);
    final minute = _decimal(bytes[5]);
    final second = _decimal(bytes[6]);
    if (!_validDate(year, month, day) ||
        hour > 23 ||
        minute > 59 ||
        second > 59) {
      return null;
    }
    // A card with a known offset must also validate its civil clock outside
    // the device time zone (including the device's daylight-saving gaps).
    final time = utcOffsetMinutes == null
        ? DateTime(year, month, day, hour, minute, second)
        : DateTime.utc(year, month, day, hour, minute, second);
    if (time.year != year ||
        time.month != month ||
        time.day != day ||
        time.hour != hour ||
        time.minute != minute ||
        time.second != second) {
      return null;
    }
    return utcOffsetMinutes == null
        ? time
        : time.subtract(Duration(minutes: utcOffsetMinutes));
  }

  /// 大端无符号整数（最多 4 字节），超界自动截断。
  static int beInt(List<int> data, int offset, int len) =>
      readBigEndian(data, offset, len);

  /// 小端无符号整数；只用于已独立确认采用该布局的字段。
  static int leInt(List<int> data, int offset, int len) {
    var v = 0;
    for (var i = 0; i < len && offset + i < data.length; i++) {
      v |= data[offset + i] << (8 * i);
    }
    return v;
  }

  /// 字节数组转连续大写 HEX 字符串，空数组返回 null。
  static String? hexBytes(List<int> bytes) =>
      bytes.isEmpty ? null : compactHex(bytes);

  /// 单字节转两位大写 HEX。
  static String hexByte(int b) => formatHexByte(b);

  /// JT/T 978.2 记录模板（70）的头长和声明内容长度。
  /// 不接受不定长、超过两字节的长度头。默认拒绝空内容，0x1E 可用
  /// [allowEmpty] 识别空模板的边界。不能仅凭 70 判定交易记录被封装。
  static (int, int)? recordTemplateAt(
    List<int> data,
    int pos, {
    bool allowEmpty = false,
  }) {
    if (pos < 0 || pos >= data.length - 1 || data[pos] != 0x70) return null;
    var p = pos + 1;
    var len = data[p++];
    if (len == 0x81) {
      if (p >= data.length) return null;
      len = data[p++];
    } else if (len == 0x82) {
      if (p + 1 >= data.length) return null;
      len = (data[p] << 8) | data[p + 1];
      p += 2;
    } else if (len >= 0x80) {
      return null;
    }
    if (len == 0 && !allowEmpty) return null;
    return (p - pos, len);
  }
}
