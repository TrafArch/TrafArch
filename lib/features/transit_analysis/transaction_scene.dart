import '../../protocols/transit/tunion/tunion_models.dart';
import '../reference_data/domain/station_codes.dart';
import '../reference_data/domain/tunion_bus_caller.dart';
import 'tunion_analysis_models.dart';
import 'tunion_record_context.dart';

/// Display categories only. A carrier number is neither an industry byte nor
/// authority to change the ledger, pair records, or perform a location query.
enum TransactionScene {
  bus(1, '公交'),
  metro(2, '地铁'),
  ferry(3, '轮渡'),
  railway(4, '铁路'),
  maglev(5, '磁浮'),
  taxi(6, '出租车'),
  tram(7, '有轨电车'),
  trolleybus(8, '无轨电车'),
  monorail(9, '单轨'),
  coach(10, '长途客车'),
  customBus(11, '定制公交'),
  lightRail(12, '轻轨'),
  brt(13, 'BRT'),
  rentalBike(14, '租赁自行车'),
  elevator(15, '电梯'),
  cableway(16, '索道'),
  convenienceStore(21, '便利店'),
  parking(22, '停车'),
  fuel(23, '加油站'),
  highway(24, '高速公路'),
  shopping(25, '购物'),
  telephone(26, '电话'),
  recharge(30, '充值'),
  other(40, '其他'),
  fareAdjustment(41, '补票'),
  cardIssuance(90, '新卡发行'),
  unknown(99, '未知');

  const TransactionScene(this.carrierCode, this.label);
  final int carrierCode;
  final String label;

  static final _byCarrier = {for (final s in values) s.carrierCode: s};
  static TransactionScene? fromCarrier(int? carrier) => _byCarrier[carrier];
}

class SceneResult {
  const SceneResult(this.scene, this.evidence);
  final TransactionScene scene;
  final String evidence;
}

SceneResult? resolveTuScene(TripEntry entry) => switch (entry) {
  TransactionTripEntry(:final trip) => resolveTuWalletScene(
    isRecharge: trip.isRecharge,
    isConsume: trip.isConsume,
    sequence: trip.sequence,
    amountFen: trip.amountFen,
    stationType: trip.stationConfidence == StationMatchConfidence.exact
        ? trip.stationType
        : null,
    matchedProcess: trip.matchedProcessTrip,
    appTypeName: trip.appTypeName,
  ),
  ProcessTripEntry(:final record) => resolveTuCycleScene(record),
  RailRecordEntry() => const SceneResult(TransactionScene.metro, '0x1A 轨道应用记录'),
  BusRecordEntry() => const SceneResult(TransactionScene.bus, '0x1A 公交应用记录'),
};

/// [stationType] must come from an exact, unambiguous station match.
SceneResult? resolveTuWalletScene({
  required bool isRecharge,
  required bool isConsume,
  required int? sequence,
  required int? amountFen,
  required String? stationType,
  required TUnionTripRecord? matchedProcess,
  String? appTypeName,
}) {
  if (isRecharge) {
    if (sequence == 1 && amountFen == 0) {
      return const SceneResult(
        TransactionScene.cardIssuance,
        '0x18 充值类 · 序号 1 · 金额为零（推断）',
      );
    }
    return const SceneResult(TransactionScene.recharge, '0x18 充值交易');
  }
  if (!isConsume) return null;
  final cycle = matchedProcess;
  if (cycle != null) {
    if (cycle.isRecharge) return null;
    final result = resolveTuCycleScene(cycle);
    if (result != null) {
      return SceneResult(result.scene, '0x18 配对 · ${result.evidence}');
    }
  }
  // Never interpret a TU wallet terminal as a CU prefix. Reuse only the
  // analysis engine's confirmed station or recorded application classification.
  final station = _knownLabel(stationType);
  if (station != null) {
    return SceneResult(station, '0x18 站点精确匹配 · $stationType');
  }
  final app = _knownLabel(appTypeName);
  return app == null ? null : SceneResult(app, '0x18 已识别应用 · $appTypeName');
}

TransactionScene? _knownLabel(String? label) => switch (label) {
  '城市轨道交通' || 'metro' => TransactionScene.metro,
  '公共汽电车' || 'bus' => TransactionScene.bus,
  '城际铁路' || '市郊铁路' || 'rail' || 'intercity_rail' => TransactionScene.railway,
  'tram' => TransactionScene.tram,
  'light_rail' => TransactionScene.lightRail,
  'maglev' => TransactionScene.maglev,
  'monorail' => TransactionScene.monorail,
  'brt' => TransactionScene.brt,
  'custom_bus' => TransactionScene.customBus,
  'bike' => TransactionScene.rentalBike,
  'taxi' => TransactionScene.taxi,
  'ferry' => TransactionScene.ferry,
  '城市水上客运' => TransactionScene.ferry,
  '出租汽车' => TransactionScene.taxi,
  '公共自行车' => TransactionScene.rentalBike,
  '公共停车' => TransactionScene.parking,
  '长途客运' => TransactionScene.coach,
  _ =>
    TransactionScene.values
        .where((s) => s.carrierCode < 30 && s.label == label)
        .firstOrNull,
};

final _terminalHex = RegExp(r'^[0-9A-F]{16}$');
final _lineHex = RegExp(r'^[0-9A-F]{12}(?:[0-9A-F]{2})?$');

/// Resolve an original or archived 0x1E without changing its stored type.
SceneResult? resolveTuCycleScene(TUnionTripRecord record) {
  final city = cycleAcquirerCity(record) ?? '';
  final industry = record.appTypeCode;
  final type = record.typeCode;
  if (record.isRecharge) {
    return SceneResult(TransactionScene.recharge, '0x1E ${record.typeName}');
  }
  if ((type == 7 || type == 8) && !(city == '4530' && industry == 2)) {
    return SceneResult(
      TransactionScene.fareAdjustment,
      '0x1E ${record.typeName}',
    );
  }
  final terminal = record.terminalId.toUpperCase();
  final line = record.lineStationCode.toUpperCase();
  if (!_terminalHex.hasMatch(terminal)) return null;
  final exact = TunionBusCaller.exactCarrier(city, terminal);
  if (exact != null) return _carrierResult(exact, '$city 受理城市与终端精确匹配');
  if (city == '5840' && terminal.startsWith('00000002')) {
    final key = '5180${terminal.substring(8)}';
    return _carrierResult(TunionBusCaller.carrierForKey(key), '深圳本地终端前缀');
  }
  if (!_lineHex.hasMatch(line)) return null;
  final candidate = TunionBusCaller.classification(
    city: city,
    terminal: terminal,
    field: line,
    industry: industry,
    type: type,
    signedAmountFen: -record.amountFen,
    rawHex: record.rawHex?.replaceAll(RegExp(r'\s+'), ''),
  );
  // The route-query gate treats civil aviation and discounts as bus, and
  // combines rental cars with taxis. Do not advertise these as verified rides.
  if (candidate == 99 ||
      (candidate == 1 && (industry == 11 || industry == 13)) ||
      (candidate == 6 && industry == 5)) {
    return null;
  }
  // Without an accepting city, the start of a line must never act as a city.
  if (!RegExp(r'^[0-9]{4}$').hasMatch(city)) {
    return _carrierResult(candidate, '行业 $industry');
  }
  final carrier = TunionBusCaller.carrier(
    city: city,
    terminal: terminal,
    field: line,
    classification: candidate,
  );
  if (city == '1000' && industry == 0 && type == 6 && carrier < 20) {
    return _carrierResult(40, '北京行业 00 · 单次消费');
  }
  return _carrierResult(
    carrier,
    [
      if (city.isNotEmpty) city,
      '行业 $industry',
      if (carrier != candidate) '线路或终端前缀修正',
    ].join(' · '),
  );
}

SceneResult? _carrierResult(int? carrier, String evidence) {
  final scene = TransactionScene.fromCarrier(carrier);
  return scene == null || scene == TransactionScene.unknown
      ? null
      : SceneResult(scene, '0x1E $evidence · 分类 $carrier');
}
