import '../reference_data/data/tunion_knowledge_base.dart';
import '../../protocols/transit/tunion/tunion_models.dart';
import 'tunion_analysis_models.dart';

/// 卡片识别器：多证据融合（发卡机构指纹为主证据，城市代码为辅证），
/// 输出置信度与完整证据链；宁可输出"未知"，不猜测。
class CardIdentifier {
  final KnowledgeBase knowledge;
  CardIdentifier(this.knowledge);

  CardIdentity identify(TUnionCardInfo info) {
    final issuerId = info.issuerId;
    final issuer = issuerId == null ? null : knowledge.issuers.lookup(issuerId);
    final code = info.cityCode;
    final city = code == null ? null : knowledge.cities.lookup(code);
    final issuerName = issuer?.cityName ?? issuer?.operatorName;
    final evidence = [
      if (issuerId != null)
        Evidence(
          source: 'issuerId',
          weight: issuer == null ? 0 : 0.55,
          detail: issuer == null
              ? '指纹库未收录 $issuerId（本地知识库尚未收录）'
              : '发卡机构指纹命中 $issuerId${issuerName == null ? '' : ' → $issuerName'}',
        ),
      if (code != null)
        Evidence(
          source: 'cityCode',
          weight: city == null ? 0 : 0.30,
          detail: city == null
              ? '城市代码 $code 未收录（本地知识库尚未收录）'
              : '城市代码 $code → ${city.name}',
        ),
    ];

    // 发卡机构优先。城市资料仅补全缺失字段，查无记录时不猜城市。
    return CardIdentity(
      cityCode: issuer?.cityCode ?? (city == null ? null : code),
      cityName: issuer?.cityName ?? city?.name,
      provinceName: city?.province,
      operatorName: issuer?.operatorName,
      cardFamily: issuer?.cardFamily,
      confidence: evidence.fold<double>(0, (sum, item) => sum + item.weight),
      evidence: evidence,
    );
  }
}
