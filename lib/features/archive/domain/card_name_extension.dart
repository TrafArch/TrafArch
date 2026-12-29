import '../../../shared/card_clock.dart';
import '../data/app_database.dart';
import 'card_session_snapshot.dart';
import 'card_types.dart';
import 'archive_balance.dart';

/// 卡片档案展示规则（唯一来源，页面不得各自判断）：
/// - 名称：用户自定义名称优先，回退自动识别的正式卡名，再回退卡型
///   通用名称（不猜测具体卡名）；
/// - 卡号 / 余额 / 交易条数 / 最近读取时间：按存档快照生成展示文本。
extension SavedCardDisplayName on SavedCard {
  String? get _custom => _nonEmpty(customName?.trim());
  String? get _official =>
      _nonEmpty(officialCardDisplayName(cardType, officialName?.trim()));

  /// 主名称：自定义名称 > 解析器确认的单标岭南通名称 > 正式卡名 > 卡型兜底名称。
  String get displayName => _custom ?? _official ?? cardTypeLabel(cardType);

  /// 副标题：改名后仍保留展示正式卡名（正式名称不因改名丢失）；
  /// 其余按 发行方 / 城市 顺序拼接；均为空时回退卡型通用名称。
  String get subtitle {
    final parts = [
      if (_custom != null) ?_official,
      ?_nonEmpty(issuerName?.trim()),
      ?_nonEmpty(cityName?.trim()),
    ];
    return parts.isEmpty ? cardTypeLabel(cardType) : parts.join(' · ');
  }

  /// 卡号展示文本（完整卡号，不脱敏）；未读取到时为「卡号未提供」。
  String get cardNumberText => cardNumber ?? '卡号未提供';

  /// 余额快照展示文本（如「¥ 2.00」/「HK$ 2.00」）；未读到余额时为 null。
  String? get balanceText {
    if (cardType == CardTypes.macauPass) {
      return archivedMacauBalanceText(
        this,
        retainedBalanceSnapshot(this, sessionSnapshot),
      );
    }
    final snapshot = sessionSnapshot;
    final net = archivedOctopusNetBalanceText(this, snapshot);
    if (net != null) return net;
    final interpretation = capturedBalanceInterpretation(this, snapshot);
    if (interpretation != null) return interpretation.accountBalanceText;
    if (isOctopusArchiveCard(this)) return unknownHistoricalOctopusBalance;
    final fen = balanceFen;
    if (fen == null) return null;
    final source = retainedBalanceSnapshot(this, snapshot);
    return (source?.context.minorUnitDigits != null
            ? source!.context
            : ArchiveContext(currencyCode: currencyCode, minorUnitDigits: 2))
        .formatAmount(fen);
  }

  /// 交易记录条数展示文本（如「41条」）；未记录时为 null。
  String? get transactionCountText {
    final count = transactionCount;
    return count == null ? null : '$count条';
  }

  DateTime? get _lastRead => lastReadAt == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(lastReadAt!);

  /// 最近读取时间短文本（如「10月14日 21:40」）；未记录时为 null。
  String? get lastReadShortText {
    final t = _lastRead;
    return t == null
        ? null
        : '${t.month}月${t.day}日 ${cardClockText(t, secondsKnown: false)}';
  }

  /// 最近读取时间完整文本（如「2026-10-14 21:40:00」）；未记录时为 null。
  String? get lastReadFullText {
    final t = _lastRead;
    return t == null ? null : cardDateTimeText(t);
  }

  /// 最近一次保存到档案的行程记录快照；无快照（未保存过行程数据）或
  /// 数据损坏时为 null（详情页不展示行程区块）。
  CardSessionSnapshot? get sessionSnapshot {
    final json = sessionDataJson;
    if (json == null || json.isEmpty) return null;
    return CardSessionSnapshot.decode(json);
  }
}

String? _nonEmpty(String? value) => value == '' ? null : value;
