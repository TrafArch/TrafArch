import 'dart:typed_data';

import '../../shared/card_clock.dart';
import '../../protocols/bytes.dart'
    show compactHex, formatHexByte, readBigEndian;
import '../../protocols/transit/local/cards/macau_pass_card.dart';
import '../../protocols/transit/local/cards/tft_local_card.dart';
import '../../protocols/transit/local/cards/wuhan_tong_card.dart';
import '../../protocols/transit/local/local_card_models.dart';
import '../../protocols/transit/multiapp/local_application_capture.dart'
    show restoreMacauPassApplicationRecord;
import '../../protocols/transit/tunion/tunion_codec.dart';
import '../reference_data/data/city_union_lookup_rules.dart';
import '../transit_analysis/transaction_scene.dart';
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
  general(null),
  beijing(null),
  wuhan(LocalTripSourceFilter.wuhan, hasLedgerSequence: true),
  lingnan(LocalTripSourceFilter.lingnan),
  shenzhen(LocalTripSourceFilter.shenzhen),
  macau(LocalTripSourceFilter.macau, hasLedgerSequence: true),
  suxin(LocalTripSourceFilter.suxin, hasLedgerSequence: true),
  cika(LocalTripSourceFilter.cika, hasLedgerSequence: true),
  tft(LocalTripSourceFilter.tft, hasLedgerSequence: true);

  const LocalTripProfile(this._source, {this._hasLedgerSequence = false});
  final LocalTripSourceFilter? _source;
  final bool _hasLedgerSequence;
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
  if (profile == LocalTripProfile.lingnan && record.isMetro) {
    return LocalTripSourceFilter.metro;
  }
  // These applications use the same SFI for different kinds of ledger.
  // A file selector alone does not identify a transport mode.
  if (profile._source case final source?) return source;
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

const _suxinPurchaseTypes = {0x06, 0x09, 0x12};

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
              ? _suxinPurchaseTypes.contains(record.posType)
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

/// Classify only a known local application. A CU-looking POS on an unrelated
/// wallet, or 0x18 alone, cannot establish a mode. Never reclassify the ledger.
SceneResult? _localScene(ApduRecord record, LocalTripProfile profile) {
  if (profile == LocalTripProfile.tft) {
    if (!const {1, 2, 13}.contains(record.terminalCarrier)) return null;
    final scene = TransactionScene.fromCarrier(record.terminalCarrier);
    return scene == null
        ? null
        : SceneResult(scene, '天府通终端分类 ${record.terminalCarrier}');
  }
  final terminalProfile = switch (profile) {
    LocalTripProfile.beijing => CuLocalTerminalProfile.beijing,
    LocalTripProfile.shenzhen => CuLocalTerminalProfile.shenzhen,
    LocalTripProfile.suxin => CuLocalTerminalProfile.suzhou,
    _ => null,
  };
  if (terminalProfile != null) {
    final pos = record.terminalHex;
    if (record.fileSelector != 0xc4 ||
        pos == null ||
        !RegExp(r'^[0-9a-fA-F]{12}$').hasMatch(pos) ||
        RegExp(r'^(0{12}|[Ff]{12})$').hasMatch(pos) ||
        record.tripDelta != null ||
        (profile == LocalTripProfile.suxin
            ? record.directory != 'SUXIN.DDF01' ||
                  !_suxinPurchaseTypes.contains(record.posType)
            : !hasLocalWalletAmount(record, profile, null)) ||
        record.balanceDelta >= 0) {
      return null;
    }
    final identity = CityUnionLookupRules.identifyTerminal(
      pos,
      profile: terminalProfile,
    );
    final scene = TransactionScene.fromCarrier(identity?.carrier);
    return scene == null
        ? null
        : SceneResult(scene, '地方卡终端分类 ${identity?.carrier}');
  }
  if (profile != LocalTripProfile.general &&
      profile != LocalTripProfile.lingnan) {
    return null;
  }
  if (record.isMetro) {
    return const SceneResult(TransactionScene.metro, '地铁流水标志');
  }
  if (record.isBus) return const SceneResult(TransactionScene.bus, '公交流水标志');
  if (record.isFerry) {
    return const SceneResult(TransactionScene.ferry, '轮渡流水标志');
  }
  return null;
}

/// 地方交通卡行程展示数据：时间 / 金额沿卡内字段口径（分），时钟按
/// 卡片解析时的本地呈现；交易后余额在缺少钱包连续账本证据时不展示
/// （与 CU 行程展示一致，避免把未重建的 0 余额当作真实余额）。
TripCardPresentation<LocalTripSourceFilter> describeLocalTrip(
  ApduRecord record, {
  required String currencySymbol,
  LocalTripProfile profile = LocalTripProfile.general,
}) {
  final source = localTripSourceOf(record, profile: profile);
  final macau = profile == LocalTripProfile.macau;
  final wuhan = profile == LocalTripProfile.wuhan;
  final ledgerSequence = wuhan
      ? WuhanTongCard.transactionSequence(record.rawBody ?? record.response)
      : record.statusCode;
  final hasLedgerSequence = profile._hasLedgerSequence;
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
  final civil = (macau || (tft && record.timestamp.isUtc)) && epoch != 0
      ? ApduRecord.restoreTimestamp(
          epoch + const Duration(hours: 8).inMilliseconds,
          isUtc: true,
        )
      : record.timestamp;
  final time = _recordTime(
    civil,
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
    timePeriod: transactionTimePeriod(civil),
    sceneResult: isRecharge
        ? const SceneResult(TransactionScene.recharge, '地方卡充值流水')
        : kindLabel == '充次'
        ? null
        : _localScene(record, profile),
    title: isRecharge
        ? '充值'
        : [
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
      (hasLedgerSequence ? '文件记录号' : '交易序号', '${record.recordNumber}'),
      ('交易时间', timeLabel ?? '未知'),
      if (profile == LocalTripProfile.lingnan) ('时间精度', '年份推断，秒未知'),
      if (amountText != null) ('金额变化', amountText),
      if (countText != null || countPurse) ('次数变化', countText ?? '未知'),
      if (record.directory case final name?) ('目录', name),
      if (hasLedgerSequence) ...[
        ('卡内交易序号', ledgerSequence?.toString() ?? '未知'),
        ('交易类型码', '0x${formatHexByte(record.posType)}'),
      ] else
        ('状态字节', '0x${formatHexByte(record.statusCode)}'),
      if (record.terminalHex != null && record.terminalHex!.isNotEmpty)
        ('终端 HEX', record.terminalHex!),
      if (terminalType != null) ('终端类型', terminalType),
      if (station != null) ('站点', station),
      if (record.cityCode > 0 && (!tft || terminalType != null))
        ('城市代码', record.cityCode.toString()),
      ('来源文件', record.label ?? localTripSourceLabels[source]!),
    ],
  );
  return TripCardPresentation(
    info: info,
    source: source,
    mode: mode,
    dateText: time == null ? '日期未知' : (time.split(' ').first),
    remote: false,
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
  return cardDateTimeText(timestamp, secondsKnown: secondsKnown);
}

String? _recordRaw(ApduRecord record) {
  final bytes = record.response ?? record.rawBody;
  if (bytes == null || bytes.isEmpty) return null;
  return compactHex(bytes);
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
  T? field<T>(String key) {
    final value = fields[key];
    return value is T ? value : null;
  }

  final record = ApduRecord()
    ..directory = field<String>('directory')
    ..tripDelta = field<int>('tripDelta')
    ..recordNumber = recordNumber
    ..fileSelector = field<int>('fileSelector') ?? 0
    ..statusCode = field<int>('statusCode') ?? 0
    ..posType = field<int>('posType') ?? field<int>('subtype') ?? 0
    ..balanceDelta =
        field<int>('balanceDelta') ?? field<int>('amountDelta') ?? 0
    ..cityCode = field<int>('cityCode') ?? 0
    ..isMetro = fields['isMetro'] == true
    ..isBus = fields['isBus'] == true
    ..isFerry = fields['isFerry'] == true
    ..isOtherA = fields['isOtherA'] == true
    ..isOtherB = fields['isOtherB'] == true
    ..terminalHex = field<String>('terminalHex')
    ..terminalCarrier = field<int>('terminalCarrier')
    ..terminalStation = field<String>('terminalStation')
    ..label = field<String>('label');
  record.timestamp = ApduRecord.restoreTimestamp(
    timestamp,
    isUtc:
        profile == LocalTripProfile.lingnan ||
        fields['yearInferred'] == true ||
        fields['utc'] == true,
  );
  if (profile == LocalTripProfile.beijing &&
      !record.timestamp.isUtc &&
      fields['capturedTimes'] == null &&
      fields['timeZoneOffsetMinutes'] == null &&
      hasLocalWalletAmount(record, profile, null)) {
    record.timestamp = _verifiedPurseClock(record, raw) ?? record.timestamp;
  }
  if (raw is List &&
      (profile != LocalTripProfile.wuhan ||
          raw.every((byte) => byte is int && byte >= 0 && byte <= 255))) {
    record.rawBody = Uint8List.fromList(
      raw.map((value) => value is int ? value : 0).toList(),
    );
  }
  return record;
}

/// The legacy C4 wallet saved a device-local epoch. Recover the printed
/// calendar only from the complete matching record, before byte coercion.
/// UTC carries its calendar fields here and does not establish a time zone.
DateTime? _verifiedPurseClock(ApduRecord record, Object? raw) {
  if (record.timestamp.millisecondsSinceEpoch == 0 ||
      raw is! List ||
      raw.length != 23 ||
      !raw.every((b) => b is int && b >= 0 && b <= 255)) {
    return null;
  }
  final bytes = raw.cast<int>();
  if (record.statusCode != readBigEndian(bytes, 0, 2) ||
      record.balanceDelta.abs() != readBigEndian(bytes, 6, 3) ||
      record.posType != bytes[9] ||
      record.terminalHex != compactHex(bytes.sublist(10, 16))) {
    return null;
  }
  final wall = TUnionCodec.parseBcdDateTime(
    bytes.sublist(16, 23),
    utcOffsetMinutes: 0,
  );
  if (wall == null) return null;
  // Do not repair unrelated epochs by guessing an arbitrary offset.
  final delta = wall.difference(record.timestamp);
  if (delta.abs() > const Duration(hours: 14) ||
      delta.inMilliseconds % Duration.millisecondsPerMinute != 0) {
    return null;
  }
  return wall;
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
