library;

import '../../card_parser.dart';
import '../../city_union/city_union_models.dart';
import '../../tunion/tunion_models.dart';
import '../local_card_models.dart';

/// 上海交通卡（交通联合版）识别常量。
///
/// 供历史快照和展示使用。采集层分别探测 TU 与 CU。
abstract final class ShanghaiTransitUnionIds {
  /// 展示 / 日志用模块名。
  static const String moduleName = '上海交通卡（交通联合版）';

  /// 卡号（应用序列号）IIN 前缀。
  ///
  /// 仅作辅助线索：卡片内部是否真的具备 TU / CU 应用结构，必须由
  /// AID 选择结果与实际读取数据确认，前缀不能单独证明应用结构。
  static const String cardNumberPrefix = '31047700';

  /// 已确认 CU 应用的 0x15 原始前四字节（HEX），不是通用两字节 issuerCode。
  static const String issuerIdPrefix = '86982000';

  /// 两个应用的展示名（日志 / 状态文本）。
  static const String tuSystem = '交通联合（TU）';
  static const String cuSystem = '城市一卡通（CU）';
}

abstract final class HarbinTransitUnionIds {
  static const String moduleName = '哈尔滨城市通（交通联合版）';

  /// 已发布 TU 卡种目录中的哈尔滨城市通卡号前缀。
  static const String cardNumberPrefix = '31049702';
}

/// 上海交通卡与哈尔滨城市通双应用识别结果。
///
/// `Available` 表示**实际读取并解析后确认可用**（应用已确认 + 读取成功 +
/// 数据完整），不代表卡片理论上一定只具有某一种应用。
enum ShanghaiTransitUnionStatus {
  bothAvailable,
  tuOnlyAvailable,
  cuOnlyAvailable,
  recognizedButUnreadable,
  unknown,
}

/// 单侧应用（TU / CU）的独立识读结果。
///
/// 三个状态分开记录，互不替代：
/// - [confirmed]：应用是否确认（AID 选择成功，结构存在）；
/// - [readSucceeded]：读取是否成功（拿到可解析的数据）；
/// - [dataComplete]：数据是否完整（关键标识与钱包数据齐全）。
///
/// [card] 和 [records] 分别保留各侧原始产物。
class ShanghaiTransitApplication {
  const ShanghaiTransitApplication({
    required this.system,
    required this.cardInfo,
    required this.records,
    this.confirmed = false,
    this.readSucceeded = false,
    this.dataComplete = false,
    this.card,
    this.identity,
  });

  /// 应用名（[ShanghaiTransitUnionIds.tuSystem] / [ShanghaiTransitUnionIds.cuSystem]）。
  final String system;

  /// 应用是否确认（AID 选择成功）。
  final bool confirmed;

  /// 上海 TU 证据只来自已确认 TU 的纯数字卡号，不依赖余额或 CU。
  bool get isShanghaiTu =>
      _matchesTuPrefix(ShanghaiTransitUnionIds.cardNumberPrefix);

  bool get isHarbinTu =>
      _matchesTuPrefix(HarbinTransitUnionIds.cardNumberPrefix);

  bool _matchesTuPrefix(String prefix) =>
      system == ShanghaiTransitUnionIds.tuSystem &&
      confirmed &&
      [
        identity?.displayCardNumber,
        card?.info.displayCardNumber,
        cardInfo.cardNumber,
      ].any(
        (value) => tuIdentityDigits(value?.trim())?.startsWith(prefix) ?? false,
      );

  bool get isDualCityTu => isShanghaiTu || isHarbinTu;

  /// 读取是否成功（TU：完整识读返回结果；CU：读到非空标准文件）。
  final bool readSucceeded;

  /// 数据是否完整（关键标识 + 钱包数据齐全）。
  final bool dataComplete;

  /// 该侧解析产物（失败时为 null）。
  final ParsedCard? card;

  /// 该侧可用的卡片标识（TU：交通联合卡信息；CU：钱包余额视图）。
  final TUnionCardInfo? identity;

  /// 该侧独立的新架构卡汇总（不与另一侧混用）。
  final CardInfo cardInfo;

  /// 该侧原始记录（含行程流水），不与另一侧混用。
  final List<ApduRecord> records;

  /// 实际可用：应用已确认 + 读取成功 + 数据完整。
  bool get available => confirmed && readSucceeded && dataComplete;

  /// 城市一卡通公共应用基本信息文件（SFI 0x15）；非 CU 侧或未读到时为 null。
  CjT331PublicInfo? get cityUnionPublicInfo =>
      card?.cityUnionFiles.whereType<CjT331PublicInfo>().firstOrNull;
}

/// 行程合并结果：去重后的记录 + 去掉的重复条数。
class ShanghaiTransitTripMerge {
  const ShanghaiTransitTripMerge({
    required this.records,
    required this.duplicateCount,
  });

  final List<ApduRecord> records;
  final int duplicateCount;
}

/// TU / CU 行程去重：同一笔交易在两侧都记录时只保留一份。
///
/// 判重条件（全部满足才判重，宁可不删也不误删）：
/// - 交易时间精确到分钟一致（时间不可用时该条不参与判重）；
/// - 终端号可判定且一致（含 16 位 / 12 位 BCD 的包含关系）；
/// - 交易类型不矛盾（消费 / 充值；类型未知时不阻断判重）。
///
/// 保留顺序为 TU 记录在前、CU 独有记录在后，便于展示层对照。
abstract final class ShanghaiTransitTripMerger {
  static ShanghaiTransitTripMerge merge({
    required List<ApduRecord> tuRecords,
    required List<ApduRecord> cuRecords,
  }) {
    final merged = List<ApduRecord>.of(tuRecords);
    final seen = [for (final record in merged) ?_entryOf(record)];
    var duplicates = 0;
    for (final record in cuRecords) {
      final entry = _entryOf(record);
      final isDuplicate =
          entry != null &&
          seen.any(
            (s) =>
                s.minuteEpoch == entry.minuteEpoch &&
                _sameTerminal(s.terminal, entry.terminal) &&
                _compatible(s.kind, entry.kind),
          );
      if (isDuplicate) {
        duplicates++;
        continue;
      }
      merged.add(record);
      if (entry != null) seen.add(entry);
    }

    return ShanghaiTransitTripMerge(
      records: List<ApduRecord>.unmodifiable(merged),
      duplicateCount: duplicates,
    );
  }

  static _SeenTrip? _entryOf(ApduRecord record) {
    if (record.timestamp.millisecondsSinceEpoch <= 0) return null;
    final terminal = _normalizeTerminal(record.terminalHex);
    if (terminal == null) return null;
    final t = record.timestamp;
    final minute = DateTime(t.year, t.month, t.day, t.hour, t.minute);
    return (
      minuteEpoch:
          minute.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute,
      terminal: terminal,
      kind: _kindOf(record),
    );
  }

  /// 终端号规范化：去分隔符并大写；全 0（未写入）视为不可判定。
  static String? _normalizeTerminal(String? raw) {
    if (raw == null) return null;
    final cleaned = raw.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
    if (cleaned.isEmpty) return null;
    if (cleaned.replaceAll('0', '').isEmpty) return null;
    return cleaned;
  }

  /// 终端号一致判定：TU 为 16 位、CU 为 12 位 BCD，按包含关系比对。
  static bool _sameTerminal(String a, String b) {
    if (a == b) return true;
    if (a.length < 8 || b.length < 8) return false;
    return a.endsWith(b) || b.endsWith(a);
  }

  static _TripKind _kindOf(ApduRecord record) {
    final label = record.label ?? '';
    if (label.startsWith('CU 0x10')) return _TripKind.recharge;
    if (label.startsWith('CU 0x18') ||
        label.startsWith('CU 0x06') ||
        label.startsWith('CU 0x1A')) {
      return _TripKind.consume;
    }
    if (record.balanceDelta > 0) return _TripKind.recharge;
    if (record.balanceDelta < 0) return _TripKind.consume;
    return _TripKind.unknown;
  }

  static bool _compatible(_TripKind a, _TripKind b) =>
      a == _TripKind.unknown || b == _TripKind.unknown || a == b;
}

/// 上海交通卡与哈尔滨城市通双路识读的合并结果。
///
/// - [status]：由两侧实际读取结果判定；
/// - [isShanghaiTransitUnion]：已确认 TU + TU 来源上海卡号前缀；
/// - [mergedRecords]：去重后的行程流水；
/// - [mergedCard]：城市 TU 身份成立时产出的统一 [ParsedCard]。
class ShanghaiTransitUnionResult {
  const ShanghaiTransitUnionResult({
    required this.status,
    required this.matchedPrefix,
    required this.structureConfirmed,
    required this.isShanghaiTransitUnion,
    required this.mergedRecords,
    required this.mergedCardInfo,
    required this.mergedCard,
  });

  /// 识别状态（仅描述两路数据的实际可用性）。
  final ShanghaiTransitUnionStatus status;

  /// 命中的辅助前缀（卡号 IIN / 发卡机构标识）；未命中为 null。
  final String? matchedPrefix;

  /// 是否至少一侧应用结构已被确认（AID 选择成功）。
  final bool structureConfirmed;

  /// 是否为上海交通卡（交通联合版）：只依赖 TU 侧的上海卡号证据。
  final bool isShanghaiTransitUnion;

  /// 合并后的行程流水（TU 在前，CU 独有记录在后，已去重）。
  final List<ApduRecord> mergedRecords;

  /// 合并后的新架构卡汇总（TU 侧可用时优先 TU）。
  final CardInfo mergedCardInfo;

  /// 统一解析结果；本卡种不成立时为 null（调用方回退普通 TU / CU 结果）。
  final ParsedCard? mergedCard;

  /// 新架构读取汇总（供统一识读结果携带）。
  ReadResult get readResult => ReadResult(
    info: mergedCardInfo,
    records: mergedRecords,
    extras: CardExtras(),
  );

  factory ShanghaiTransitUnionResult.build({
    required ShanghaiTransitApplication tu,
    required ShanghaiTransitApplication cu,
  }) {
    final structureConfirmed = tu.confirmed || cu.confirmed;
    final shanghai = tu.isShanghaiTu;
    final harbin = tu.isHarbinTu;
    final dualCity = tu.isDualCityTu;

    final status = switch ((tu.available, cu.available)) {
      (true, true) => ShanghaiTransitUnionStatus.bothAvailable,
      (true, false) => ShanghaiTransitUnionStatus.tuOnlyAvailable,
      (false, true) => ShanghaiTransitUnionStatus.cuOnlyAvailable,
      _ =>
        structureConfirmed
            ? ShanghaiTransitUnionStatus.recognizedButUnreadable
            : ShanghaiTransitUnionStatus.unknown,
    };

    final merge = ShanghaiTransitTripMerger.merge(
      tuRecords: tu.records,
      cuRecords: cu.records,
    );

    final preferTu =
        dualCity || tu.available || (!cu.available && tu.readSucceeded);
    return ShanghaiTransitUnionResult(
      status: status,
      matchedPrefix: shanghai
          ? ShanghaiTransitUnionIds.cardNumberPrefix
          : harbin
          ? HarbinTransitUnionIds.cardNumberPrefix
          : _cuPrefix(cu),
      structureConfirmed: structureConfirmed,
      isShanghaiTransitUnion: shanghai,
      mergedRecords: merge.records,
      mergedCardInfo: (preferTu ? tu : cu).cardInfo.copy()
        ..isTU = tu.available
        ..isCU = cu.available,
      mergedCard: dualCity ? _buildMergedCard(tu, cu, harbin: harbin) : null,
    );
  }

  /// 辅助前缀匹配：卡号 IIN 优先，回退发卡机构标识。
  /// CU 发行标识只保留为辅助线索，不能替代 [ShanghaiTransitApplication.isShanghaiTu]。
  static String? _cuPrefix(ShanghaiTransitApplication cu) {
    if (!cu.confirmed) return null;
    // CjT331PublicInfo 保留完整原始文件的 HEX；按 TripReader subList(0, 4)
    // 取四字节，不拼接解码字段，也不使用 TU 发行方作为 CU 证据。
    final raw = cu.cityUnionPublicInfo?.rawHex.replaceAll(RegExp(r'\s+'), '');
    const prefix = ShanghaiTransitUnionIds.issuerIdPrefix;
    return raw != null &&
            raw.length >= prefix.length &&
            raw.substring(0, prefix.length).toUpperCase() == prefix
        ? prefix
        : null;
  }

  /// 统一解析结果：TU 侧优先承载卡信息 / 交易 / 过程记录，CU 侧承载
  /// 标准文件视图与住建部钱包余额；两套钱包互不覆盖。
  static ParsedCard? _buildMergedCard(
    ShanghaiTransitApplication tu,
    ShanghaiTransitApplication cu, {
    required bool harbin,
  }) {
    final tuCard = tu.card;
    final cuCard = cu.card;
    final info =
        tuCard?.info ??
        _infoFromCityUnion(cu.cityUnionPublicInfo, cuCard?.info.balanceFen);
    if (info == null) return null;
    final tuAid = tuCard?.selectedAidHex ?? '';
    return ParsedCard(
      parserId: harbin
          ? CardParserIds.harbinTunion
          : CardParserIds.shanghaiTunion,
      parserName: harbin
          ? HarbinTransitUnionIds.moduleName
          : ShanghaiTransitUnionIds.moduleName,
      info: info,
      transactions: tuCard?.transactions ?? const [],
      transactionFileObserved: tuCard?.transactionFileObserved ?? false,
      transitProcessRecords: tuCard?.transitProcessRecords ?? const [],
      cityUnionFiles: cuCard?.cityUnionFiles ?? const [],
      cityUnionBalanceFen: cuCard?.info.balanceFen,
      dualApplication: tu.available && cu.available,
      selectedAidHex: tuAid.isNotEmpty ? tuAid : (cuCard?.selectedAidHex ?? ''),
    );
  }

  /// CU 侧单独可用时，以公共应用基本信息文件（SFI 0x15）构建统一卡信息。
  static TUnionCardInfo? _infoFromCityUnion(
    CjT331PublicInfo? public,
    int? balanceFen,
  ) {
    if (public == null && balanceFen == null) return null;
    return TUnionCardInfo(
      applicationSerial: public?.applicationSerialNumber,
      cityCode: public?.cityCode,
      effectiveDate: _dateOf(public?.applicationStartDate),
      expireDate: _dateOf(public?.applicationExpiryDate),
      balanceFen: balanceFen,
    );
  }

  static DateTime? _dateOf(String? value) {
    if (value == null || value.isEmpty) return null;
    return DateTime.tryParse(value);
  }
}

enum _TripKind { consume, recharge, unknown }

typedef _SeenTrip = ({int minuteEpoch, String terminal, _TripKind kind});
