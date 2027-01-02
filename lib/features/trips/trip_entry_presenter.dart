import '../../shared/card_clock.dart';
import '../transit_analysis/tunion_analysis_models.dart';
import '../reference_data/domain/station_codes.dart';
import '../reference_data/domain/tu_transit_facility.dart';
import '../transit_analysis/src/journey_links.dart';
import '../transit_analysis/transaction_scene.dart';
import '../transit_analysis/tunion_record_context.dart';
import 'trip_presentation_context.dart';

/// Use only the verified civil clock chosen for this side of a transaction.
/// Never reinterpret the clock in the phone's current time zone.
String? transactionTimePeriod(DateTime? civil) {
  if (civil == null || civil.year < 1 || civil.millisecondsSinceEpoch == 0) {
    return null;
  }
  return switch (civil.hour) {
    23 || < 5 => '夜间',
    5 || 6 => '清晨',
    _ => null,
  };
}

/// 条目的统一展示数据（卡片与详情弹层共用，避免两处口径不一致）。
class TripEntryInfo {
  final String sourceLabel;
  final String _title;
  String get title => facility?.nameLabel ?? _title;
  final TuTransitFacility? facility;
  final SceneResult? sceneResult;
  final String? timePeriod;
  final String? line;
  final String? timeText;
  final String? amountText;
  final bool isConsume;
  final bool isRecharge;
  final String? subText;
  final String? _category;
  String? get category => facility?.modeLabel ?? _category;
  final List<String> badges;
  final String? related;
  final String? rawHex;
  final List<(String, String)> fields;

  /// 异地用卡时的受理城市文本「城市名（城市代码）」；非异地 / 代码缺失为 null。
  final String? remoteCityText;

  const TripEntryInfo({
    required this.sourceLabel,
    required this._title,
    required this.isConsume,
    this.isRecharge = false,
    this.line,
    this.timeText,
    this.amountText,
    this.subText,
    this._category,
    this.facility,
    this.sceneResult,
    this.timePeriod,
    this.badges = const [],
    this.related,
    this.rawHex,
    this.fields = const [],
    this.remoteCityText,
  });

  /// 附加受理城市文本（不改其余字段，供 [describeTripEntry] 统一包装）。
  TripEntryInfo withRemoteCity(String city) => TripEntryInfo(
    sourceLabel: sourceLabel,
    title: title,
    facility: facility,
    sceneResult: sceneResult,
    timePeriod: timePeriod,
    line: line,
    timeText: timeText,
    amountText: amountText,
    isConsume: isConsume,
    isRecharge: isRecharge,
    subText: subText,
    category: category,
    badges: badges,
    related: related,
    rawHex: rawHex,
    fields: fields,
    remoteCityText: city,
  );
}

/// 条目发生地的城市代码（0x1A 按进 / 出侧取对应城市；异地判定与城市名
/// 解析共用同一口径）。
String? tripCityCode(TripEntry entry) => switch (entry) {
  TransactionTripEntry(:final trip) => trip.cityCode,
  ProcessTripEntry(:final record) => record.cityCode,
  RailRecordEntry(applicationSide: final side) ||
  BusRecordEntry(applicationSide: final side) => side.cityCode,
};

/// 行程展示数据：非异地直接返回基础视图；异地时补「城市名（城市代码）」
/// 文本（城市名按当前知识库实时解析，未收录显式「未知城市」，不猜测）。
TripEntryInfo describeTripEntry(
  TripEntry entry,
  TripPresentationContext display, {
  required bool remote,
}) {
  final info = _describeEntry(entry, display);
  if (!remote) return info;
  final code = tripCityCode(entry);
  if (code == null || code.isEmpty) return info;
  return info.withRemoteCity('${display.cityNameOf(code) ?? '未知城市'}（$code）');
}

TripEntryInfo _describeEntry(TripEntry entry, TripPresentationContext display) {
  switch (entry) {
    case TransactionTripEntry(:final trip):
      final balanceText = display.formatBalance(trip.balanceAfterFen);
      return TripEntryInfo(
        sourceLabel: '0x18 交易明细',
        sceneResult: resolveTuScene(entry),
        timePeriod: transactionTimePeriod(trip.time),
        facility: facilityForBusTransaction(
          isBusPurchase:
              trip.isConsume && !trip.isRecharge && trip.appTypeCode == 0x02,
          matchedCycle: trip.matchedProcessTrip,
          cityCode: trip.cityCode,
          line: trip.resolvedBusLineLabel ?? trip.lineLabel,
        ),
        title: trip.isRecharge
            ? '充值'
            : <String>[
                trip.rideStatusName ?? trip.typeName,
                if (trip.stationLabel != null) trip.stationLabel!,
                '序号 ${trip.sequence}',
              ].join(' · '),
        line: trip.isRecharge ? null : trip.lineLabel,
        timeText: trip.timeText,
        amountText: trip.amountText,
        isConsume: trip.isConsume,
        isRecharge: trip.isRecharge,
        subText: balanceText == null
            ? null
            : '${trip.balanceAfterLabel} $balanceText',
        category: trip.isRecharge ? null : trip.appTypeName,
        badges: trip.isRecharge
            ? const []
            : _confidenceBadges(trip.stationConfidence),
        related: trip.matchedProcessTrip != null
            ? '已与 0x1E 过程记录唯一关联（时间 + 金额 + 终端互证）'
            : '无过程记录关联（独立保留）',
        rawHex: trip.rawHex,
        fields: [
          ('交易类型', trip.typeName),
          ('交易序号', '${trip.sequence}'),
          ('交易时间', trip.timeText),
          if (trip.rideStatusSource != null)
            (
              '进出站依据',
              trip.rideStatusSource == 'shanghai-cu-ledger-inference'
                  ? '按上海本地轨道账本推断'
                  : trip.rideStatusSource!,
            ),
          ('金额', trip.amountText),
          if (balanceText != null) (trip.balanceAfterLabel!, balanceText),
          ('终端编号', trip.terminalId),
          if (trip.cityCode != null) ('城市代码', trip.cityCode!),
          if (trip.cityName != null) ('城市', trip.cityName!),
          if (trip.location?.lineCode != null)
            ('线路原始编码', trip.location!.lineCode!),
          if (trip.location?.stationCode != null)
            ('站点原始编码', trip.location!.stationCode!),
          if (trip.stationConfidence != null)
            ('站点匹配置信', _stationConfidenceLabel(trip.stationConfidence!)),
          if (trip.appTypeName != null) ('应用分类', trip.appTypeName!),
        ],
      );
    case RailRecordEntry(:final record, :final isEntry):
      final side = entry.applicationSide;
      final cityCode = side.cityCode;
      final rawStation = side.railStation;
      final rawLineValue = side.railLine;
      final rawLine = rawLineValue?.toString();
      final match = display.resolveStationMatch(
        cityCode,
        rawStation,
        lineValue: rawLineValue,
      );
      final station = match.stationName ?? rawStation;
      final line =
          match.lineName ??
          (rawLineValue == null
              ? display.resolveLineName(cityCode, rawLine)
              : (display.resolveLineName(
                      cityCode,
                      rawLineValue.toRadixString(16).toUpperCase(),
                    ) ??
                    display.resolveLineName(
                      cityCode,
                      rawLineValue.toString(),
                    ) ??
                    rawLine));
      final amount = _sideDebit(display.currency.symbol, side.amountFen);
      final balanceFen = isEntry ? record.entryBalanceFen : null;
      final time = side.time;
      return TripEntryInfo(
        sourceLabel: '0x1A 轨道记录',
        sceneResult: resolveTuScene(entry),
        timePeriod: transactionTimePeriod(time),
        title: <String>[isEntry ? '进站' : '出站', ?station].join(' · '),
        line: line,
        timeText: time == null ? null : cardDateTimeText(time),
        amountText: amount,
        isConsume: amount != null,
        subText: balanceFen == null
            ? null
            : '余额 ${display.formatBalance(balanceFen)}',
        category: '城市轨道交通',
        badges: _confidenceBadges(
          rawStation == null || rawStation.isEmpty ? null : match.confidence,
        ),
        related: '过程记录（未与交易确认重复，独立保留）',
        rawHex: record.rawHex,
        fields: [
          ('交易状态', record.statusName),
          ('进站时间', _fmtOpt(record.entryTime)),
          ('出站时间', _fmtOpt(record.exitTime)),
          ('进闸城市', _fmtOptText(record.entryCityCode)),
          ('出闸城市', _fmtOptText(record.exitCityCode)),
          ('进闸站点（原始）', _fmtOptText(record.entryStationId)),
          ('出闸站点（原始）', _fmtOptText(record.exitStationId)),
          ('进闸终端', _fmtOptText(record.entryTerminalId)),
          ('出闸终端', _fmtOptText(record.exitTerminalId)),
          if (balanceFen != null) ('进站时余额', display.formatBalance(balanceFen)!),
          if (amount != null) ('本侧金额', amount),
        ],
      );
    case BusRecordEntry(:final record, :final isEntry):
      // 公交独立查完整编码和城市规则，原始字段在详情中保持不变。
      final side = entry.applicationSide;
      final city = side.cityCode;
      final location = display.busSide(side, city);
      final station = location.stationLabel ?? side.busStation;
      final amount = _sideDebit(display.currency.symbol, side.amountFen);
      final mileage = isEntry ? null : record.mileage;
      final time = side.time;
      return TripEntryInfo(
        sourceLabel: '0x1A 公交记录',
        sceneResult: resolveTuScene(entry),
        timePeriod: transactionTimePeriod(time),
        facility: time == null
            ? null
            : TuTransitFacility.fromBusLine(city, side.busLine),
        title: <String>[isEntry ? '上车' : '下车', ?station].join(' · '),
        line: location.lineLabel ?? side.busLine,
        timeText: time == null ? null : cardDateTimeText(time),
        amountText: amount,
        isConsume: amount != null,
        subText: mileage == null ? null : '里程 $mileage 站',
        category: '公共汽电车',
        badges: const [],
        related: '过程记录（未与交易确认重复，独立保留）',
        rawHex: record.rawHex,
        fields: [
          ('交易状态', record.statusName),
          ('上车时间', _fmtOpt(record.entryTime)),
          ('下车时间', _fmtOpt(record.exitTime)),
          ('上车城市', _fmtOptText(record.entryCityCode)),
          ('下车城市', _fmtOptText(record.exitCityCode)),
          ('上车站（原始）', _fmtOptText(record.entryStationCode)),
          ('下车站（原始）', _fmtOptText(record.exitStationCode)),
          ('上车线路（原始）', _fmtOptText(record.entryLineCode)),
          ('下车线路（原始）', _fmtOptText(record.exitLineCode)),
          ('上车终端', _fmtOptText(record.entryTerminalId)),
          ('下车终端', _fmtOptText(record.exitTerminalId)),
          ('方向', record.directionName),
        ],
      );
    case ProcessTripEntry(:final record):
      final isBus = !record.isRecharge && isTunionBusCycle(record);
      final busLocation = isBus ? display.cycleBus(record) : null;
      final match = record.isRecharge
          ? StationMatch.unmatched
          : busLocation?.match ?? display.cycleStation(record);
      final station =
          busLocation?.stationLabel ??
          ((match.stationName ?? '').trim().isEmpty
              ? null
              : match.stationName) ??
          (isBus
              ? record.stationCode
              : record.appTypeCode == 0x0A
              ? record.lineStationCode
              : null);
      final symbol = display.currency.symbol;
      return TripEntryInfo(
        sourceLabel: '0x1E 过程记录',
        sceneResult: resolveTuScene(entry),
        timePeriod: transactionTimePeriod(record.time),
        facility: facilityForBusCycle(record),
        title: record.isRecharge
            ? '充值'
            : <String>[
                record.statusShortName ?? record.typeName,
                ?station,
              ].join(' · '),
        line: record.isRecharge
            ? null
            : busLocation?.lineLabel ??
                  match.lineName ??
                  (isBus ? record.lineCode : null),
        timeText: cardDateTimeText(record.time),
        amountText: record.amountFen <= 0 && record.appTypeCode != 0x0A
            ? null
            : '${record.isRecharge
                  ? '+'
                  : record.isConsume
                  ? '-'
                  : ''}$symbol${(record.amountFen / 100).toStringAsFixed(2)}',
        isConsume: record.isConsume && record.amountFen > 0,
        isRecharge: record.isRecharge,
        subText: '记录余额 ${display.formatBalance(record.balanceFen)}',
        category: record.isRecharge ? null : record.appTypeLabel,
        badges: isBus || record.isRecharge
            ? const []
            : _confidenceBadges(match.confidence),
        related: '未与 0x18 交易关联，作为独立过程事件保留',
        rawHex: record.rawHex,
        fields: [
          ('过程类型', record.typeName),
          ('应用分类', record.appTypeName),
          ('终端编号', record.terminalId),
          ('线路站点字段（原始）', record.lineStationCode),
          ('金额', '$symbol${(record.amountFen / 100).toStringAsFixed(2)}'),
          ('记录余额', display.formatBalance(record.balanceFen)!),
          ('城市代码', _fmtOptText(record.cityCode)),
          ('受理方标识', _fmtOptText(record.acquirerId)),
        ],
      );
  }
}

String? _sideDebit(String symbol, int? fen) => fen == null || fen <= 0
    ? null
    : '-$symbol${(fen / 100).toStringAsFixed(2)}';

List<String> _confidenceBadges(StationMatchConfidence? confidence) =>
    switch (confidence) {
      StationMatchConfidence.ambiguous => ['站名歧义'],
      StationMatchConfidence.unmatched => ['未匹配'],
      StationMatchConfidence.unavailable => ['参考数据不可用'],
      _ => [],
    };

String _stationConfidenceLabel(StationMatchConfidence c) => switch (c) {
  StationMatchConfidence.exact => '精确匹配',
  StationMatchConfidence.ambiguous => '歧义',
  StationMatchConfidence.unmatched => '未匹配',
  StationMatchConfidence.unavailable => '参考数据不可用',
};
String _fmtOpt(DateTime? t) => t == null ? '未写入' : cardDateTimeText(t);

String _fmtOptText(String? v) => v == null || v.isEmpty ? '未写入' : v;
