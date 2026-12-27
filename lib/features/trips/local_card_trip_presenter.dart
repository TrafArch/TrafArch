import 'dart:typed_data';

import '../../protocols/transit/local/cards/macau_pass_card.dart';
import '../../protocols/transit/local/cards/tft_local_card.dart';
import '../../protocols/transit/local/cards/wuhan_tong_card.dart';
import '../../protocols/transit/local/local_card_models.dart';
import '../../protocols/transit/multiapp/local_application_capture.dart'
    show restoreMacauPassApplicationRecord;
import '../transit_analysis/tunion_analysis_models.dart' show Currency;
import 'journey_presentation.dart';
import 'trip_card_presentation.dart';
import 'trip_entry_presenter.dart';
import 'trip_filters.dart';

/// 地方交通卡行程记录来源：按行程流水所在文件区分（与 [TripFile] 的
/// 文件选择子对应）。未识别文件回退 [LocalTripSourceFilter.other]。
enum LocalTripSourceFilter {
  metro,
  bus,
  ferry,
  suxinTx,
  wuhan,
  lingnan,
  shenzhen,
  macau,
  suxin,
  cika,
  tft,
  other,
}

/// A local wallet can coexist with TU. Its SFI 0x18 alone does not prove
/// rail travel; only the local parser's explicit mode flag can do that.
enum LocalTripProfile {
  general,
  beijing,
  wuhan,
  lingnan,
  shenzhen,
  macau,
  suxin,
  cika,
  tft,
}

const localTripSourceLabels = <LocalTripSourceFilter, String>{
  LocalTripSourceFilter.wuhan: '武汉通钱包流水',
  LocalTripSourceFilter.metro: '地铁流水',
  LocalTripSourceFilter.bus: '公交流水',
  LocalTripSourceFilter.ferry: '轮渡流水',
  LocalTripSourceFilter.suxinTx: '通行流水',
  LocalTripSourceFilter.lingnan: '岭南通流水',
  LocalTripSourceFilter.shenzhen: '深圳通流水',
  LocalTripSourceFilter.macau: '澳门通钱包流水',
  LocalTripSourceFilter.suxin: '$suzhouCitizenCardName流水',
  LocalTripSourceFilter.cika: '苏州计次卡流水',
  LocalTripSourceFilter.tft: '天府通流水',
  LocalTripSourceFilter.other: '其他文件',
};

/// 按行程记录标志 / 文件选择子映射来源；空白记录回退 [other]。
LocalTripSourceFilter localTripSourceOf(
  ApduRecord record, {
  LocalTripProfile profile = LocalTripProfile.general,
}) {
  if (profile == LocalTripProfile.lingnan) {
    return record.isMetro
        ? LocalTripSourceFilter.metro
        : LocalTripSourceFilter.lingnan;
  }
  if (profile == LocalTripProfile.shenzhen) {
    return LocalTripSourceFilter.shenzhen;
  }
  if (profile == LocalTripProfile.macau) return LocalTripSourceFilter.macau;
  // These applications use the same SFI for different kinds of ledger.
  // A file selector alone does not identify a transport mode.
  if (profile == LocalTripProfile.wuhan) return LocalTripSourceFilter.wuhan;
  if (profile == LocalTripProfile.suxin) return LocalTripSourceFilter.suxin;
  if (profile == LocalTripProfile.cika) return LocalTripSourceFilter.cika;
  if (profile == LocalTripProfile.tft) return LocalTripSourceFilter.tft;
  if (record.isMetro) return LocalTripSourceFilter.metro;
  if (record.isBus) return LocalTripSourceFilter.bus;
  if (record.isFerry) return LocalTripSourceFilter.ferry;
  if (record.isOtherA) return LocalTripSourceFilter.suxinTx;
  if (record.isOtherB) return LocalTripSourceFilter.other;
  if (record.fileSelector == TripFile.metro.p2) {
    return LocalTripSourceFilter.metro;
  }
  if (record.fileSelector == TripFile.bus.p2) {
    return LocalTripSourceFilter.bus;
  }
  if (record.fileSelector == TripFile.ferry.p2) {
    return LocalTripSourceFilter.ferry;
  }
  if (record.fileSelector == TripFile.suxinTx.p2) {
    return LocalTripSourceFilter.suxinTx;
  }
  return LocalTripSourceFilter.other;
}

/// Signed amounts survive a field export even when the source and operation
/// are omitted. Use the same evidence for those amounts and local spending.
bool hasLocalWalletAmount(
  ApduRecord record,
  LocalTripProfile profile,
  String? walletCurrency,
) {
  if (record.tripDelta != null) return false;
  final negative = record.balanceDelta < 0;
  return switch (profile) {
    LocalTripProfile.cika => false,
    LocalTripProfile.beijing =>
      record.fileSelector == 0xc4 &&
          (negative
              ? record.posType == 0x06 || record.posType == 0x09
              : record.posType == 0x02 || record.posType == 0x12),
    LocalTripProfile.suxin =>
      walletCurrency == 'CNY' &&
          record.directory == 'SUXIN.DDF01' &&
          record.fileSelector == 0xc4 &&
          (negative
              ? const {0x06, 0x09, 0x12}.contains(record.posType)
              : record.posType == 0x01),
    LocalTripProfile.shenzhen =>
      !negative || (record.fileSelector == 0xc4 && record.posType == 0x09),
    LocalTripProfile.wuhan =>
      !negative || record.posType == 0x06 || record.posType == 0x09,
    LocalTripProfile.tft => isTftCnyPurseRecord(record, walletCurrency),
    // Preserve the existing formats for legacy rows and single-purse cards.
    LocalTripProfile.general ||
    LocalTripProfile.lingnan ||
    LocalTripProfile.macau => true,
  };
}

bool isTftCnyPurseRecord(ApduRecord record, String? walletCurrency) {
  if (walletCurrency != 'CNY' || record.tripDelta != null) return false;
  return _tftDirectory(record) == 'TFT';
}

String? _tftDirectory(ApduRecord record) =>
    record.directory ??
    TftLocalCard.legacyDirectory(
      record.label,
      record.fileSelector,
      record.recordNumber,
    );

bool isLocalCountPurse(ApduRecord record, LocalTripProfile profile) =>
    profile == LocalTripProfile.cika ||
    (profile == LocalTripProfile.tft && _tftDirectory(record) == '1002');

String localTripCountText(int count) => '${count > 0 ? '+' : ''}$count 次';

/// 地方交通卡行程按钮展示文案：消费（balanceDelta<0）/ 充值（>0）/
/// 未知金额变化（0）——不按卡型猜测类型名。
String localTripKindLabel(
  ApduRecord record, {
  LocalTripProfile profile = LocalTripProfile.general,
}) {
  if (profile == LocalTripProfile.cika) {
    return switch (record.tripDelta) {
      final int count when count > 0 => '充次',
      final int count when count < 0 => '扣次',
      _ => '交易',
    };
  }
  if (profile == LocalTripProfile.tft) {
    final credit = record.posType == 0x02 || record.posType == 0x12;
    if (record.tripDelta case final int count) {
      if (credit || count > 0) return '充次';
      return count < 0 ? '扣次' : '交易';
    }
    if (isLocalCountPurse(record, profile)) return '交易';
    if (credit) return '充值';
  }
  if (profile == LocalTripProfile.macau) {
    return switch (record.posType) {
      0x02 => '充值',
      0x06 || 0x09 => '消费',
      _ => '交易',
    };
  }
  if (record.balanceDelta < 0) return '消费';
  // 武汉通也会保留未知类型的正金额。只有 0x02 证明这一笔是充值。
  if (record.balanceDelta > 0 &&
      (profile != LocalTripProfile.wuhan || record.posType == 0x02)) {
    return '充值';
  }
  return '交易';
}

/// 地方交通卡行程展示数据：时间 / 金额沿卡内字段口径（分），时钟按
/// 卡片解析时的本地呈现；交易后余额在缺少钱包连续账本证据时不展示
/// （与 CU 行程展示一致，避免把未重建的 0 余额当作真实余额）。
TripCardPresentation<LocalTripSourceFilter> describeLocalTrip(
  ApduRecord record, {
  required String currencySymbol,
  LocalTripProfile profile = LocalTripProfile.general,
  String? cityName,
  bool remote = false,
  String? titlePrefix,
}) {
  final source = localTripSourceOf(record, profile: profile);
  final macau = profile == LocalTripProfile.macau;
  final wuhan = profile == LocalTripProfile.wuhan;
  final ledgerSequence = wuhan
      ? WuhanTongCard.transactionSequence(record.rawBody ?? record.response)
      : record.statusCode;
  final hasLedgerSequence =
      macau ||
      wuhan ||
      profile == LocalTripProfile.suxin ||
      profile == LocalTripProfile.cika ||
      profile == LocalTripProfile.tft;
  final kindLabel = localTripKindLabel(record, profile: profile);
  final isRecharge = kindLabel == '充值' && record.tripDelta == null;
  final tft = profile == LocalTripProfile.tft;
  final carrier = tft ? record.terminalCarrier : null;
  final terminalType = switch (carrier) {
    13 => '快速公交（BRT）',
    1 => '公共汽电车',
    2 => '轨道交通',
    _ => null,
  };
  final station = terminalType == null ? null : record.terminalStation;
  final mode = switch (source) {
    LocalTripSourceFilter.tft when !isRecharge && kindLabel != '充次' =>
      switch (carrier) {
        13 || 1 => TripModeFilter.bus,
        2 => TripModeFilter.rail,
        _ => TripModeFilter.other,
      },
    LocalTripSourceFilter.metro when record.balanceDelta <= 0 =>
      TripModeFilter.rail,
    LocalTripSourceFilter.bus when record.balanceDelta <= 0 =>
      TripModeFilter.bus,
    _ => TripModeFilter.other,
  };
  // A legacy count ticket can have a balanceDelta but no explicit tripDelta.
  // That raw value establishes neither a monetary amount nor a trip count.
  final countPurse = isLocalCountPurse(record, profile);
  final amountFen = countPurse
      ? null
      : macau
      ? MacauPassCard.amountMinor(record)
      : record.balanceDelta;
  final symbol = macau ? Currency.mop.symbol : currencySymbol;
  final tripDelta = record.tripDelta;
  final countText = tripDelta == null ? null : localTripCountText(tripDelta);
  final amountText =
      tripDelta != null || amountFen == null || (!macau && amountFen == 0)
      ? null
      : '${amountFen < 0
                ? '-'
                : amountFen > 0
                ? '+'
                : ''}$symbol'
            '${(amountFen.abs() / 100).toStringAsFixed(2)}';
  final epoch = record.timestamp.millisecondsSinceEpoch;
  final time = _recordTime(
    (macau || (tft && record.timestamp.isUtc)) && epoch != 0
        ? ApduRecord.restoreTimestamp(
            epoch + const Duration(hours: 8).inMilliseconds,
            isUtc: true,
          )
        : record.timestamp,
    secondsKnown: !wuhan && profile != LocalTripProfile.lingnan,
  );
  // The LNT year is inferred; its minute must remain a display observation,
  // not a verified instant used to join two independent wallet events.
  final timeLabel = time == null || profile != LocalTripProfile.lingnan
      ? time
      : '$time（年份推断，秒未知）';
  final rawHex = _recordRaw(record);
  final info = TripEntryInfo(
    sourceLabel: localTripSourceLabels[source]!,
    title: isRecharge
        ? '充值'
        : [
            if (titlePrefix != null && titlePrefix.isNotEmpty) titlePrefix,
            if (mode != TripModeFilter.other) ?terminalType,
            kindLabel,
            ?countText,
            if (macau || wuhan) ...[
              if (ledgerSequence != null) '卡内交易序号 $ledgerSequence',
            ] else
              '序号 ${record.recordNumber}',
          ].join(' · '),
    timeText: timeLabel,
    amountText: amountText,
    isConsume: macau ? kindLabel == '消费' : amountFen != null && amountFen < 0,
    isRecharge: isRecharge,
    subText: station ?? (tft && mode != TripModeFilter.other ? '站点未记录' : null),
    category: switch (mode) {
      TripModeFilter.rail => '轨道交通',
      TripModeFilter.bus => terminalType ?? '公共汽电车',
      TripModeFilter.other => null,
    },
    rawHex: rawHex,
    fields: [
      ('记录类型', kindLabel),
      if (isRecharge && titlePrefix != null && titlePrefix.isNotEmpty)
        ('钱包', titlePrefix),
      (hasLedgerSequence ? '文件记录号' : '交易序号', '${record.recordNumber}'),
      ('交易时间', timeLabel ?? '未知'),
      if (profile == LocalTripProfile.lingnan) ('时间精度', '年份推断，秒未知'),
      if (amountText != null) ('金额变化', amountText),
      if (countText != null || countPurse) ('次数变化', countText ?? '未知'),
      if (record.directory case final name?) ('目录', name),
      if (hasLedgerSequence) ...[
        ('卡内交易序号', ledgerSequence?.toString() ?? '未知'),
        (
          '交易类型码',
          '0x${record.posType.toRadixString(16).padLeft(2, '0').toUpperCase()}',
        ),
      ] else
        (
          '状态字节',
          '0x${record.statusCode.toRadixString(16).padLeft(2, '0').toUpperCase()}',
        ),
      if (record.terminalHex != null && record.terminalHex!.isNotEmpty)
        ('终端 HEX', record.terminalHex!),
      if (terminalType != null) ('终端类型', terminalType),
      if (station != null) ('站点', station),
      if (record.cityCode > 0 && (!tft || terminalType != null))
        ('城市代码', record.cityCode.toString()),
      ('来源文件', record.label ?? localTripSourceLabels[source]!),
      if (cityName != null && cityName.isNotEmpty) ('城市', cityName),
    ],
  );
  return TripCardPresentation(
    info: info,
    source: source,
    mode: mode,
    dateText: time == null ? '日期未知' : (time.split(' ').first),
    remote: remote,
    journeyEvent: JourneyEvent(
      payload: info,
      mode: mode,
      role: JourneyEventRole.unknown,
      endpoint: JourneyEndpoint(
        station: station,
        time: profile == LocalTripProfile.lingnan || time == null
            ? null
            : record.timestamp,
        timeText: timeLabel,
      ),
      amountText: amountText,
    ),
  );
}

String? _recordTime(DateTime timestamp, {bool secondsKnown = true}) {
  if (timestamp.millisecondsSinceEpoch == 0) return null;
  String two(int value) => value.toString().padLeft(2, '0');
  return '${timestamp.year}-${two(timestamp.month)}-${two(timestamp.day)} '
      '${two(timestamp.hour)}:${two(timestamp.minute)}'
      '${secondsKnown ? ':${two(timestamp.second)}' : ''}';
}

String? _recordRaw(ApduRecord record) {
  final bytes = record.response ?? record.rawBody;
  if (bytes == null || bytes.isEmpty) return null;
  return bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join();
}

/// 归档字段 → [ApduRecord]：卡片详情 / 恢复现场用捕获时保存的字段还原
/// 地方卡行程，复用同一票据式展示；无法还原（缺关键字段）返回 null。
ApduRecord? restoreLocalTripRecord(
  Map<String, dynamic> fields, {
  LocalTripProfile profile = LocalTripProfile.general,
}) {
  if (profile == LocalTripProfile.macau) {
    return restoreMacauPassApplicationRecord(fields);
  }
  final recordNumber = fields['recordNumber'];
  final raw = fields['rawBody'] ?? fields['response'];
  final timestamp = fields['timestamp'];
  if (recordNumber is! int || timestamp is! int) return null;
  final record = ApduRecord()
    ..directory = fields['directory'] is String
        ? fields['directory'] as String
        : null
    ..tripDelta = fields['tripDelta'] is int ? fields['tripDelta'] as int : null
    ..recordNumber = recordNumber
    ..fileSelector = fields['fileSelector'] is int
        ? fields['fileSelector'] as int
        : 0
    ..statusCode = fields['statusCode'] is int ? fields['statusCode'] as int : 0
    ..posType = fields['posType'] is int
        ? fields['posType'] as int
        : fields['subtype'] is int
        ? fields['subtype'] as int
        : 0
    ..balanceDelta = fields['balanceDelta'] is int
        ? fields['balanceDelta'] as int
        : fields['amountDelta'] is int
        ? fields['amountDelta'] as int
        : 0
    ..cityCode = fields['cityCode'] is int ? fields['cityCode'] as int : 0
    ..isMetro = fields['isMetro'] == true
    ..isBus = fields['isBus'] == true
    ..isFerry = fields['isFerry'] == true
    ..isOtherA = fields['isOtherA'] == true
    ..isOtherB = fields['isOtherB'] == true
    ..terminalHex = fields['terminalHex'] is String
        ? fields['terminalHex'] as String
        : null
    ..terminalCarrier = fields['terminalCarrier'] is int
        ? fields['terminalCarrier'] as int
        : null
    ..terminalStation = fields['terminalStation'] is String
        ? fields['terminalStation'] as String
        : null
    ..label = fields['label'] is String ? fields['label'] as String : null;
  record.timestamp = ApduRecord.restoreTimestamp(
    timestamp,
    isUtc:
        profile == LocalTripProfile.lingnan ||
        fields['yearInferred'] == true ||
        fields['utc'] == true,
  );
  if (raw is List &&
      (profile != LocalTripProfile.wuhan ||
          raw.every((byte) => byte is int && byte >= 0 && byte <= 255))) {
    record.rawBody = Uint8List.fromList(
      raw.map((value) => value is int ? value : 0).toList(),
    );
  }
  return record;
}

LocalTripProfile localTripProfileOf(
  Map<String, dynamic> fields, {
  String? cardType,
}) => switch (fields['profile'] ?? cardType) {
  'beijing' => LocalTripProfile.beijing,
  'wuhan' => LocalTripProfile.wuhan,
  'lingnan' || 'lingnanTong' => LocalTripProfile.lingnan,
  'shenzhen' || 'shenzhenTong' => LocalTripProfile.shenzhen,
  'macau' || 'macauPass' => LocalTripProfile.macau,
  'suzhou_suxin' => LocalTripProfile.suxin,
  'suzhou_cika' => LocalTripProfile.cika,
  'tft' => LocalTripProfile.tft,
  _ => LocalTripProfile.general,
};
