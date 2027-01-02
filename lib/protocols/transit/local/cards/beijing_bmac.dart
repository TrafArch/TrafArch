library;

import '../../tunion/tunion_apdu.dart';
import '../../tunion/tunion_codec.dart';
import '../apdu_exchange.dart';
import '../card_aid.dart';
import '../local_card_models.dart';
import '../local_hex.dart';
import 'df1001_directory.dart';

class BeijingBmac {
  BeijingBmac(this._apdu);
  final ApduExchange _apdu;

  static const moduleName = '北京市政交通一卡通（BMAC）';

  Future<bool> select(
    CardInfo info,
    List<ApduRecord> records,
    CardExtras extras,
  ) async {
    final directory = Df1001Directory(_apdu);
    return await directory.select(records) && identify(directory, info, extras);
  }

  static bool identify(
    Df1001Directory directory,
    CardInfo info,
    CardExtras extras,
  ) {
    final issuer = directory.issuer;
    if (issuer == null || issuer.length != 60) return false;
    final serial = issuer.sublist(0, 8);
    final effective = LocalHex.utcBcdDate(issuer.sublist(24, 28));
    final expiry = LocalHex.utcBcdDate(issuer.sublist(28, 32));
    if (!serial.every(TUnionCodec.isBcdByte) ||
        serial.every((b) => b == 0) ||
        effective == null ||
        expiry == null ||
        expiry.isBefore(effective)) {
      return false;
    }
    final basic = directory.basic;
    if (basic == null || basic.length != 32) return false;
    info
      ..isBmac = true
      ..cardNumber = LocalHex.bytesToHex(serial)
      ..rawInfo = List.of(issuer)
      ..cityCode = 1000
      ..issueDate = effective
      ..expiryDate = expiry;
    extras.slots['bmac.issuerRaw'] = LocalHex.bytesToHex(issuer);
    extras.slots['bmac.basicRaw'] = LocalHex.bytesToHex(basic);
    extras.slots['bmac.overdraftRaw'] = TUnionCodec.beInt(basic, 0, 3);
    extras.slots['bmac.transactionCount'] = TUnionCodec.beInt(basic, 3, 2);
    return true;
  }

  Future<void> read(
    CardInfo info,
    List<ApduRecord> records,
    CardExtras extras,
  ) async {
    final read = _apdu.reader(records, strict: true);
    final balance = await read(CardAid.balanceCheck, 'BMAC 余额');
    if (balance != null && balance.length == 4) {
      extras.slots['bmac.balanceRaw'] = LocalHex.bytesToHex(balance);
      final value = TUnionCodec.beInt(balance, 0, 4);
      info.balance = value == 0
          ? -(extras.slots['bmac.overdraftRaw']! as int)
          : value;
    }
    final recharges = <Map<String, Object?>>[];
    extras.slots['bmac.recharges'] = recharges;
    for (var n = 1; n <= 3; n++) {
      // A short, nonempty success belongs to this slot. Check its length
      // here so a malformed entry cannot hide the remaining recharges.
      final raw = await _apdu(
        TUnionApdu.readRecord(0x13, n, le: 23),
        'BMAC 充值 #$n',
        records: records,
      );
      if (raw == null || raw.isEmpty) break;
      final entry = <String, Object?>{
        'recordNumber': n,
        'rawHex': LocalHex.bytesToHex(raw),
      };
      recharges.add(entry);
      if (raw.length != 23) {
        entry['malformed'] = true;
        continue;
      }
      entry.addAll({
        'balanceBeforeRaw': TUnionCodec.beInt(raw, 0, 3),
        'balanceAfterRaw': TUnionCodec.beInt(raw, 3, 3),
        'dateBcd': LocalHex.bytesToHex(raw.sublist(8, 11)),
        'dateBcdValid': _shortDateValid(raw.sublist(8, 11)),
        'terminalHex': LocalHex.bytesToHex(raw.sublist(11, 17)),
      });
      // YY does not establish a century; preserve it without inventing a date.
    }
    final bus = await read(TUnionApdu.readBinary(0x14, le: 24), 'BMAC 公交过程');
    if (bus == null) return;
    extras.slots['bmac.busRaw'] = LocalHex.bytesToHex(bus);
    if (bus.length != 24) return;
    extras.slots['bmac.bus'] = {
      'boardingTimeBcd': LocalHex.bytesToHex(bus.sublist(0, 6)),
      'boardingTimeBcdValid':
          _shortDateValid(bus.sublist(0, 3)) &&
          bus.sublist(3, 6).every(TUnionCodec.isBcdByte) &&
          LocalHex.bcdToInt(bus[3]) < 24 &&
          LocalHex.bcdToInt(bus[4]) < 60 &&
          LocalHex.bcdToInt(bus[5]) < 60,
      'directionRaw': bus[6],
      'lineCode': bus[9] | (bus[10] << 8),
    };
  }

  static bool _shortDateValid(List<int> bytes) =>
      LocalHex.utcBcdDate([0x20, ...bytes]) != null;
}
