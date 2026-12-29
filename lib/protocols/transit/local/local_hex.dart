library;

import 'dart:typed_data';

import '../../bytes.dart';
import '../tunion/tunion_codec.dart';

/// 通用 HEX / 字节工具（地方卡识读模块内聚使用）
class LocalHex {
  /// Only a uniformly blank identifier is missing. A number may contain
  /// leading zeros or FF bytes, and wallet amounts have their own encoding.
  static bool isUnwrittenIdentifier(List<int> bytes) =>
      bytes.every((b) => b == 0) || bytes.every((b) => b == 0xFF);

  static String bytesToHex(List<int> bytes) => compactMaskedHex(bytes);

  static Uint8List hexToBytes(String hex) {
    final s = hex.replaceAll(' ', '');
    final out = Uint8List(s.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  /// '00A40400' + %02X(数据字节数) + dataHex
  static String wrapSelectCmd(String dataHex) {
    final length = formatHexByte(dataHex.length ~/ 2);
    return '00A40400$length$dataHex';
  }

  static int bcdToInt(int b) => bcdByteValue(b);

  static int _decimal(int byte) => (byte >> 4) * 10 + (byte & 15);

  /// Preserve the full high component when validating older captured fields.
  static int? checkedBcd(int byte) =>
      TUnionCodec.isBcdByte(byte) ? _decimal(byte) : null;

  /// BCD YYMM statistics field, shared by APPY and TFT.
  static int? statsMonth(List<int>? data, int offset) {
    if (data == null || offset < 0 || offset >= data.length - 1) return null;
    final year = checkedBcd(data[offset]);
    final month = checkedBcd(data[offset + 1]);
    if (year == null || month == null || month < 1 || month > 12) return null;
    return (2000 + year) * 100 + month;
  }

  /// Older local wallets admit years outside the TU 2000–2100 window.
  /// Reject normalization of invalid calendar days such as February 30.
  static DateTime? utcDay(int year, int month, int day) {
    if (year < 1 || month < 1 || month > 12 || day < 1 || day > 31) return null;
    final date = DateTime.utc(year, month, day);
    return date.month == month && date.day == day ? date : null;
  }

  static DateTime? utcBcdDate(List<int> bytes) {
    if (bytes.length != 4 || !bytes.every(TUnionCodec.isBcdByte)) return null;
    final year = _decimal(bytes[0]) * 100 + _decimal(bytes[1]);
    return utcDay(year, _decimal(bytes[2]), _decimal(bytes[3]));
  }

  /// WHCTC dates and PAY.SZT dates/timestamps use device-local time.
  /// Preserve DateTime's daylight-saving adjustment within the same day.
  static DateTime? localBcdTime(List<int> bytes) {
    if (!const {4, 6, 7}.contains(bytes.length) ||
        !bytes.every(TUnionCodec.isBcdByte)) {
      return null;
    }
    final year = bcdToInt(bytes[0]) * 100 + bcdToInt(bytes[1]);
    final month = bcdToInt(bytes[2]);
    final day = bcdToInt(bytes[3]);
    final hour = bytes.length >= 6 ? bcdToInt(bytes[4]) : 0;
    final minute = bytes.length >= 6 ? bcdToInt(bytes[5]) : 0;
    final second = bytes.length == 7 ? bcdToInt(bytes[6]) : 0;
    if (year == 0 || hour > 23 || minute > 59 || second > 59) return null;
    final time = DateTime(year, month, day, hour, minute, second);
    // WHCTC minute-only records validate the calendar day at midnight.
    final date = bytes.length == 6 ? DateTime(year, month, day) : time;
    return date.year == year && date.month == month && date.day == day
        ? time
        : null;
  }

  static int readBEInt(List<int> bytes) {
    var n = 0;
    for (final b in bytes) {
      n = (n << 8) | (b & 0xFF);
    }
    return n;
  }
}
