import '../../protocols/bytes.dart' show formatHexByte;
import '../../protocols/transit/city_union/city_union_models.dart';
import '../reference_data/data/city_union_lookup_rules.dart';
import '../reference_data/domain/rail_visual_evidence.dart';
import '../reference_data/domain/reference_match.dart';
import '../transit_analysis/cu_transaction_analysis.dart';
import '../transit_analysis/transaction_scene.dart';
import 'journey_presentation.dart';
import 'trip_card_presentation.dart';
import 'trip_entry_presenter.dart';
import 'trip_filters.dart';

enum CuTripSourceFilter {
  transaction,
  recharge,
  shanghaiForeign,
  foreign,
  other,
}

List<TripCardPresentation<CuTripSourceFilter>> describeCuTrips(
  List<CuTransactionView> transactions, {
  Set<CuTransactionView>? amountsInFen,
}) {
  final links = completeQingdaoMetroLinks(transactions);
  return [
    for (final transaction in transactions)
      describeCuTrip(
        transaction,
        amountInFen: amountsInFen?.contains(transaction) ?? true,
        showQingdaoMetroLink: links.contains(transaction.qingdaoMetro?.id),
      ),
  ];
}

SceneResult? _cuScene(
  CuTransactionView transaction, {
  required bool metro,
  required bool amountInFen,
}) {
  final record = transaction.record;
  if (record.kind == CityUnionTransactionKind.recharge) {
    if (amountInFen &&
        record.sequence == 1 &&
        (record.transactionType == 2 || record.transactionType == 0x12) &&
        record.interpretedAmountFen == 0) {
      return const SceneResult(
        TransactionScene.cardIssuance,
        'CU 充值类交易序号 1，金额为零（推断）',
      );
    }
    return const SceneResult(TransactionScene.recharge, 'CU 充值流水');
  }
  if (metro) return const SceneResult(TransactionScene.metro, '琴岛通 0x19 进出站配对');
  if (transaction.location.value?.kind == 'intercity_rail') {
    return const SceneResult(TransactionScene.railway, 'CU 地点资料匹配城际铁路');
  }
  final scene = TransactionScene.fromCarrier(transaction.carrier);
  return scene == null
      ? null
      : SceneResult(scene, 'CU 终端分类 ${transaction.carrier}');
}

/// Adapts CU's own captured observations to the shared trip UI. A terminal's
/// carrier establishes the mode, never entry/exit direction or a fare unit.
TripCardPresentation<CuTripSourceFilter> describeCuTrip(
  CuTransactionView transaction, {
  String? savedSource,
  bool amountInFen = true,
  bool showQingdaoMetroLink = true,
}) {
  final record = transaction.record;
  final isRecharge = record.kind == CityUnionTransactionKind.recharge;
  final metro = showQingdaoMetroLink && !isRecharge
      ? transaction.qingdaoMetro
      : null;
  final location = metro == null ? transaction.location.value : null;
  final kind =
      CityUnionLookupRules.presentation(transaction.carrier)?.$1 ??
      location?.kind;
  final mode = metro != null
      ? TripModeFilter.rail
      : isRecharge
      ? TripModeFilter.other
      : switch (kind) {
          'bus' || 'custom_bus' || 'brt' => TripModeFilter.bus,
          'metro' || 'rail' || 'maglev' || 'tram' => TripModeFilter.rail,
          _ => TripModeFilter.other,
        };
  final line = isRecharge
      ? null
      : mode == TripModeFilter.bus
      ? formatJourneyBusLine(location?.line)
      : location?.line;
  final city = transaction.regionCode == null
      ? null
      : '地区 ${transaction.regionCode}';
  final amountText = amountInFen ? transaction.amountText() : null;
  // CU keeps an instant; the ticket and time-period tag share its civil clock.
  final civil = transaction.transactionTime
      ?.add(const Duration(hours: 8))
      .toUtc();
  final info = TripEntryInfo(
    sourceLabel: transaction.sourceLabel,
    timePeriod: transactionTimePeriod(civil),
    sceneResult: _cuScene(
      transaction,
      metro: metro != null,
      amountInFen: amountInFen,
    ),
    title: isRecharge
        ? '充值'
        : '${metro == null ? transaction.kindLabel : (metro.isEntry ? '进站' : '出站')} · '
              '${metro == null ? transaction.locationLabel : '站点未记录'} · '
              '序号 ${record.sequence}',
    line: line,
    timeText: transaction.timeLabel,
    amountText: amountText ?? '金额未知',
    isConsume: !isRecharge,
    isRecharge: isRecharge,
    category: metro == null && !isRecharge
        ? CityUnionLookupRules.presentation(transaction.carrier)?.$2
        : null,
    badges: metro != null
        ? const []
        : switch (transaction.location.status) {
            ReferenceMatchStatus.ambiguous => const ['站名歧义'],
            ReferenceMatchStatus.unavailable => const ['参考数据不可用'],
            ReferenceMatchStatus.unknown => const ['未匹配'],
            ReferenceMatchStatus.matched => const [],
          },
    rawHex: record.rawHex,
    fields: [
      if (savedSource != null) ('保存来源', savedSource),
      ('记录类型', transaction.kindLabel),
      ('交易序号', '${record.sequence}'),
      ('交易时间', transaction.timeLabel),
      if (metro != null) ('地铁时刻依据', '琴岛通 0x19 第 ${metro.isEntry ? 3 : 7} 槽'),
      ('地点', metro == null ? transaction.locationLabel : '站点未记录'),
      ('终端原始编码', record.terminalHex ?? '未知'),
      if (metro == null && transaction.regionCode != null)
        ('受理地区代码', transaction.regionCode!),
      if (location?.lineCode case final code?) ('线路原始编码', code),
      if (location?.stationCode case final code?) ('站点原始编码', code),
      (
        '交易类型',
        '0x${formatHexByte(record.transactionType)} · ${record.transactionTypeName}',
      ),
      ('交易金额', amountText ?? '未知'),
      ('金额原始字段', record.amountHex),
      ('金额四字节原始值', '${record.amountRaw}'),
      if (metro == null && transaction.location.issue != null)
        ('地点诊断', transaction.location.issue!),
      for (final error in record.errors) ('解析诊断', error),
    ],
  );
  return TripCardPresentation(
    info: info,
    source: switch (record.sfi) {
      0x18 => CuTripSourceFilter.transaction,
      0x10 => CuTripSourceFilter.recharge,
      0x06 => CuTripSourceFilter.shanghaiForeign,
      0x1A => CuTripSourceFilter.foreign,
      _ => CuTripSourceFilter.other,
    },
    mode: mode,
    dateText: transaction.recordedDay ?? '日期未知',
    remote: false,
    journeyEvent: JourneyEvent(
      payload: info,
      mode: mode,
      role: metro == null
          ? JourneyEventRole.unknown
          : metro.isEntry
          ? JourneyEventRole.entry
          : JourneyEventRole.exit,
      cityCode: metro == null ? transaction.regionCode : '4520',
      cityLabel: metro == null ? city : '青岛',
      scopeKey: metro?.id,
      sourceIds: metro == null ? const {} : {metro.id},
      applicationRecordId: metro?.id,
      endpoint: JourneyEndpoint(
        line: line,
        station: metro != null
            ? null
            : location?.station ??
                  (location == null ? transaction.locationLabel : null),
        time: civil,
        timeText: transaction.timeLabel,
        railVisual:
            mode == TripModeFilter.rail &&
                transaction.location.status == ReferenceMatchStatus.matched &&
                location?.system == 'cu'
            ? journeyRailVisualEndpoint(
                protocol: 'CU',
                cityCode: transaction.regionCode,
                lineCode: location?.lineCode,
              )
            : null,
      ),
      amountText: amountText,
    ),
  );
}
