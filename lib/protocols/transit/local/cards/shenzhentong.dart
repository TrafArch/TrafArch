library;

import 'dart:typed_data';

import '../../tunion/tunion_apdu.dart';
import '../../tunion/tunion_codec.dart';
import '../apdu_exchange.dart';
import '../card_aid.dart';
import '../local_card_models.dart';
import '../local_hex.dart';

class Shenzhentong {
  Shenzhentong(this._apdu);
  final ApduExchange _apdu;

  static const moduleName = '深圳通（PAY.SZT）';
  static const tuModuleName = '深圳通（交通联合版）';
  static const tuCardNumberPrefix = '31048704';

  static bool matchesTuIdentity({
    required bool confirmed,
    required String? cardNumber,
  }) =>
      confirmed &&
      (tuIdentityDigits(cardNumber?.trim())?.startsWith(tuCardNumberPrefix) ??
          false);

  Future<void> read(
    CardInfo info,
    List<ApduRecord> records, [
    CardExtras? extras,
  ]) async {
    final read = _apdu.reader(records, verbose: true);
    final basic = await read(
      TUnionApdu.readBinary(0x15, le: 32),
      '深圳通基本信息 SFI 15',
    );
    if (basic != null) {
      info.rawInfo = List<int>.of(basic);
      if (basic.length == 32) {
        final serial = basic.sublist(16, 20);
        if (!LocalHex.isUnwrittenIdentifier(serial)) {
          info.cardNumber = TUnionCodec.leInt(serial, 0, 4).toString();
        }
        info.startDate = LocalHex.localBcdTime(basic.sublist(20, 24));
        info.issueDate = info.startDate;
        info.expiryDate = LocalHex.localBcdTime(basic.sublist(24, 28));
      }
    }

    final balance = await read(CardAid.balanceCheck, '深圳通余额');
    if (balance != null) {
      extras?.slots['szt.balanceRaw'] = List<int>.unmodifiable(balance);
      if (balance.length == 4) {
        final raw = LocalHex.readBEInt(balance);
        info.balance = decodeWalletBalance(raw);
        extras?.slots['szt.balanceHexFen'] = raw;
        extras?.slots['szt.balanceBcdFen'] =
            balance.every(TUnionCodec.isBcdByte)
            ? TUnionCodec.bcdToInt(balance)
            : null;
        extras?.slots['szt.balanceBit31'] = raw >> 31;
        extras?.slots['szt.balanceEncoding'] = 'binary-be-signed31';
      }
    }

    const label = '深圳通交易记录 SFI 18';
    for (var number = 1; number <= 20; number++) {
      final raw = await _apdu(
        TUnionApdu.readRecord(0x18, number),
        label,
        records: records,
      );
      if (raw == null) break;
      final record = ApduRecord()
        ..recordNumber = number
        ..fileSelector = 0xC4
        ..label = label
        ..response = List<int>.unmodifiable(raw)
        ..rawBody = Uint8List.fromList(raw);
      records.add(record);
      if (raw.length != 23) {
        record.hasError = true;
        continue;
      }
      final kind = raw[9];
      final timestamp = LocalHex.localBcdTime(raw.sublist(16, 23));
      final terminal = raw.sublist(10, 16);
      final validTerminal = terminal.every(TUnionCodec.isBcdByte);
      record
        ..posType = kind
        ..timestamp = timestamp ?? DateTime.fromMillisecondsSinceEpoch(0)
        ..terminalHex = validTerminal ? LocalHex.bytesToHex(terminal) : null
        ..identity = List<int>.of(raw)
        ..hasError = timestamp == null || !validTerminal;
      if (kind == 0x09 || kind == 0x02) {
        final amount = LocalHex.readBEInt(raw.sublist(5, 9));
        record
          ..type = 2
          ..balanceDelta = kind == 0x09 ? -amount : amount;
      }
    }
  }

  /// PAY.SZT compatibility: exclude bit 31, then read signed 31-bit binary fen.
  /// Metrodroid b910c1806fd86aa545223baf1d21fc5afe68eee2:
  /// NewShenzhenTransitData -> ChinaTransitData.parseBalance -> signed bits 1..31.
  /// This is an implementation reference, not a current Shenzhen standard.
  /// BCD is retained only as a diagnostic candidate, never auto-selected.
  static int decodeWalletBalance(int raw) => raw.toSigned(31);

  Future<bool> select(CardInfo info, List<ApduRecord> records) async {
    final r = await _apdu(CardAid.paySzt, 'SELECT SZT', records: records);
    if (r == null) return false;
    info.isSZT = true;
    return true;
  }
}
