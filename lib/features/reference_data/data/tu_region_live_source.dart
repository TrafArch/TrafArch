import '../domain/station_codes.dart';
import 'tu_station_repository.dart';

/// 把原始地区表直查包装成 [LiveStationSource]：
/// 替换旧的 TU 派生索引，供 `StationCodeTable` 的 0x1A / 0x1E 通道使用。
class TuRegionLiveSource
    implements LiveStationSource, TuBusKeySource, TuRailKeySource {
  TuRegionLiveSource(this.repository);

  final TuStationRepository repository;

  @override
  String get system => 'tu';

  @override
  String? get queryIssue => repository.queryIssue;

  @override
  StationCodeEntry? lookupEntry(String cityKey, String key) {
    final direct = repository.queryOverride(cityKey, key);
    final rows = repository.findByKey(cityKey, key);
    if (direct != null) {
      return direct.toEntry(
        original: rows.length == 1 ? rows.single.toEntry() : null,
      );
    }
    final entries = rows.map(repository.entryForRecord).toList();
    final identities = entries.map((r) => (r.line, r.station, r.kind)).toSet();
    return identities.length == 1 ? entries.first : null;
  }

  @override
  StationMatch matchTuBusKey({
    required String cityCode,
    required String key,
    String? sourceField,
  }) {
    final rows = repository.findByKey(cityCode, key);
    final direct = repository.queryOverride(cityCode, key);
    if (repository.queryIssue != null) return StationMatch.unavailable;
    if (direct != null) {
      final entry = direct.toEntry(
        original: rows.length == 1 ? rows.single.toEntry() : null,
      );
      if (StationCodeTable.isTuBusKeyEntry(entry, key, sourceField)) {
        return StationMatch(entry, StationMatchConfidence.exact);
      }
      return StationMatch.unmatched;
    }
    return StationMatch.fromCandidates(
      rows
          .map(repository.entryForRecord)
          .where(
            (entry) =>
                StationCodeTable.isTuBusKeyEntry(entry, key, sourceField),
          ),
    );
  }

  @override
  String? lookupLineNameDigits(String cityKey, String digits) =>
      repository.lookupLineName(cityKey, digits);

  @override
  Iterable<StationCodeEntry> railKeyEntries(String city, String key) {
    final rows = repository.findByKey(city, key);
    final direct = repository.queryOverride(city, key);
    if (direct == null) return _rail(rows);
    return [
      direct.toEntry(original: rows.length == 1 ? rows.single.toEntry() : null),
    ];
  }

  @override
  Iterable<String> railLineNames(String city, String digits) =>
      repository.railLineNames(city, digits);

  Iterable<StationCodeEntry> _rail(List<TuStationRecord> records) =>
      records.where(repository.allowsRailLookup).map(repository.entryForRecord);

  @override
  List<StationCodeEntry> fragLineStation(
    String cityKey,
    String lineNum,
    String stationNum,
  ) {
    final entries = <StationCodeEntry>[];
    for (final row in repository.fragLineStation(
      cityKey,
      lineNum,
      stationNum,
    )) {
      if (!repository.allowsRailLookup(row)) continue;
      final entry = repository.entryForRecord(row);
      // Normalization maps unrelated modes to "other" too. Check the original
      // role and city before allowing an unclassified compact-key candidate.
      if (!StationCodeTable.railKinds.contains(entry.kind)) {
        if (row.sourceRegionCode != null && row.sourceRegionCode != cityKey) {
          continue;
        }
        if (!StationCodeTable.railKinds.contains(row.transportType) &&
            !const {
              null,
              '',
              'other',
              'mixed',
            }.contains(row.rawTransportType)) {
          continue;
        }
      }
      entries.add(entry);
    }
    return entries;
  }

  @override
  List<StationCodeEntry> fragStation(String cityKey, String stationNum) =>
      _rail(repository.fragStation(cityKey, stationNum)).toList();

  @override
  List<StationCodeEntry> fragLine(String cityKey, String lineNum) =>
      _rail(repository.fragLine(cityKey, lineNum)).toList();

  @override
  Iterable<StationCodeEntry> lineNameEntryCandidates(String cityKey) =>
      _rail(repository.entriesOfRegion(cityKey));

  Future<List<StationCodeEntry>> searchEntries(
    String cityKey,
    String system,
    String query,
  ) async {
    if (system != 'tu') return const [];
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return const [];
    return [
      for (final record in repository.entriesOfRegion(cityKey))
        if ([record.lineName, record.stationName].whereType<String>().any(
              (v) => v.toLowerCase().contains(needle),
            ) ||
            record.sourceKey.toLowerCase().startsWith(needle))
          repository.entryForRecord(record),
    ];
  }
}
