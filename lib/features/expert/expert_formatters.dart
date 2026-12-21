import '../transit_analysis/tunion_analysis_models.dart';
import '../transit_analysis/shanghai_balance_display.dart';
import '../../protocols/transit/tunion/tunion_models.dart';
import '../../protocols/transit/city_union/city_union_codec.dart';
import '../../protocols/transit/city_union/city_union_models.dart';

String expertValue(String? v) => v ?? '未知';

String expertDate(DateTime? d) {
  if (d == null) return '未知';
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return '${d.year}-$m-$day';
}

String expertTime(DateTime? t) {
  if (t == null) return '未知';
  final h = t.hour.toString().padLeft(2, '0');
  final m = t.minute.toString().padLeft(2, '0');
  final s = t.second.toString().padLeft(2, '0');
  return '${expertDate(t)} $h:$m:$s';
}

String cuRecordSource(CityUnionFileView record, int ordinal) {
  final slot = switch (record) {
    CityUnionWalletTransaction r => r.recordNumber,
    CityUnionRawFileView r => r.recordNumber,
    _ => null,
  };
  return '${CityUnionCodec.sfiLabel(record.sfi)} · 记录 ${slot ?? ordinal}';
}

/// City Union 字段展示值：标准解码值优先（缺失回退原始 HEX），
/// 附标准说明与字段级异常；原始字节始终保留在原始数据区。
String cuFieldValue(CjField f) {
  final base = f.decoded ?? f.rawHex;
  final notes = <String>[
    if (f.note != null) f.note!,
    if (f.error != null) f.error!,
  ];
  return notes.isEmpty ? base : '$base（${notes.join('；')}）';
}

String hexByte(int v) => v.toRadixString(16).padLeft(2, '0').toLowerCase();

/// 代码 + 名称拼接（代码为卡片上报值，小写）；名称未知时仅保留"未知(0xXX)"。
String codeName(int code, String name) =>
    name.startsWith('未知') ? name : '${hexByte(code)}：$name';
String hexLower(String? v) => (v == null || v.isEmpty) ? '未知' : v.toLowerCase();

/// 1 字节值（两位小写 HEX）；缺省为"未知"。
String hexByteCell(int? v) => v == null ? '未知' : hexByte(v);

String intHexCell(int? v, {int width = 4}) {
  if (v == null) return '未知';
  final hex = v.toRadixString(16).padLeft(width, '0').toLowerCase();
  return '($hex)$v';
}

/// 时间 `yyyy/MM/dd HH:mm:ss`；DateTime 缺失时按 BCD 原始位排布
/// （如未写入的零值显示 0000/00/00 00:00:00）。
String bcdTimeCell(DateTime? t, String? bcd) {
  final digits = t != null
      ? '${t.year.toString().padLeft(4, '0')}'
            '${t.month.toString().padLeft(2, '0')}'
            '${t.day.toString().padLeft(2, '0')}'
            '${t.hour.toString().padLeft(2, '0')}'
            '${t.minute.toString().padLeft(2, '0')}'
            '${t.second.toString().padLeft(2, '0')}'
      : bcd;
  if (digits == null || digits.length != 14) return '未知';
  return '${digits.substring(0, 4)}/${digits.substring(4, 6)}/'
      '${digits.substring(6, 8)} '
      '${digits.substring(8, 10)}:${digits.substring(10, 12)}:'
      '${digits.substring(12, 14)}';
}

/// `yyyyMMddHHmmss`（0x1E 交易日期时间输出格式）。
String dateTimeDigits(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}'
    '${t.month.toString().padLeft(2, '0')}'
    '${t.day.toString().padLeft(2, '0')}'
    '${t.hour.toString().padLeft(2, '0')}'
    '${t.minute.toString().padLeft(2, '0')}'
    '${t.second.toString().padLeft(2, '0')}';
String terminalDecodeText(TransitTrip? trip) {
  if (trip == null) return '未知';
  final loc = trip.location;
  if (loc == null) return '未匹配解码规则（终端 ${trip.terminalId}）';
  final cityCode = loc.cityCode ?? '-';
  final city = trip.cityName == null ? cityCode : '$cityCode（${trip.cityName}）';
  return '城市 $city / 线路 ${trip.lineLabel ?? loc.lineCode ?? '-'} / '
      '站点 ${trip.stationLabel ?? loc.stationCode ?? '-'}（规则 ${loc.ruleId}）';
}

String daysRemainingText(int? days) {
  if (days == null) return '未知';
  return days < 0 ? '已过期 ${-days} 天' : '$days 天';
}

String _processRecordLabel(
  int number,
  String? name,
  bool reliable, {
  String prefix = '记录',
}) => switch (number) {
  0 => name ?? '整体数据（未能按记录序号切分）',
  _ when !reliable => '展示序号 $number（原记录号未核实）',
  _ => '$prefix $number',
};

String expertCycleLabel(TUnionProcessRecord record) => _processRecordLabel(
  record.recordNumber,
  record.recordName,
  record.recordNumberIsReliable,
  prefix: '循环记录',
);

String expertRawProcessRecord({
  required int sfi,
  required int number,
  required String rawHex,
  String? name,
  bool reliable = true,
}) {
  final file = sfi.toRadixString(16).padLeft(2, '0').toUpperCase();
  final label = _processRecordLabel(number, name, reliable);
  return 'SFI 0x$file · $label\n$rawHex';
}

String hexBytes(List<int> bytes) => bytes
    .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
    .join(' ');

/// The formatter knows the captured currency and a namespace-specific lookup.
class ExpertValues {
  const ExpertValues({
    required this.currency,
    required this.cityNameOf,
    this.balanceDisplay = const ShanghaiBalanceDisplay(),
    this.capturedClock,
  });
  final Currency currency;
  final ShanghaiBalanceDisplay balanceDisplay;
  final String? Function(String?) cityNameOf;
  final String? Function(Object record, String key)? capturedClock;

  String cycleTime(TUnionTripRecord trip) => capturedClock == null
      ? dateTimeDigits(trip.time)
      : capturedClock!(trip, 'time') ?? '未知';

  String endpointTime(Object record, String key, DateTime? time, String? bcd) =>
      capturedClock == null
      ? bcdTimeCell(time, bcd)
      : bcdTimeCell(null, bcd ?? capturedClock!(record, key));

  String cityCell(String? code) {
    if (code == null || code.isEmpty) return '未知';
    return '(${code.toLowerCase()})'
        '${cityNameOf(code) ?? '未知城市'}';
  }

  String amountCell(int? fen) {
    return _moneyCell(fen, fen);
  }

  String balanceCell(int? fen) =>
      _moneyCell(fen, balanceDisplay.balanceFen(fen));

  String _moneyCell(int? fen, int? displayed) {
    if (fen == null || displayed == null) return '未知';
    // Keep the hexadecimal observation unchanged beside the adjusted balance.
    final hex = fen.toRadixString(16).padLeft(8, '0').toLowerCase();
    if (currency.code.isEmpty) return '($hex)$fen 分（币种未知）';
    return '($hex)${(displayed / 100).toString()}${currency.unit}';
  }

  String processRecordSubtitle(TUnionProcessRecord r) {
    final trip = r.trip;
    if (trip != null) {
      final amount = currency.code.isEmpty
          ? '${trip.amountFen} 分（币种未知）'
          : '${(trip.amountFen / 100).toStringAsFixed(2)} ${currency.unit}';
      return '${cycleTime(trip)} · $amount';
    }
    return '${r.raw.length} 字节 · 未解码为字段';
  }
}
