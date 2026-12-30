import '../../protocols/transit/city_union/city_union_models.dart';
import '../reference_data/data/city_union_lookup_rules.dart';
import '../reference_data/data/tunion_knowledge_base.dart';
import '../reference_data/domain/reference_match.dart';
import '../reference_data/domain/station_codes.dart';

typedef LegacyCuTerminal = ({
  String? region,
  int? carrier,
  ReferenceMatch<StationCodeEntry> location,
});

/// Trip Reader L0.d.e checks the complete CU POS before the prefix rules.
/// A POS is not the line/station field of a TU process record.
LegacyCuTerminal resolveLegacyCuTerminal(
  KnowledgeBase knowledge,
  CjT331PublicInfo wallet,
  CityUnionWalletTransaction record,
  DateTime? time,
) {
  LegacyCuTerminal unresolved(ReferenceMatchStatus status, String issue) => (
    region: null,
    carrier: null,
    location: ReferenceMatch(status, const [], issue: issue),
  );
  final terminal = record.terminalHex;
  if (terminal == null ||
      !RegExp(r'^[0-9A-F]{12}$').hasMatch(terminal) ||
      RegExp(r'^(0+|F+)$').hasMatch(terminal)) {
    return unresolved(ReferenceMatchStatus.unknown, '终端编号无效');
  }
  final exact = knowledge.cuTerminals.exactTerminalRegion(terminal);
  if (exact.status == ReferenceMatchStatus.ambiguous) {
    return unresolved(exact.status, '完整终端编号对应多个受理地区');
  }
  final prefix = CityUnionLookupRules.identifyTerminal(terminal);
  // L0.a0.l resolves a full CU terminal through an explicit conversion
  // dictionary before consulting the destination city's rail table.
  if (wallet.cityCode case final String city
      when exact.status == ReferenceMatchStatus.unknown &&
          record.sfi == CityUnionFileIds.walletLocalConsumption) {
    final mapped = _mappedRail(knowledge, city, terminal, time);
    if (mapped != null) return mapped;
  }
  final head = terminal.substring(0, 4);
  // A matching local prefix permits a scoped lookup. It cannot supply a
  // place or a mode by itself. Foreign POS numbers need their own evidence.
  final local = record.sfi == CityUnionFileIds.walletLocalConsumption;
  final region =
      exact.value ?? prefix?.regionCode ?? (local ? wallet.cityCode : null);
  if (region == null || !RegExp(r'^\d{4}$').hasMatch(region)) {
    return unresolved(ReferenceMatchStatus.unknown, '缺少已核实的交易地区分类');
  }
  final knownRegion =
      exact.value != null ||
      prefix?.regionCode == region ||
      (head == region && knowledge.cuCities?.lookup(region) != null);
  // L0/d.1.smali 11575–11609: a CU 06 purchase with an established
  // accepting region can be a bus fallback. 09 alone never proves rail.
  final carrier = prefix?.regionCode == region ? prefix?.carrier : null;
  final fallback =
      carrier ?? (knownRegion && record.transactionType == 0x06 ? 1 : null);
  final match = knowledge.cuTerminals.resolve(
    terminal,
    CuLookupContext(
      regionCode: region,
      decodedCarrierType: fallback,
      transactionTime: time,
      busLookupEnabled: true,
      useLocalWalletRules: region == wallet.cityCode,
    ),
  );
  final location = match.value != null
      ? match
      : ReferenceMatch<StationCodeEntry>(
          match.status,
          match.candidates,
          issue: switch (match.status) {
            ReferenceMatchStatus.unknown => '已加载的 CU 资料未匹配到该终端的线路或站点',
            ReferenceMatchStatus.unavailable => 'CU 终端资料未加载或暂时不可用',
            ReferenceMatchStatus.ambiguous => '终端对应的交通方式、线路或站点存在冲突',
            ReferenceMatchStatus.matched => null,
          },
        );
  final kind = location.value?.kind;
  final resolved = switch (kind) {
    'metro' => 2,
    'bus' => 1,
    'brt' => 13,
    'custom_bus' => 11,
    'rail' || 'intercity_rail' => 4,
    'tram' => 7,
    'maglev' => 5,
    'ferry' => 3,
    null => fallback,
    _ => null,
  };
  return (
    region: knownRegion || location.value != null ? region : null,
    carrier: location.status == ReferenceMatchStatus.ambiguous
        ? null
        : resolved,
    location: location,
  );
}

LegacyCuTerminal? _mappedRail(
  KnowledgeBase knowledge,
  String region,
  String terminal,
  DateTime? time,
) {
  final mapping = knowledge.cuRepository?.mappedRailKey(region, terminal);
  if (mapping == null) return null;
  final target = mapping.value;
  if (target == null) {
    if (mapping.status == ReferenceMatchStatus.unknown &&
        mapping.issue == null) {
      return null;
    }
    return (
      region: null,
      carrier: null,
      location: ReferenceMatch(
        mapping.status,
        const [],
        issue: mapping.issue ?? '终端对应多个轨道站码',
      ),
    );
  }
  final rail = knowledge.tuLookup?.resolveRailKey(
    city: target.city,
    key: target.key,
    time: time,
  );
  final station = rail?.entry;
  final status = switch (rail?.confidence) {
    StationMatchConfidence.exact when station?.sourceKey == target.key =>
      ReferenceMatchStatus.matched,
    StationMatchConfidence.ambiguous => ReferenceMatchStatus.ambiguous,
    StationMatchConfidence.unavailable ||
    null => ReferenceMatchStatus.unavailable,
    _ => ReferenceMatchStatus.unknown,
  };
  final location = ReferenceMatch<StationCodeEntry>(
    status,
    [
      if (status == ReferenceMatchStatus.matched && station != null)
        StationCodeEntry(
          code: terminal,
          system: 'cu',
          kind: 'metro',
          type: '地铁',
          line: station.line,
          station: station.station,
          lineKey: station.lineKey,
          lineCode: station.lineCode,
          stationCode: station.stationCode,
          datasetFile: 'cu:$region:${target.field} → tu:${target.city}',
          sourceKey: target.key,
          sourceField: station.sourceField,
          rawValueJson: station.rawValueJson,
        ),
    ],
    issue: status == ReferenceMatchStatus.matched ? null : '已映射轨道站码，目标站名未能唯一确认',
  );
  return (
    region: region,
    carrier: location.value == null ? null : 2,
    location: location,
  );
}
