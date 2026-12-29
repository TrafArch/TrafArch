library;

import 'dart:math' show max;
import 'dart:typed_data';

import '../../../bytes.dart';
import '../../tunion/tunion_apdu.dart';
import '../../tunion/tunion_codec.dart';
import '../apdu_exchange.dart';
import '../card_aid.dart';
import '../local_card_models.dart';
import '../local_hex.dart';

class LingnanTong {
  LingnanTong(this._apdu, {DateTime Function()? today})
    : _today = today ?? DateTime.now;

  final ApduExchange _apdu;
  final DateTime Function() _today;

  static bool isBlankFare(List<int> body) =>
      body.length >= 23 && LocalHex.isUnwrittenIdentifier(body);

  static bool matchesTuIdentity({
    required bool confirmed,
    required String? cardNumber,
  }) {
    if (!confirmed) return false;
    final number = tuIdentityDigits(cardNumber);
    if (number == null) return false;
    // Wuyi Tong (31048710) has been observed with both PAY.APPY/TICL and TU.
    return const [
      '31048703',
      '31048709',
      '31048710',
      '31048724',
    ].any(number.startsWith);
  }

  Future<bool> selectAppy(List<ApduRecord> records, [CardExtras? extras]) =>
      _select(CardAid.payAppy, 'appy', records, extras ?? CardExtras());

  Future<bool> selectTicl(List<ApduRecord> records, CardExtras extras) =>
      _select(CardAid.payTicl, 'ticl', records, extras);

  // Both application names are eight bytes. Keep shared Case 3 AIDs unchanged;
  // LNT needs Case 4 (Le=00) before any MF or TU selection.
  Future<bool> _select(
    List<int> aid,
    String name,
    List<ApduRecord> records,
    CardExtras extras,
  ) async {
    extras.slots['lnt.${name}Confirmed'] = false;
    final attempts = <Map<String, Object?>>[];
    extras.slots['lnt.${name}Select'] = attempts;
    final directory = 'PAY.${name.toUpperCase()}';
    for (final command in [
      <int>[...aid, 0x00],
      aid,
    ]) {
      final evidence = <String, Object?>{'command': compactHex(command)};
      attempts.add(evidence);
      final result = await _apdu.exchange(
        command,
        policy: const ExchangePolicy(correctContinuationLe: true),
      );
      final response = result.response;
      evidence['statusWord'] = response?.statusWord;
      evidence['response'] = response == null
          ? null
          : List<int>.of(response.raw);
      evidence['selected'] = result.isSuccess;
      if (response != null) {
        records.add(
          ApduRecord.frame(
            compactHex(command),
            response.raw,
            'SELECT $directory',
            directory: directory,
          ),
        );
      }
      if (result.isSuccess) {
        extras.slots['lnt.${name}Confirmed'] = true;
        return true;
      }
      // Only a real status rejection permits the single no-Le compatibility try.
      if (response == null) return false;
    }
    return false;
  }

  Future<void> read(
    CardInfo info,
    List<ApduRecord> records,
    CardExtras extras,
  ) async {
    await readAppy(info, records, extras);
    if (await selectTicl(records, extras)) {
      await readTicl(
        info,
        records,
        extras,
        appyStats: extras.slots['lnt.statsRaw'] as List<int>?,
        issueDate: info.issueDate,
      );
    }
  }

  Future<void> readAppy(
    CardInfo info,
    List<ApduRecord> records,
    CardExtras extras,
  ) async {
    info.isYCT = true;
    info.isLNT = true;
    // Only an explicit card status failure permits another info-file variant.
    for (final command in const [
      [0x00, 0xB0, 0x95, 0x00, 0x46],
      [0x00, 0xB0, 0x95, 0x40, 0x46],
      [0x00, 0xB0, 0x95, 0x00, 0x00],
      [0x00, 0xB0, 0x2D, 0x40, 0x46],
    ]) {
      final result = await _apdu.exchange(command);
      final response = result.response;
      if (response == null) break;
      if (!result.isSuccess) continue;
      final body = response.data;
      info.rawInfo = List<int>.of(body);
      extras.slots['lnt.infoRaw'] = List<int>.of(body);
      records.add(
        ApduRecord.frame(
          compactHex(command),
          response.raw,
          '岭南通基本信息',
          directory: 'PAY.APPY',
        ),
      );
      final decoded = decodeAppyInfo(body);
      info.cardNumber = decoded.cardNumber ?? info.cardNumber;
      if (body.length >= 27) info.issueDate = decoded.issueDate;
      if (body.length >= 31) info.expiryDate = decoded.expiryDate;
      if (decoded.issuerCode case final issuer?) info.issuerCode = issuer;
      if (body.length < 52) extras.slots['lnt.infoShort'] = true;
      break;
    }

    final stats = await _readStats(records);
    if (stats != null) extras.slots['lnt.statsRaw'] = stats;
  }

  static ({
    String? cardNumber,
    DateTime? issueDate,
    DateTime? expiryDate,
    String? issuerCode,
  })
  decodeAppyInfo(List<int> body) {
    final serial = body.length < 16 ? null : body.sublist(11, 16);
    final number = serial == null || LocalHex.isUnwrittenIdentifier(serial)
        ? null
        : compactHex(serial);
    DateTime? date(int offset) => body.length < offset + 4
        ? null
        : LocalHex.utcBcdDate(body.sublist(offset, offset + 4));
    return (
      cardNumber: number != null && RegExp(r'^[0-9]+$').hasMatch(number)
          ? number
          : null,
      issueDate: date(23),
      expiryDate: date(27),
      issuerCode: body.length < 52 ? null : compactHex(body.sublist(48, 52)),
    );
  }

  static int? decodeWalletBalance(List<int> balance) {
    if (balance.length != 4) return null;
    final raw = TUnionCodec.beInt(balance, 0, 4);
    final low = raw & 0x7FFFFFFF;
    return raw & 0x80000000 == 0
        ? raw
        : low <= 1000000
        ? low
        : raw - 0x100000000;
  }

  Future<List<int>?> _readStats(List<ApduRecord> records) => _apdu.call(
    TUnionApdu.readRecord(8, 1, le: 22),
    'LNT monthly statistics',
    records: records,
    verbose: true,
  );

  Future<void> readTicl(
    CardInfo info,
    List<ApduRecord> records,
    CardExtras extras, {
    List<int>? appyStats,
    DateTime? issueDate,
  }) async {
    info.isYCT = true;
    info.isLNT = true;
    info.currencyCode = 'CNY';
    var monthly = appyStats;
    if (monthly == null || monthly.length < 5) {
      monthly = await _readStats(records);
      if (monthly != null) extras.slots['lnt.statsRaw'] = monthly;
    }
    final statsMonth = LocalHex.statsMonth(monthly, 3);
    extras.slots['lnt.statsMonth'] = statsMonth;
    final balance = await _apdu.call(
      CardAid.balanceCheck,
      'LNT balance',
      records: records,
      verbose: true,
    );
    if (balance != null) {
      extras.slots['lnt.balanceRaw'] = List<int>.of(balance);
      if (decodeWalletBalance(balance) case final decoded?) {
        info.balance = decoded;
      } else {
        extras.slots['lnt.balanceShortOrInvalid'] = true;
      }
    }

    final fares = <ApduRecord>[];
    final metadata = <Map<String, Object?>>[];
    extras.slots['lnt.transactions'] = metadata;
    for (var n = 1; n <= 30; n++) {
      final body = await _apdu(
        TUnionApdu.readRecord(0x18, n, le: 23),
        'LNT transaction $n',
      );
      if (body == null || body.isEmpty) break;
      if (body.length != 23) {
        records.add(
          ApduRecord()
            ..directory = 'PAY.TICL'
            ..recordNumber = n
            ..fileSelector = 0xC4
            ..rawBody = Uint8List.fromList(body)
            ..hasError = true
            ..label = '岭南通交易记录（长度异常）',
        );
        extras.slots['lingnan.recordIssue'] ??=
            '岭南通 0x18 第 $n 槽长度 ${body.length}，预期 23';
        // A short response affects only this slot. An oversized reply can
        // repeat the whole file, including fares already counted.
        if (body.length > 23) break;
        continue;
      }
      if (isBlankFare(body)) continue;
      final type = body[9];
      final subtype = body[22];
      final amount = TUnionCodec.beInt(body, 6, 3);
      final record = ApduRecord.purse(body, n)
        ..directory = 'PAY.TICL'
        ..type = 2
        ..rawBody = Uint8List.fromList(body)
        ..balanceDelta = type == 0x02 ? amount : -amount
        ..isMetro = type == 0x09 && const [0x11, 0x17, 0x31].contains(subtype);
      records.add(record);
      fares.add(record);
      metadata.add({
        'recordNumber': n,
        'rawBody': List<int>.of(body),
        'rawMonthDay': compactHex(body.sublist(18, 20)),
        'rawTime': compactHex(body.sublist(20, 23)),
        'subtype': subtype,
        'secondsKnown': false,
        'balanceKnown': false,
        'direction': record.isMetro
            ? (subtype == 0x11 ? 'entry' : 'exit')
            : null,
        'yearInferred': true,
      });
      // Update immediately so a later transport failure still leaves partial dates.
      _dateFares(fares, metadata, statsMonth, issueDate);
    }
  }

  void _dateFares(
    List<ApduRecord> fares,
    List<Map<String, Object?>> metadata,
    int? statsMonth,
    DateTime? issue,
  ) {
    final now = _today();
    final today = DateTime.utc(now.year, now.month, now.day);
    final lower = issue == null
        ? null
        : DateTime.utc(issue.year, issue.month, issue.day);
    final bySlot = <_FareDay?>[];
    int? newer;
    var offset = 0;
    for (final record in fares) {
      final body = record.rawBody!;
      final month = LocalHex.checkedBcd(body[18]);
      final day = LocalHex.checkedBcd(body[19]);
      if (month == null ||
          day == null ||
          LocalHex.utcDay(2000, month, day) == null) {
        bySlot.add(null);
        continue;
      }
      final mmdd = month * 100 + day;
      if (newer != null && mmdd > newer) offset--;
      bySlot.add((month: month, day: day, offset: offset));
      newer = mmdd;
    }
    final days = bySlot.nonNulls.toList(growable: false);
    DateTime? at(_FareDay d, int base) =>
        LocalHex.utcDay(base + d.offset, d.month, d.day);
    bool bounded(int base) => days.every((d) {
      final date = at(d, base);
      return date != null &&
          !date.isAfter(today) &&
          (lower == null || !date.isBefore(lower));
    });
    // Prefer a matching statistics month, then the first bounded year
    // after it. Fall back to the most recent plausible year.
    (int?, String) chooseYear() {
      if (days.isEmpty) return (null, 'unknown');
      if (statsMonth != null) {
        for (final d in days) {
          if (d.month != statsMonth % 100) continue;
          final year = statsMonth ~/ 100 - d.offset;
          if (bounded(year)) return (year, 'statistics-month-match');
        }
        final oldest = days.last;
        var year = statsMonth ~/ 100 - oldest.offset;
        final day = at(oldest, year);
        if (day == null || day.year * 100 + day.month <= statsMonth) year++;
        if (lower != null) {
          year = max(year, lower.year - oldest.offset);
          if (at(oldest, year)?.isBefore(lower) ?? false) year++;
        }
        if (bounded(year)) return (year, 'after-statistics-month');
      }
      final minimum = lower?.year ?? 1;
      for (var year = today.year; year >= minimum; year--) {
        if (bounded(year)) return (year, 'today');
      }
      return (null, 'unknown');
    }

    final (base, basis) = chooseYear();
    final todayIso = today.toIso8601String();
    final issueIso = lower?.toIso8601String();
    for (var i = 0; i < fares.length; i++) {
      final b = fares[i].rawBody!;
      final hour = LocalHex.checkedBcd(b[20]);
      final minute = LocalHex.checkedBcd(b[21]);
      final d = bySlot[i];
      final day = base == null || d == null ? null : at(d, base);
      final valid =
          day != null &&
          hour != null &&
          hour < 24 &&
          minute != null &&
          minute < 60;
      fares[i].timestamp = valid
          ? DateTime.utc(day.year, day.month, day.day, hour, minute)
          : DateTime.fromMillisecondsSinceEpoch(0);
      metadata[i]['yearBasis'] = basis;
      metadata[i]['inferredYear'] = day?.year;
      metadata[i]['dateUncertain'] = true;
      metadata[i]['invalidOrUnboundedDate'] = !valid;
      metadata[i]['statsMonth'] = statsMonth;
      metadata[i]['issueDate'] = issueIso;
      metadata[i]['today'] = todayIso;
    }
  }
}

typedef _FareDay = ({int month, int day, int offset});
