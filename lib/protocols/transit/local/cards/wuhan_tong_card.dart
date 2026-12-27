library;

import '../../../bytes.dart';
import '../apdu_exchange.dart';
import '../card_aid.dart';
import '../local_card_models.dart';
import '../local_hex.dart';
import '../../tunion/tunion_codec.dart';

/// 老版武汉通（WHCTC，非接触 CPU 卡）。
///
/// 该卡需先读取 MF 下的 SFI 10 与 SFI 5，
/// 再选择应用 `AP1.WHCTC` 才能读取钱包与流水。只在 `AP1.WHCTC` 选择成功
/// 后认领卡片，避免普通卡片被误判；完成认领后即使后续读取失败也应作为
/// 地方卡返回。
class WuhanTongCard {
  WuhanTongCard(this._apdu);
  final ApduExchange _apdu;

  static const int _sfiSerial = 10;
  static const int _sfiInfo = 5;
  static const int _sfiLog = 24;
  static const int _maxLogs = 10;
  static const int _recordLength = 23;
  static const int cityCode = 5210;

  /// WHCTC SFI 24 stores the on-card sequence in the first two bytes.
  static int? transactionSequence(List<int>? body) =>
      body != null && body.length == _recordLength
      ? (body[0] << 8) | body[1]
      : null;

  /// 探测并读取卡号 / 有效期 / 余额；应用选择失败返回 false（继续后续探测）。
  Future<bool> probe(CardInfo info, List<ApduRecord> records) async {
    List<int>? serial;
    List<int>? infoFile;
    if (await _apdu(CardAid.selectMf, 'SELECT MF', records: records) != null) {
      serial = await _apdu(
        const [0x00, 0xB0, 0x80 | _sfiSerial, 0x00, 0x00],
        'WHCTC MF / SFI 10',
        records: records,
        verbose: true,
      );
      infoFile = await _apdu(
        const [0x00, 0xB0, 0x80 | _sfiInfo, 0x00, 0x00],
        'WHCTC MF / SFI 5',
        records: records,
        verbose: true,
      );
    }
    final selected = await _apdu(
      CardAid.payWhctc,
      'SELECT AP1.WHCTC',
      records: records,
    );
    if (selected == null) return false;

    info.isWHCTC = true;
    info.cityCode = cityCode;
    info.rawInfo = infoFile;
    if (serial != null && serial.length >= 5) {
      final number = serial.sublist(0, 5);
      if (!LocalHex.isUnwrittenIdentifier(number)) {
        info.cardNumber = LocalHex.bytesToHex(number);
      }
    }
    if (infoFile != null && infoFile.length >= 20) {
      info.expiryDate = _bcdDate(infoFile.sublist(16, 20));
      info.startDate = startDateFromInfoFile(infoFile);
    }

    final balance = await _apdu(
      CardAid.balanceCheck,
      'BALANCE CHECK',
      records: records,
    );
    if (balance != null && balance.length == 4) {
      info.balance = _balanceOf(balance.sublist(0, 4));
    }
    return true;
  }

  /// 读取 SFI 24 的完整前缀，再逐槽补读至文件末尾、回卷或第 10 槽。
  Future<void> readLogs(
    CardInfo info,
    List<ApduRecord> records, [
    CardExtras? extras,
  ]) async {
    final logStart = records.length;
    int appendBulk(List<int> whole) {
      final count = (whole.length ~/ _recordLength).clamp(0, _maxLogs);
      for (var i = 0; i < count; i++) {
        _appendLog(
          records,
          whole.sublist(i * _recordLength, (i + 1) * _recordLength),
          i + 1,
        );
      }
      // A short response can end exactly at a record boundary. Empty slots
      // still count when determining the next physical record number.
      return count + 1;
    }

    const bulkSelector = (_sfiLog << 3) | 0x05;
    final int nextRecord;
    try {
      final whole = await _apdu(
        const [0x00, 0xB2, 0x01, bulkSelector, 0x00],
        '0x18#WHCTC',
        records: records,
      );
      nextRecord = whole == null ? 1 : appendBulk(whole);
    } on ApduTransportException catch (error) {
      if (error.interruptedPrefix case final prefix?) {
        appendBulk(prefix);
        records.add(
          ApduRecord()
            ..fileSelector = bulkSelector
            ..response = prefix
            ..hasError = true
            ..label = '0x18#WHCTC（批量续帧中断）',
        );
      }
      rethrow;
    }

    final firstBulkLog = records.skip(logStart).firstOrNull?.response;
    var singleSlotsOnly = nextRecord == 1;
    for (var recNo = nextRecord; recNo <= _maxLogs; recNo++) {
      final resp = await _apdu(
        [0x00, 0xB2, recNo, (_sfiLog << 3) | 0x04, 0x00],
        '0x18#WHCTC',
        records: records,
      );
      if (resp == null || resp.isEmpty) break;
      if (resp.length != _recordLength) {
        singleSlotsOnly = false;
        records.add(
          ApduRecord()
            ..recordNumber = recNo
            ..fileSelector = (_sfiLog << 3) | 0x04
            ..response = resp
            ..hasError = true
            ..label = '0x18#WHCTC（长度异常）',
        );
        extras?.slots['wuhan.recordIssue'] ??=
            '武汉通 0x18 第 $recNo 槽长度 ${resp.length}，预期 $_recordLength';
        // A short slot need not end the file. A longer reply is ambiguous
        // and may repeat the entire file regardless of P1.
        if (resp.length > _recordLength) break;
        continue;
      }
      if (firstBulkLog != null && bytesEqual(resp, firstBulkLog)) break;
      _appendLog(records, resp, recNo);
    }

    // Some cards can ignore P1. Only a full sweep of identical individual
    // replies, including sequence and time, lacks independent slot evidence.
    // Preserve all observations on a normal end, interruption or bulk read.
    if (!singleSlotsOnly || records.length - logStart != _maxLogs) return;
    final first = records[logStart].response!;
    final rest = records.skip(logStart + 1);
    if (rest.any((row) => !bytesEqual(first, row.response!))) return;
    extras?.slots['wuhan.recordIssue'] =
        '武汉通逐槽读取的 10 条流水原文完全相同，无法核实独立槽位，仅确认一笔。';
    for (final row in rest) {
      row
        ..type = 0
        ..balanceDelta = 0
        ..hasError = true
        ..label = '0x18#WHCTC（重复响应原文）';
    }
  }

  void _appendLog(List<ApduRecord> records, List<int> raw, int recordNumber) {
    final amount = _signed32(LocalHex.readBEInt(raw.sublist(5, 9)));
    if (amount <= 0) return;
    final type = raw[9] & 0xFF;
    final isExpense = type == 0x06 || type == 0x09;
    records.add(
      ApduRecord()
        ..recordNumber = recordNumber
        ..fileSelector = (_sfiLog << 3) | 0x04
        ..response = raw
        ..identity = raw.sublist(5, 23)
        ..label = '0x18#WHCTC'
        ..type = 2
        ..posType = type
        ..terminalHex = LocalHex.bytesToHex(raw.sublist(10, 16))
        ..balanceDelta = isExpense ? -amount : amount
        ..timestamp =
            _bcdDateTime(raw.sublist(16, 22)) ??
            DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  /// 4 字节大端余额（分）；高位为负值时按有符号数解释，
  /// 并兼容以 0x80 为符号位的余额表示。
  static int _balanceOf(List<int> bytes) {
    var value = LocalHex.readBEInt(bytes);
    if ((value & 0x80000000) != 0) value -= 0x100000000;
    if (value > 1000000 || value < -1000000) {
      final shifted = (value + 0x80000000) & 0xFFFFFFFF;
      value = (shifted & 0x80000000) != 0 ? shifted - 0x100000000 : shifted;
    }
    return value;
  }

  static int _signed32(int raw) =>
      (raw & 0x80000000) != 0 ? raw - 0x100000000 : raw;

  /// Validity start in the Wuhan MF / SFI 5 file, including archived bytes.
  static DateTime? startDateFromInfoFile(List<int>? file) =>
      file != null && file.length >= 24 ? _bcdDate(file.sublist(20, 24)) : null;

  static DateTime? _bcdDate(List<int> bytes) {
    if (bytes.length != 4 || !bytes.every(TUnionCodec.isBcdByte)) return null;
    final year =
        LocalHex.bcdToInt(bytes[0]) * 100 + LocalHex.bcdToInt(bytes[1]);
    final month = LocalHex.bcdToInt(bytes[2]);
    final day = LocalHex.bcdToInt(bytes[3]);
    final date = DateTime(year, month, day);
    return year > 0 &&
            date.year == year &&
            date.month == month &&
            date.day == day
        ? date
        : null;
  }

  static DateTime? _bcdDateTime(List<int> bytes) {
    if (bytes.length != 6 || !bytes.every(TUnionCodec.isBcdByte)) return null;
    final date = _bcdDate(bytes.sublist(0, 4));
    if (date == null) return null;
    final hour = LocalHex.bcdToInt(bytes[4]);
    final minute = LocalHex.bcdToInt(bytes[5]);
    if (hour > 23 || minute > 59) return null;
    return DateTime(date.year, date.month, date.day, hour, minute);
  }
}
