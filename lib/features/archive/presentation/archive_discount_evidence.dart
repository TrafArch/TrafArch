import '../../../protocols/bytes.dart';
import '../../../protocols/transit/tunion/tunion_codec.dart';
import '../../transit_analysis/monthly_benefits.dart';
import '../../transit_analysis/transaction_scene.dart';
import '../domain/card_session_snapshot.dart';
import '../application/cu_archive_projection.dart';

final _hex = RegExp(r'^[0-9a-fA-F]+$');
String? _body(Object? data, int length) {
  if (data is! String) return null;
  final text = data.replaceAll(' ', '').toUpperCase();
  return text.length == length * 2 && _hex.hasMatch(text) ? text : null;
}

List<int>? _bytes(Object? data, int length) {
  final text = _body(data, length);
  if (text == null) return null;
  return [
    for (var i = 0; i < text.length; i += 2)
      int.parse(text.substring(i, i + 2), radix: 16),
  ];
}

String civilStamp(DateTime t) =>
    t.toIso8601String().substring(0, 19).replaceAll(RegExp('[^0-9]'), '');

String? _packedTime(List<int> bytes) {
  final bits = readBigEndian(bytes, 10, 5) >> 2;
  var year = bits >> 26;
  if (year < 100) year += 2000;
  if (year < 2000 || year >= 2100) return null;
  final fields = [
    year ~/ 100,
    year % 100,
    bits >> 22 & 15,
    bits >> 17 & 31,
    bits >> 12 & 31,
    bits >> 6 & 63,
    bits & 63,
  ];
  final bcd = [for (final n in fields) (n ~/ 10 << 4) | (n % 10)];
  if (TUnionCodec.parseBcdDateTime(bcd, utcOffsetMinutes: 0) == null) {
    return null;
  }
  return compactHex(bcd);
}

TransactionScene? shanghaiScene(int? subtype) => switch (subtype) {
  0x01 || 0x05 || 0x09 || 0x28 => TransactionScene.bus,
  0x07 || 0x11 || 0x26 || 0x35 => TransactionScene.metro,
  0x31 || 0x34 => TransactionScene.ferry,
  0x41 => TransactionScene.taxi,
  0x51 => TransactionScene.highway,
  0x52 => TransactionScene.parking,
  0x53 => TransactionScene.customBus,
  0x63 => TransactionScene.fuel,
  0x64 => TransactionScene.convenienceStore,
  _ => null,
};

/// All joins are confined to one capture. Never borrow an app or a newer
/// monthly counter from another read, even when the card number is identical.
class ArchiveDiscountEvidence {
  ArchiveDiscountEvidence(this.snapshot);
  final CardSessionSnapshot snapshot;
  Map? _app(String id) {
    final apps = snapshot.extensions['applicationEvidence'];
    if (apps is! List) return null;
    return apps
        .whereType<Map>()
        .where((e) => e['confirmed'] == true && e['appId'] == id)
        .singleOrNull;
  }

  Map _files(String id) {
    final data = _app(id)?['observations'];
    return data is Map ? data : const {};
  }

  late final _tu = _files('tu');
  late final _cu = _files('cu');
  late final issuer = _issuer();
  String? _issuer() {
    final data = _bytes(_tu['SFI 0x15'], 30);
    if (data == null) return null;
    final city = bcdDigits(data.sublist(2, 4));
    return city == '0000' || city == '9999' ? null : city;
  }

  late final management = _management();
  (String?, int)? _management() {
    final cities = <String>{};
    final kinds = <int>{};
    for (final key in [
      'SFI 0x17',
      for (var i = 1; i <= 10; i++) 'SFI 0x17 #$i',
    ]) {
      final text = _tu[key];
      if (text is! String) continue;
      final raw = text.replaceAll(' ', '');
      if (raw.length < 22 || raw.length.isOdd || !_hex.hasMatch(raw)) continue;
      final data = _bytes(raw.substring(0, 22), 11)!;
      final city = bcdDigits(data.sublist(6, 8));
      if (city != null && city != '0000' && city != '9999') {
        cities.add(city);
      }
      if (data[10] != 0 && data[10] != 255) kinds.add(data[10]);
    }
    return kinds.length == 1 ? (cities.singleOrNull, kinds.single) : null;
  }

  Iterable<String> _wallet(bool cu) sync* {
    if (!cu) {
      for (final t in snapshot.trips) {
        if (_body(t.rawHex, 23) case final raw?) yield raw;
      }
    } else {
      final projection = snapshot.extensions['cuProjection'];
      if (projection is! Map || projection['transactions'] is! List) return;
      for (final item
          in (projection['transactions'] as List).whereType<Map>()) {
        final record = item['record'];
        if (item['sfi'] != 0x18 || record is! Map) continue;
        if (_body(record['rawHex'], 23) case final raw?) yield raw;
      }
    }
  }

  late final _cuTypes = _subtypes(true);
  late final _tuTypes = _subtypes(false);
  Map<String, int> _subtypes(bool cu) {
    final files = cu ? _cu : _tu;
    final result = <String, int>{};
    if (!files.containsKey('benefit.sh.07.1')) return result;
    final rows = _wallet(cu).toList()
      ..sort((a, b) => b.substring(32).compareTo(a.substring(32)));
    final byTime = <String, List<String>>{};
    for (final raw in rows) {
      (byTime[raw.substring(32)] ??= []).add(raw);
    }
    // Keep the auxiliary cursor when a wallet row does not match. Neither
    // physical slot equality nor a nearest timestamp is evidence of a join.
    var cursor = 1;
    for (final entry in byTime.entries) {
      final extra = _bytes(files['benefit.sh.07.$cursor'], 16);
      if (extra == null) break;
      final stamp = _packedTime(extra);
      if (stamp != entry.key) continue;
      cursor++;
      final next = _bytes(files['benefit.sh.07.$cursor'], 16);
      if (entry.value.length != 1 ||
          next != null && _packedTime(next) == stamp) {
        break;
      }
      if (shanghaiScene(extra[0]) != null) {
        result[entry.value.single] = extra[0];
      }
    }
    return result;
  }

  int? subtype(bool cu, Object? wallet, DateTime time) {
    final raw = _body(wallet, 23);
    if (raw == null || raw.substring(32) != civilStamp(time)) return null;
    return (cu ? _cuTypes : _tuTypes)[raw];
  }

  // A tap may carry a provisional debit. Only refine benefit eligibility;
  // these side witnesses never pair rides or create a second ledger entry.
  ({bool entry, bool exit}) shanghaiSide(
    bool cu,
    Object? wallet,
    DateTime time,
  ) {
    final raw = _body(wallet, 23);
    if (raw == null || raw.substring(32) != civilStamp(time)) {
      return (entry: false, exit: false);
    }
    final files = cu ? _cu : _tu;
    bool match(String key) {
      final data = _body(files['benefit.sh.$key'], 16);
      return data != null &&
          !data.startsWith('00') &&
          !data.startsWith('FF') &&
          data.substring(2, 12) == raw.substring(34, 44) &&
          data.substring(12, 18) == raw.substring(26, 32) &&
          !const {'000000', 'FFFFFF'}.contains(raw.substring(26, 32));
    }

    final entry = match('11.1') || match('14.4');
    final exit = match('11.2') || match('14.5');
    if (!entry && !exit) return (entry: false, exit: false);
    final unique = _wallet(cu)
        .where(
          (r) =>
              r.substring(26, 32) == raw.substring(26, 32) &&
              r.substring(34, 44) == raw.substring(34, 44),
        )
        .singleOrNull;
    if (unique != raw || entry && exit) return (entry: true, exit: false);
    return (entry: entry, exit: exit);
  }

  late final _cycles = [
    for (final t in snapshot.processTrips) ?_body(t.rawHex, 48),
  ];
  late final _cuStart = _start(true);
  late final _tuStart = _start(false);
  String? _start(bool cu) {
    final nj = !cu && issuer == '3010';
    final data = nj
        ? _bytes(_tu['benefit.nj.07.1'], 64)
        : _bytes((cu ? _cu : _tu)['benefit.sh.10.2'], 16);
    if (data == null || data[3] == 0 || nj && data[3] != 0x20) return null;
    final needle = compactHex(data.sublist(3, nj ? 10 : 7));
    final candidates = cu ? _wallet(true) : _cycles;
    final offset = cu
        ? 36
        : nj
        ? 50
        : 54;
    return candidates
        .where((raw) => raw.startsWith(needle, offset))
        .singleOrNull;
  }

  bool matchesStart(bool cu, Object? body, DateTime time) {
    final raw = _body(body, cu ? 23 : 48);
    return raw != null &&
        raw == (cu ? _cuStart : _tuStart) &&
        raw.startsWith(civilStamp(time), cu ? 32 : 50);
  }

  late final cuTotal = _shanghai(_cu);
  late final tuTotal = switch (issuer) {
    '2900' => _shanghai(_tu),
    '3010' => _nanjing(),
    '1000' =>
      _beijingTu(_tu['benefit.bj.08.1']) ??
          _beijingTu(_files('mot_bmac')['SFI 0x03 #1']),
    _ => null,
  };
  late final localTotal = _beijingLocal();

  // Counters are card observations, not proof of a discount on any ride.
  // Always name the wallet and the actual counter month, even for old cards.
  Map<String, String> cardCounters() {
    final fields = <String, String>{};
    void add(String wallet, MonthlyTotal? total, [Map? files]) {
      if (total == null) return;
      final month = '${total.date.year}年${total.date.month}月';
      final count = _bytes(files?['benefit.sh.11.2'], 16)?[11];
      final amount = (total.amountFen / 100).toStringAsFixed(2);
      fields['$wallet 月累计'] =
          '$month · ¥$amount${count == null ? '' : ' · $count 次'}';
    }

    if (CuArchiveProjection.issuerCity(snapshot) == '2000') {
      add('上海 CU', cuTotal, _cu);
    }
    switch (issuer) {
      case '2900':
        add('上海 TU', tuTotal, _tu);
      case '3010':
        add('南京 TU', tuTotal);
      case '1000':
        add('北京 TU', tuTotal);
    }
    add('北京本地卡', localTotal);
    return fields;
  }

  MonthlyTotal? _total(List<int> date, int amount) {
    final t = TUnionCodec.parseBcdDateTime([
      ...date,
      0,
      0,
      0,
    ], utcOffsetMinutes: 0);
    // A valid zero TU counter supersedes an older MOT witness as well.
    return t == null || amount == 0xffffff ? null : MonthlyTotal(t, amount);
  }

  MonthlyTotal? _shanghai(Map files) {
    final data = _bytes(files['benefit.sh.11.2'], 16);
    if (data == null || data[0] == 0 || data[1] == 0) return null;
    return _total([
      0x20,
      ...data.sublist(1, 4),
    ], TUnionCodec.leInt(data, 12, 3));
  }

  MonthlyTotal? _nanjing() {
    final data = _bytes(_tu['benefit.nj.07.2'], 64);
    if (data == null ||
        data[10] != 0x20 ||
        readBigEndian(data, 35, 4) < 0x20190331) {
      return null;
    }
    return _total(data.sublist(35, 39), readBigEndian(data, 39, 2));
  }

  MonthlyTotal? _beijingTu(Object? value) {
    final data = _bytes(value, 50);
    if (data == null || data[9] <= 0x10 || data[9] >= 128) return null;
    return _total([0x20, ...data.sublist(9, 12)], readBigEndian(data, 12, 3));
  }

  MonthlyTotal? _beijingLocal() {
    final payload = _app('df1001')?['payload'];
    if (payload is! Map || payload['kind'] != 'read_result') return null;
    final profiles = payload['profiles'];
    if (profiles is! List ||
        profiles.length != 1 ||
        profiles.single != 'beijing') {
      return null;
    }
    final rows = payload['records'];
    if (rows is! List) return null;
    final frame = rows
        .whereType<Map>()
        .where((r) => r['type'] == 0 && r['commandHex'] == '00B0950032')
        .singleOrNull;
    final raw = frame?['response'] ?? frame?['rawBody'];
    if (raw is! List ||
        raw.length != 52 ||
        raw[50] != 0x90 ||
        raw[51] != 0 ||
        !raw.every((v) => v is int && v >= 0 && v <= 255)) {
      return null;
    }
    final data = raw.cast<int>();
    if (data[37] == 0 || data[37] >= 128) return null;
    return _total([
      0x20,
      ...data.sublist(37, 40),
    ], TUnionCodec.leInt(data, 40, 3));
  }
}
