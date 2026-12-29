library;

import '../../../bytes.dart';
import '../../tunion/tunion_apdu.dart';
import '../apdu_exchange.dart';
import '../card_aid.dart';
import '../local_card_models.dart';
import '../local_hex.dart';

/// 老版武汉通（WHCTC，非接触 CPU 卡）。
///
/// 该卡需先读取 MF 下的 SFI 10 与 SFI 5，
/// 再选择应用 `AP1.WHCTC` 才能读取钱包与流水。只在 `AP1.WHCTC` 选择成功
/// 后认领卡片，避免普通卡片被误判；完成认领后即使后续读取失败也应作为
/// 地方卡返回。
class WuhanTongCard {
  WuhanTongCard(this._apdu);
  final ApduExchange _apdu;

  static const int _sfiLog = 24;
  static const _singleSelector = (_sfiLog << 3) | 0x04;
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
    final read = _apdu.reader(records);
    if (await read(CardAid.selectMf, 'SELECT MF') != null) {
      Future<List<int>?> file(int sfi) => _apdu(
        TUnionApdu.readBinary(sfi, le: 0),
        'WHCTC MF / SFI $sfi',
        records: records,
        verbose: true,
      );
      serial = await file(10);
      infoFile = await file(5);
    }
    final selected = await read(CardAid.payWhctc, 'SELECT AP1.WHCTC');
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
      info.expiryDate = LocalHex.localBcdTime(infoFile.sublist(16, 20));
      info.startDate = startDateFromInfoFile(infoFile);
    }

    final balance = await read(CardAid.balanceCheck, 'BALANCE CHECK');
    if (balance != null && balance.length == 4) {
      info.balance = _balanceOf(balance);
    }
    return true;
  }

  /// 读取 SFI 24 的完整前缀，再逐槽补读至文件末尾、回卷或第 10 槽。
  Future<void> readLogs(
    CardInfo info,
    List<ApduRecord> records, [
    CardExtras? extras,
  ]) async {
    final read = _apdu.reader(records);
    const label = '0x18#WHCTC';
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

    final bulk = TUnionApdu.readRecord(_sfiLog, 1, mode: 5);
    final int nextRecord;
    try {
      final whole = await read(bulk, label);
      nextRecord = whole == null ? 1 : appendBulk(whole);
    } on ApduTransportException catch (error) {
      if (error.interruptedPrefix case final prefix?) {
        appendBulk(prefix);
        records.add(
          ApduRecord()
            ..fileSelector = bulk[3]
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
      final resp = await read(TUnionApdu.readRecord(_sfiLog, recNo), label);
      if (resp == null || resp.isEmpty) break;
      if (resp.length != _recordLength) {
        singleSlotsOnly = false;
        records.add(
          ApduRecord()
            ..recordNumber = recNo
            ..fileSelector = _singleSelector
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
    final amount = LocalHex.readBEInt(raw.sublist(5, 9)).toSigned(32);
    if (amount <= 0) return;
    final row = ApduRecord.purse(
      raw,
      recordNumber,
      fileSelector: _singleSelector,
    );
    final isExpense = row.posType == 0x06 || row.posType == 0x09;
    records.add(
      row
        ..response = raw
        ..identity = raw.sublist(5, 23)
        ..label = '0x18#WHCTC'
        ..type = 2
        ..balanceDelta = isExpense ? -amount : amount
        ..timestamp =
            LocalHex.localBcdTime(raw.sublist(16, 22)) ??
            DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  /// 4 字节大端余额（分）；高位为负值时按有符号数解释，
  /// 并兼容以 0x80 为符号位的余额表示。
  static int _balanceOf(List<int> bytes) {
    final value = LocalHex.readBEInt(bytes).toSigned(32);
    return value.abs() > 1000000 ? (value + 0x80000000).toSigned(32) : value;
  }

  /// Validity start in the Wuhan MF / SFI 5 file, including archived bytes.
  static DateTime? startDateFromInfoFile(List<int>? file) =>
      file != null && file.length >= 24
      ? LocalHex.localBcdTime(file.sublist(20, 24))
      : null;
}
