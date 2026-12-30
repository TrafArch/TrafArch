import '../../transit_analysis/tunion_analysis_models.dart';
import '../../../protocols/transit/card_parser.dart';
import '../../reference_data/data/tunion_knowledge_base.dart';
import '../../../protocols/transit/city_union/city_union_models.dart';
import '../domain/card_archive_identity.dart';
import '../domain/card_fingerprint.dart';
import '../domain/card_types.dart';

/// 卡片识别引擎：按解析器分派卡种 → 匹配城市 / 发行方 / 正式卡名，
/// 产出可供归档的识别结果（正式名称与自定义名称分离，见 CardRepository）。
///
/// 原则：识别规则集中在本模块（勿写在 UI 中）；没有可靠证据时不猜测
/// 具体卡名 / 城市 / 发行方，由展示层回退通用名称。
class CardIdentificationService {
  /// 交通知识库（卡种目录 = 卡号前缀库、发卡机构指纹、城市码表）。
  final KnowledgeBase knowledge;

  const CardIdentificationService(this.knowledge);

  static const _parserTypes = {
    CardParserIds.shanghaiTunion: CardTypes.shanghaiTransitUnion,
    CardParserIds.harbinTunion: CardTypes.harbinTransitUnion,
    CardParserIds.shenzhenTunion: CardTypes.shenzhenTunion,
    CardParserIds.lingnanTunion: CardTypes.lingnanTunion,
  };

  /// 按解析器分派识别（新增卡型解析器时在此登记识别逻辑）；
  /// 无法确定卡型或无法生成稳定指纹（关键标识未读到）时返回 null，
  /// 调用方跳过建档（不猜测）。
  IdentifiedCard? identify(ParsedCard card, {CardIdentity? analysisIdentity}) {
    switch (card.parserId) {
      case CardParserIds.tunion:
      case CardParserIds.shenzhenTunion:
      case CardParserIds.lingnanTunion:
        return _identifyTUnion(card, analysisIdentity);
      case CardParserIds.shanghaiTunion:
        return _identifyShanghaiTransitUnion(card, analysisIdentity);
      case CardParserIds.harbinTunion:
        return _selectedAid(card) == 'A00000000386980701'
            ? _identifyCityUnion(card)
            : _identifyTUnion(card, analysisIdentity);
      case CardParserIds.lingnanTong:
      case CardParserIds.beijingBmac:
        final lingnan = card.parserId == CardParserIds.lingnanTong;
        final number = card.info.applicationSerial;
        final fingerprint = CardFingerprint.build(
          system: card.parserId,
          issuerId: lingnan ? card.info.issuerId : null,
          cardNumber: number,
        );
        if (fingerprint == null) return null;
        return IdentifiedCard(
          fingerprint: fingerprint,
          identity: resolve(
            cardType: lingnan ? CardTypes.lingnanTong : CardTypes.beijingBmac,
            officialName: lingnan ? '岭南通' : '北京市政交通一卡通（BMAC）',
            cityName: lingnan ? null : '北京',
            source: CardIdentificationSources.parserOnly,
          ),
          cardNumber: number,
        );
      case CardParserIds.localCard:
        final info = card.localCard?.info;
        if (info == null) return null;
        // 地方卡与澳门通都用应用卡号构建稳定指纹，展示卡号不参与匹配。
        final fingerprint = CardFingerprint.build(
          system: CardParserIds.localCard,
          cardNumber: info.cardNumber,
        );
        if (fingerprint == null) return null;
        final macau = info.isMacauPass;
        return IdentifiedCard(
          fingerprint: fingerprint,
          identity: resolve(
            cardType: macau ? CardTypes.macauPass : CardTypes.localCard,
            officialName: macau ? '澳门通' : info.cardKindLabel,
            cityName: macau ? '澳门' : null,
            source: CardIdentificationSources.parserOnly,
          ),
          cardNumber: macau
              ? info.cardNumber
              : info.displayCardNumber ?? info.cardNumber,
        );
      case CardParserIds.cityUnion:
        return _identifyCityUnion(card);
      default:
        return null;
    }
  }

  /// 统一结果构建器：校验并规范化各字段（空串 / 空白视为未知，保持
  /// null 交由展示层回退通用名称），不猜测具体卡名。
  CardArchiveIdentity resolve({
    required String cardType,
    String? officialName,
    String? issuerName,
    String? cityName,
    String source = CardIdentificationSources.unknown,
    double? confidence,
  }) {
    String? normalize(String? value) {
      final trimmed = value?.trim();
      return trimmed == null || trimmed.isEmpty ? null : trimmed;
    }

    return CardArchiveIdentity(
      cardType: cardType,
      officialName: normalize(officialName),
      issuerName: normalize(issuerName),
      cityName: normalize(cityName),
      identificationSource: source,
      confidence: confidence,
    );
  }

  String _selectedAid(ParsedCard card) =>
      card.selectedAidHex.replaceAll(' ', '').toUpperCase();

  String _source(String? name, String? city, {String? issuer}) => name != null
      ? CardIdentificationSources.cardCatalog
      : issuer != null
      ? CardIdentificationSources.issuerFingerprint
      : city != null
      ? CardIdentificationSources.cityCode
      : CardIdentificationSources.parserOnly;

  /// 交通联合（JT/T 978.2）：正式卡名与发卡地取自维护的卡种目录
  /// （卡号前缀库：卡号 IIN 优先，回退发卡机构标识）；发行方与城市
  /// 回退发卡机构指纹库与城市码表识别结果。均未命中时保持未知。
  IdentifiedCard? _identifyTUnion(
    ParsedCard card,
    CardIdentity? analysisIdentity,
  ) {
    final info = card.info;
    final catalog =
        knowledge.cardPrefixes.lookup(info.displayCardNumber) ??
        knowledge.cardPrefixes.lookupByIssuerId(info.issuerId);
    final officialName = catalog?.cardName;
    final issuerName = analysisIdentity?.operatorName;
    final cityName =
        catalog?.city ??
        _cityNameOf(knowledge.cities, info.cityCode) ??
        analysisIdentity?.cityName;
    // 置信度仅采用识别引擎的规则化证据权重（无证据时不记录，不做主观评分）。
    final rawConfidence = analysisIdentity?.confidence;
    final confidence = rawConfidence == null || rawConfidence <= 0
        ? null
        : rawConfidence;
    final identity = resolve(
      cardType:
          _parserTypes[card.parserId] ??
          CardTypes.regionalTunionType(info.applicationSerial) ??
          _refineTUnionType(officialName),
      officialName: officialName,
      issuerName: issuerName,
      cityName: cityName,
      source: _source(officialName, cityName, issuer: issuerName),
      confidence: confidence,
    );
    final fingerprint = CardFingerprint.build(
      system: CardParserIds.tunion,
      issuerId: info.issuerId,
      cardNumber: info.displayCardNumber,
    );
    if (fingerprint == null) return null;
    return IdentifiedCard(
      fingerprint: fingerprint,
      identity: identity,
      cardNumber: info.displayCardNumber,
    );
  }

  /// CU 卡名按公共信息四字节发行标识识别；城市目录仅提供地区参考。
  IdentifiedCard? _identifyCityUnion(ParsedCard card) {
    final publicInfo = card.cityUnionFiles
        .whereType<CjT331PublicInfo>()
        .firstOrNull;
    // An erased CU serial still has raw bytes, but cannot identify a card.
    if (publicInfo == null || publicInfo.applicationSerialNumber == null) {
      return null;
    }
    final catalog = knowledge.cityUnionCards.resolveCard(
      cityCode: publicInfo.cityCode,
      rawHex: publicInfo.rawHex.replaceAll(' ', ''),
    );
    final officialName = catalog?.cardName;
    final catalogCity = catalog?.city.trim();
    final cityName = catalogCity != null && catalogCity.isNotEmpty
        ? catalogCity
        : _cityNameOf(knowledge.cuCities, publicInfo.cityCode);
    final identity = resolve(
      cardType: _parserTypes[card.parserId] ?? CardTypes.cityUnion,
      officialName: officialName,
      cityName: cityName,
      source: _source(officialName, cityName),
    );
    final fingerprint = CardFingerprint.build(
      system: CardParserIds.cityUnion,
      issuerId: publicInfo.issuerCode,
      // 指纹必须用序列号原始字节：解码口径升级时指纹不变，
      // 同一张卡重新读卡会命中已有档案而不是新建。
      cardNumber: publicInfo.applicationSerialNumberRawHex,
    );
    if (fingerprint == null) return null;
    return IdentifiedCard(
      fingerprint: fingerprint,
      identity: identity,
      cardNumber: publicInfo.cityCardNumber,
    );
  }

  /// 由调用方选择 TU 或 CU 城市表，避免混用代码命名空间。
  String? _cityNameOf(CityTable? cities, String? code) {
    final trimmed = code?.trim();
    if (cities == null || trimmed == null || trimmed.isEmpty) return null;
    return cities.lookup(trimmed.toUpperCase())?.name ??
        cities.lookup(trimmed)?.name;
  }

  /// 卡种目录细化规则：按已验证的卡种目录（卡名特征）细化交通联合卡型；
  /// 未命中保持通用卡型 [CardTypes.chinaTunion]。新增卡种时在此维护。
  static String _refineTUnionType(String? officialName) =>
      officialName?.contains('八达通') == true
      ? CardTypes.octopusTunion
      : CardTypes.chinaTunion;

  /// 上海交通卡（交通联合版）：卡型已由专用识别器以「辅助前缀 + 应用结构」
  /// 双重确认，这里只产出卡名 / 城市 / 发行方与稳定指纹。
  ///
  /// 指纹系统标识保持与既有档案一致，避免规则升级产生重复档案：
  /// - TU 侧可用：沿用 [CardParserIds.tunion] 指纹（卡号 + 发卡机构）；
  /// - 仅 CU 侧可用：回退 [CardParserIds.cityUnion] 指纹（0x15 序列号原始字节）。
  IdentifiedCard? _identifyShanghaiTransitUnion(
    ParsedCard card,
    CardIdentity? analysisIdentity,
  ) {
    final info = card.info;
    final aid = _selectedAid(card);
    // TU 钱包 / 电子现金 AID 前缀：A0000006320101（05 钱包 / 06 现金）。
    final tuSelected = aid.isEmpty || aid.startsWith('A0000006320101');
    final tuUsable =
        tuSelected && (info.displayCardNumber != null || info.issuerId != null);
    return tuUsable
        ? _identifyTUnion(card, analysisIdentity)
        : _identifyCityUnion(card);
  }
}

/// 识别输出：待归档的卡片档案快照。
class IdentifiedCard {
  /// 稳定的本地卡片指纹（构建规则见 [CardFingerprint]）。
  final String fingerprint;

  /// 识别结果（卡型 / 正式名称 / 发行方 / 城市 / 依据）。
  final CardArchiveIdentity identity;

  /// 卡号（完整，不脱敏）：交通联合为逻辑卡号（应用序列号去前导 0），
  /// 城市一卡通为 0x15 公共应用基本信息的应用序列号；未读到时为 null。
  final String? cardNumber;

  const IdentifiedCard({
    required this.fingerprint,
    required this.identity,
    this.cardNumber,
  });

  /// 展示名称：正式卡名优先，未识别时回退卡型通用名称（不猜测）。
  String get displayName =>
      identity.officialName ?? cardTypeLabel(identity.cardType);
}
