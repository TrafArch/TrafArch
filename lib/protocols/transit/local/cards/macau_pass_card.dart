library;

import 'dart:typed_data';

import '../../../iso7816/ber_tlv.dart';
import '../apdu_exchange.dart';
import '../local_card_models.dart';
import '../local_hex.dart';

/// 澳门通实体卡（ISO-DEP）钱包应用。
///
/// 只解析实卡响应中已验证的字段；未确认的金额、终端号及卡号只保留原文。
class MacauPassCard {
  MacauPassCard(this._apdu);
  final ApduExchange _apdu;

  static const String moduleName = '澳门通（钱包应用）';

  static const List<int> walletName = [
    0xB0,
    0xC4,
    0xC3,
    0xC5,
    0xCD,
    0xA8,
    0xC7,
    0xAE,
    0xB0,
    0xFC,
  ];
  static const int _logP2 = 0xC4;
  static const int _recordLength = 23;
  static const _policy = ExchangePolicy(
    follow6100: true,
    correct6c00: true,
    retry6700: true,
    correctContinuationLe: true,
    continuationCla: 0,
  );
  static final _selectCommand = [
    0x00,
    0xA4,
    0x04,
    0x00,
    walletName.length,
    ...walletName,
    0x00,
  ];

  Future<bool> select(
    CardInfo info,
    List<ApduRecord> records, [
    CardExtras? extras,
  ]) => _select(info, extras, retry: true);

  Future<bool> _select(
    CardInfo info,
    CardExtras? extras, {
    required bool retry,
  }) async {
    var result = await _apdu.exchange(_selectCommand, policy: _policy);
    if (retry && result.response?.statusWord == 0x6985) {
      result = await _apdu.exchange(_selectCommand, policy: _policy);
    }
    if (!result.isSuccess) return false;
    final fci = result.response!.data;
    if (BerTlvParser.selectedAidMatches(fci, walletName) != true) return false;
    extras?.slots['macau.fci'] = LocalHex.bytesToHex(fci);
    final proprietary = BerTlvParser.parse(fci).roots
        .where((tag) => tag.tagHex == '6F')
        .expand((tag) => tag.children)
        .where((tag) => tag.tagHex == 'A5')
        .expand((tag) => tag.children)
        .where((tag) => tag.tagHex == '9F0C' && tag.isComplete)
        .firstOrNull;
    final cardNumber = proprietary == null
        ? null
        : _parseCardNumber(proprietary.value);
    if (cardNumber != null) {
      if (info.cardNumber.isNotEmpty && info.cardNumber != cardNumber) {
        return false;
      }
      info.cardNumber = cardNumber;
    }
    info.isMacauPass = true;
    info.currencyCode = 'MOP';
    return true;
  }

  Future<void> readBalanceAndRecords(
    CardInfo info,
    List<ApduRecord> records, [
    CardExtras? extras,
  ]) async {
    var selected = true;
    Future<ApduExchangeResult?> read(List<int> command) async {
      if (!selected) return null;
      final result = await _apdu.exchange(command, policy: _policy);
      if (result.response?.statusWord != 0x6985) return result;
      selected = await _select(info, extras, retry: false);
      if (!selected) return null;
      return _apdu.exchange(command, policy: _policy);
    }

    final file = await read(const [0x00, 0xB0, 0x95, 0x00, 0x00]);
    if (file != null && file.isSuccess) {
      final data = file.response!.data;
      info.rawInfo = List<int>.unmodifiable(data);
      if (data.length >= 8) {
        info.issuerCode = LocalHex.bytesToHex(data.sublist(0, 8));
      }
      if (data.length >= 10) {
        extras?.slots['macau.versionHex'] = LocalHex.bytesToHex(
          data.sublist(9, 10),
        );
      }
      if (data.length >= 20) {
        extras?.slots['macau.applicationSerialHex'] = LocalHex.bytesToHex(
          data.sublist(16, 20),
        );
      }
      if (data.length >= 24) info.issueDate = _parseDate(data.sublist(20, 24));
      if (data.length >= 28) info.expiryDate = _parseDate(data.sublist(24, 28));
    }
    final balance = await read(const [0x80, 0x5C, 0x00, 0x02, 0x04]);
    if (balance != null && balance.isSuccess) {
      final bytes = balance.response!.data;
      if (bytes.length == 4) {
        extras?.slots['macau.balanceUnitsHex'] = LocalHex.bytesToHex(bytes);
        final amount = balanceMinorFromUnits(LocalHex.readBEInt(bytes));
        if (amount != null) info.balance = amount;
      } else {
        extras?.slots['macau.invalidBalanceHex'] = LocalHex.bytesToHex(bytes);
      }
    }

    for (var number = 1; number <= 30; number++) {
      final result = await read([0x00, 0xB2, number, _logP2, _recordLength]);
      if (result == null || !result.isSuccess) {
        if (result?.response?.statusWord == 0x6A83) {
          extras?.slots['macau.recordsObserved'] = true;
        } else {
          extras?.slots['macau.recordIssue'] = '澳门通交易记录读取未完成';
        }
        break;
      }
      final body = result.response!.data;
      if (body.length != _recordLength) {
        extras?.slots['macau.record.$number'] = LocalHex.bytesToHex(body);
        extras?.slots['macau.recordIssue'] = '澳门通交易记录长度异常';
        continue;
      }
      extras?.slots['macau.recordsObserved'] = true;
      final record = decodeRecord(body, number);
      if (record != null) records.add(record);
    }
  }

  static int? balanceMinorFromUnits(int units) =>
      units < 0 || units >= 0x80000000 ? null : units * 10 - 1000;

  /// Unversioned captures stored card units. Version 2 stores MOP minor units.
  static int? capturedBalanceMinor(int value, Object? version) =>
      switch (version) {
        null => balanceMinorFromUnits(value),
        2 => value,
        _ => null,
      };

  static ApduRecord? decodeRecord(List<int> body, int recordNumber) {
    if (body.length != _recordLength || body.every((b) => b == 0)) return null;
    if (body.any((b) => b < 0 || b > 0xFF)) return null;
    final row = ApduRecord()
      ..recordNumber = recordNumber
      ..fileSelector = _logP2
      ..label = '澳门通交易记录'
      ..response = List<int>.unmodifiable(body)
      ..rawBody = Uint8List.fromList(body)
      ..posType = body[9]
      ..statusCode = LocalHex.readBEInt(body.sublist(0, 2))
      ..terminalHex = LocalHex.bytesToHex(body.sublist(10, 16));
    final timestamp = _parseTimestamp(body.sublist(16));
    if (timestamp != null) row.timestamp = timestamp;
    final delta = amountMinor(row);
    if (delta != null) row.balanceDelta = delta;
    return row;
  }

  /// All known samples have byte 5 zero. A nonzero high byte leaves the
  /// three- and four-byte amount interpretations in disagreement.
  static int? amountMinor(ApduRecord record) {
    final raw = record.rawBody;
    if (raw == null || raw.length != _recordLength || raw[5] != 0) return null;
    final cents = LocalHex.readBEInt(raw.sublist(5, 9)) * 10;
    return switch (raw[9]) {
      0x02 => cents,
      0x06 || 0x09 => -cents,
      _ => null,
    };
  }

  /// 已观察到的澳门通 9F0C 卡片资料为 45 字节，偏移 35..39 是 5 字节
  /// BCD 卡号。长度或 BCD 不符合时保持未知，避免从其他卡版式猜测卡号。
  static String? _parseCardNumber(List<int> proprietary) {
    if (proprietary.length != 45) return null;
    final bytes = proprietary.sublist(35, 40);
    if (bytes.any((b) => !_isBcd(b)) || bytes.every((b) => b == 0)) {
      return null;
    }
    return bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  static DateTime? _parseDate(List<int> bytes) {
    if (bytes.any((b) => !_isBcd(b))) return null;
    final year =
        LocalHex.bcdToInt(bytes[0]) * 100 + LocalHex.bcdToInt(bytes[1]);
    final month = LocalHex.bcdToInt(bytes[2]);
    final day = LocalHex.bcdToInt(bytes[3]);
    if (year == 0 || month < 1 || month > 12 || day < 1 || day > 31) {
      return null;
    }
    final date = DateTime.utc(year, month, day);
    return date.month == month && date.day == day ? date : null;
  }

  static DateTime? _parseTimestamp(List<int> bytes) {
    final date = _parseDate(bytes.sublist(0, 4));
    // Macau has observed UTC+8 year-round since 1980. Preserve the raw
    // date for older records where this fixed offset cannot be assumed.
    if (date == null ||
        date.year < 1980 ||
        bytes.skip(4).any((b) => !_isBcd(b))) {
      return null;
    }
    final hour = LocalHex.bcdToInt(bytes[4]);
    final minute = LocalHex.bcdToInt(bytes[5]);
    final second = LocalHex.bcdToInt(bytes[6]);
    if (hour > 23 || minute > 59 || second > 59) return null;
    return date.add(
      Duration(hours: hour - 8, minutes: minute, seconds: second),
    );
  }

  static bool _isBcd(int value) =>
      ((value >> 4) & 0x0F) <= 9 && (value & 0x0F) <= 9;
}
