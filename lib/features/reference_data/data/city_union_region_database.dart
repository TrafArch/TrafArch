import 'package:flutter/services.dart' show AssetBundle;
import 'package:sqlite3/sqlite3.dart';

import '../domain/reference_match.dart';
import 'reference_package.dart';
import '../domain/region_db_store.dart';
import '../domain/station_codes.dart';
import 'city_union_lookup_rules.dart';

class CuRegionRow {
  const CuRegionRow({required this.regionCode, required this.regionName});
  final String regionCode;
  final String regionName;
}

class CuTerminalRule {
  const CuTerminalRule({
    required this.regionCode,
    required this.matchKey,
    required this.isPrefix,
    required this.requiredTxnType,
    required this.priority,
    required this.entry,
  });
  final String regionCode;
  final String matchKey;
  final bool isPrefix;
  final int requiredTxnType;
  final int priority;
  final StationCodeEntry entry;
}

class CityUnionTerminalMatcher {
  const CityUnionTerminalMatcher(List<CuTerminalRule> rules)
    : _rules = rules,
      _live = null;
  const CityUnionTerminalMatcher.live(CityUnionRegionKnowledgeDb source)
    : _rules = null,
      _live = source;
  const CityUnionTerminalMatcher._unavailable() : _rules = null, _live = null;

  /// No installed source. An explicitly supplied empty list still represents
  /// a completed lookup with no matching terminal.
  static const empty = CityUnionTerminalMatcher._unavailable();
  final List<CuTerminalRule>? _rules;
  final CityUnionRegionKnowledgeDb? _live;
  int get length => _live?.terminalRuleCount ?? _rules?.length ?? 0;

  /// An exact six-byte terminal may identify its own region without a
  /// carrier prefix. Never discover a region from a partial key, a guarded
  /// rule or the order in which rows happened to be published.
  ReferenceMatch<String> exactTerminalRegion(String key) {
    if (!RegExp(r'^[0-9A-F]{12}$').hasMatch(key)) {
      return ReferenceMatch(ReferenceMatchStatus.unknown, const []);
    }
    final live = _live;
    if (live == null && _rules == null) {
      return ReferenceMatch(ReferenceMatchStatus.unavailable, const []);
    }
    try {
      final regions = <String>{
        if (live != null)
          ...live.exactTerminalRegions(key)
        else
          for (final rule in _rules!)
            if (!rule.isPrefix &&
                rule.matchKey == key &&
                rule.requiredTxnType == -1)
              rule.regionCode,
      };
      return ReferenceMatch(
        regions.isEmpty
            ? ReferenceMatchStatus.unknown
            : regions.length == 1
            ? ReferenceMatchStatus.matched
            : ReferenceMatchStatus.ambiguous,
        regions,
      );
    } catch (error) {
      return ReferenceMatch(
        ReferenceMatchStatus.unavailable,
        const [],
        issue: '$error',
      );
    }
  }

  ReferenceMatch<StationCodeEntry> resolve(
    String? terminal,
    CuLookupContext context,
  ) {
    final live = _live;
    if (live != null) return live.resolveTerminal(terminal, context);
    final key = (terminal ?? '').replaceAll(' ', '').toUpperCase();
    if (key.isEmpty || context.regionCode.isEmpty) {
      return ReferenceMatch(ReferenceMatchStatus.unknown, const []);
    }
    final rules = _rules;
    if (rules == null) {
      return ReferenceMatch(ReferenceMatchStatus.unavailable, const []);
    }
    final ranked = <(int, StationCodeEntry)>[];
    for (final rule in rules) {
      if (rule.regionCode != context.regionCode ||
          (rule.requiredTxnType != -1 &&
              rule.requiredTxnType != context.decodedCarrierType)) {
        continue;
      }
      final exact = key == rule.matchKey;
      if (!exact &&
          !(rule.isPrefix &&
              rule.matchKey.length >= context.minimumTerminalPrefix &&
              key.startsWith(rule.matchKey))) {
        continue;
      }
      ranked.add((
        _rank(exact, rule.matchKey.length, rule.requiredTxnType, rule.priority),
        rule.entry,
      ));
    }
    return _choose(ranked);
  }

  StationCodeEntry? match(
    String? terminal, {
    String? cityCode,
    int? decodedCarrierType,
    DateTime? transactionTime,
  }) => resolve(
    terminal,
    CuLookupContext(
      regionCode: cityCode ?? '',
      decodedCarrierType: decodedCarrierType,
      transactionTime: transactionTime,
      busLookupEnabled: true,
    ),
  ).value;

  static int _rank(bool exact, int length, int type, int priority) =>
      ((exact ? 1 : 0) << 24) +
      (length << 16) +
      ((type == -1 ? 0 : 1) << 8) +
      priority.clamp(0, 255);

  static ReferenceMatch<StationCodeEntry> _choose(
    List<(int, StationCodeEntry)> ranked,
  ) {
    if (ranked.isEmpty) {
      return ReferenceMatch(ReferenceMatchStatus.unknown, const []);
    }
    ranked.sort((a, b) => b.$1.compareTo(a.$1));
    final entries = ranked
        .where((r) => r.$1 == ranked.first.$1)
        .map((r) => r.$2)
        .toList();
    return _resolveEqualPriority(entries);
  }

  static ReferenceMatch<StationCodeEntry> _resolveEqualPriority(
    List<StationCodeEntry> entries,
  ) {
    if (entries.isEmpty) {
      return ReferenceMatch(ReferenceMatchStatus.unknown, const []);
    }
    final identities = entries
        .map((e) => (e.kind, e.lineCode, e.stationCode, e.line, e.station))
        .toSet();
    return ReferenceMatch(
      identities.length == 1
          ? ReferenceMatchStatus.matched
          : ReferenceMatchStatus.ambiguous,
      entries,
    );
  }
}

class CityUnionRegionDatabaseContent {
  const CityUnionRegionDatabaseContent({
    required this.cities,
    this.live,
    this.terminalMatcher = CityUnionTerminalMatcher.empty,
  });
  final List<CuRegionRow> cities;
  final CityUnionRegionKnowledgeDb? live;
  final CityUnionTerminalMatcher terminalMatcher;
}

typedef CuMappedRailKey = ({String city, String key, String field});

class CityUnionRegionDatabase {
  static Future<CityUnionRegionDatabaseContent> load({
    AssetBundle? bundle,
  }) async {
    final package = await ReferencePackage.open('CU', bundle: bundle);
    try {
      final live = CityUnionRegionKnowledgeDb(package);
      final cities = <String, String>{};
      for (final row in package.db.select(
        'SELECT region_code,region_name FROM region_codes',
      )) {
        cities[row['region_code'] as String] = row['region_name'] as String;
      }
      for (final row in package.db.select(
        'SELECT region_code,region_name FROM regions',
      )) {
        cities[row['region_code'] as String] = row['region_name'] as String;
      }
      return CityUnionRegionDatabaseContent(
        cities: [
          for (final e in cities.entries)
            CuRegionRow(regionCode: e.key, regionName: e.value),
        ],
        live: live,
        terminalMatcher: CityUnionTerminalMatcher.live(live),
      );
    } catch (_) {
      package.close();
      rethrow;
    }
  }
}

/// Direct queries against the complete independent CU package. No derived
/// runtime schema, terminal tails or internal station IDs are used as card keys.
class CityUnionRegionKnowledgeDb {
  CityUnionRegionKnowledgeDb(this.package);
  final ReferencePackage package;
  Database get db => package.db;
  int get terminalRuleCount => package.counts['terminal_index'] ?? 0;

  Iterable<String> exactTerminalRegions(String terminal) => db
      .select(
        "SELECT DISTINCT region_code FROM terminal_index WHERE match_mode='exact' "
        'AND match_key=? AND required_transaction_type=-1',
        [terminal],
      )
      .map((row) => row['region_code'] as String);

  late final bool _hasTerminalMappings =
      db
          .select(
            "SELECT name FROM sqlite_master WHERE type IN ('table','view') "
            "AND name IN ('cu_terminal_rules','cu_terminal_mappings')",
          )
          .length ==
      2;

  /// The package supplies both the terminal dictionary and its target
  /// namespace. A CU code and a TU city with similar names are insufficient.
  ReferenceMatch<CuMappedRailKey> mappedRailKey(
    String region,
    String terminal,
  ) {
    try {
      if (!_hasTerminalMappings) {
        return ReferenceMatch(ReferenceMatchStatus.unknown, const []);
      }
      final rows = db.select(
        'SELECT r.tu_lookup_prefix, r.field_id, r.lookup_priority, m.text_0 '
        'FROM cu_terminal_rules r JOIN cu_terminal_mappings m ON m.field_id=r.field_id '
        'WHERE r.cu_region_code=? AND m.key_text=? AND m.effective=1 '
        'ORDER BY r.lookup_priority',
        [region, terminal],
      );
      if (rows.isEmpty) {
        return ReferenceMatch(ReferenceMatchStatus.unknown, const []);
      }
      final keys = <CuMappedRailKey>{};
      for (final row in rows) {
        if (row['lookup_priority'] != rows.first['lookup_priority']) break;
        final city = row['tu_lookup_prefix'] as String;
        final suffix = row['text_0'] as String?;
        if (!RegExp(r'^\d{4}$').hasMatch(city) ||
            suffix == null ||
            !RegExp(r'^(?:[0-9a-fA-F]{4}|[0-9a-fA-F]{8})$').hasMatch(suffix)) {
          return ReferenceMatch(
            ReferenceMatchStatus.unknown,
            const [],
            issue: '终端映射未提供完整轨道站码',
          );
        }
        keys.add((
          city: city,
          key: city + suffix.toUpperCase(),
          field: row['field_id'] as String,
        ));
      }
      return ReferenceMatch(
        keys.map((k) => k.key).toSet().length == 1
            ? ReferenceMatchStatus.matched
            : ReferenceMatchStatus.ambiguous,
        keys,
      );
    } catch (error) {
      return ReferenceMatch(
        ReferenceMatchStatus.unavailable,
        const [],
        issue: '$error',
      );
    }
  }

  ReferenceMatch<StationCodeEntry> resolveTerminal(
    String? terminal,
    CuLookupContext context,
  ) {
    final key = (terminal ?? '').replaceAll(' ', '').toUpperCase();
    if (context.regionCode.isEmpty || key.isEmpty) {
      return ReferenceMatch(
        ReferenceMatchStatus.unknown,
        const [],
        issue: '缺少地区或原始终端码',
      );
    }
    try {
      final rows = db.select(
        'SELECT * FROM station_lookup WHERE region_code=? '
        'AND (required_transaction_type=-1 OR required_transaction_type=?) '
        "AND ((match_mode='exact' AND match_key=?) OR "
        "(match_mode='prefix' AND length(match_key)>=? AND substr(?,1,length(match_key))=match_key))",
        [
          context.regionCode,
          context.decodedCarrierType,
          key,
          context.minimumTerminalPrefix,
          key,
        ],
      );
      final ranked = <(int, StationCodeEntry)>[
        for (final r in rows)
          (
            CityUnionTerminalMatcher._rank(
              r['match_mode'] == 'exact',
              '${r['match_key']}'.length,
              r['required_transaction_type'] as int,
              r['priority'] as int,
            ),
            _entry(r, context),
          ),
      ];
      final station = CityUnionTerminalMatcher._choose(ranked);
      // Ambiguous station evidence must not silently become a bus route.
      if (station.status == ReferenceMatchStatus.ambiguous) return station;
      final prefix = lookupPrefix(regionCode: context.regionCode, key: key);
      if (prefix.status == ReferenceMatchStatus.unavailable) {
        return ReferenceMatch(
          ReferenceMatchStatus.unavailable,
          const [],
          issue: prefix.issue,
        );
      }
      // All candidates have the same longest matching key. Compare its
      // specificity before deciding whether a prefix conflict is relevant.
      final prefixRow = prefix.candidates.firstOrNull;
      // Exact CU-to-station mappings are already resolved above. In the CU
      // prefix dictionary, a more specific placeholder can suppress a broader
      // station/line; a less specific operator must not replace a station.
      final usePrefix =
          prefixRow != null &&
          (station.value == null ||
              (rows.any(
                    (row) =>
                        row['match_mode'] == 'prefix' &&
                        row['match_key'] == station.value!.code,
                  ) &&
                  (prefixRow['match_key'] as String).length >
                      station.value!.code.length));
      if (usePrefix && prefix.status == ReferenceMatchStatus.ambiguous) {
        return ReferenceMatch(ReferenceMatchStatus.ambiguous, [
          for (final candidate in prefix.candidates)
            ?_prefixEntry(candidate, context),
        ]);
      }
      final entry = usePrefix
          ? _prefixEntry(prefixRow, context)
          : station.value;
      if (entry != null &&
          (entry.station?.isNotEmpty == true ||
              (context.useLocalWalletRules &&
                  entry.kind != null &&
                  entry.kind != 'bus'))) {
        return ReferenceMatch(ReferenceMatchStatus.matched, [entry]);
      }
      // The original Shenzhen fallback requires a missing station, including
      // a readable operator/line-only prefix, and every explicit bus condition.
      final bus = _historicalBus(key, context, prefix: entry);
      if (bus.status != ReferenceMatchStatus.unknown) return bus;
      return entry == null
          ? ReferenceMatch(ReferenceMatchStatus.unknown, const [])
          : ReferenceMatch(ReferenceMatchStatus.matched, [entry]);
    } catch (e) {
      return ReferenceMatch(
        ReferenceMatchStatus.unavailable,
        const [],
        issue: '$e',
      );
    }
  }

  ReferenceMatch<StationCodeEntry> _historicalBus(
    String key,
    CuLookupContext context, {
    StationCodeEntry? prefix,
  }) {
    final time = context.transactionTime;
    if (context.decodedCarrierType != 1 ||
        !context.busLookupEnabled ||
        time == null ||
        key.length < 8 ||
        (context.useLocalWalletRules && !key.startsWith(context.regionCode)) ||
        (!context.useLocalWalletRules &&
            (context.regionCode != '5180' ||
                time.millisecondsSinceEpoch >= 1735675200000))) {
      return ReferenceMatch(ReferenceMatchStatus.unknown, const []);
    }
    final rows = db.select(
      'SELECT * FROM bus_routes WHERE region_code=? AND terminal_suffix=? '
      'AND required_transaction_type=? AND valid_before_unix_ms>? '
      'AND requires_station_missing=1 AND requires_bus_lookup_enabled=1 '
      "AND trim(route_number) <> ''",
      [
        context.regionCode,
        key.substring(key.length - 8),
        context.decodedCarrierType,
        time.millisecondsSinceEpoch,
      ],
    );
    final entries = [
      for (final r in rows)
        StationCodeEntry(
          code: key,
          type: '公交',
          line: prefix?.line?.isNotEmpty == true
              ? '${prefix!.line} · ${r['route_number']}'
              : '${r['route_number']}',
          system: 'cu',
          kind: 'bus',
          datasetFile: 'cu:${context.regionCode}:bus_routes',
          sourceKey: '${r['terminal_suffix']}',
          sourceField: '${r['source_field']}',
          rawValueJson: '${r['value_json']}',
          // route_number is a display route identifier, not an invented encoded line code.
        ),
    ];
    // Every row passed the same terminal, carrier and validity constraints.
    // Database row order cannot disambiguate overlapping route names.
    return CityUnionTerminalMatcher._resolveEqualPriority(entries);
  }

  ReferenceMatch<Map<String, Object?>> lookupRoute({
    required String regionCode,
    required String lineCode,
  }) => _dictionary(
    'SELECT * FROM routes WHERE region_code=? AND (line_code=? OR line_key=?)',
    [regionCode, lineCode, lineCode],
    (row) => row['line_name'],
  );

  ReferenceMatch<Map<String, Object?>> lookupPrefix({
    required String regionCode,
    required String key,
  }) {
    // Prefix records intentionally include operator/line/placeholder entries.
    // Return the original record_kind and raw fields, never re-label all as stations.
    return _dictionary(
      'WITH matches AS (SELECT * FROM cu_prefix_dictionary WHERE region_code=? '
      'AND length(match_key)>=5 AND substr(?,1,length(match_key))=match_key) '
      'SELECT * FROM matches WHERE length(match_key)='
      '(SELECT MAX(length(match_key)) FROM matches)',
      [regionCode, key.replaceAll(' ', '').toUpperCase()],
      (row) => (
        row['record_kind'],
        row['system_name'],
        row['line_name'],
        row['station_name'],
      ),
    );
  }

  ReferenceMatch<Map<String, Object?>> _dictionary(
    String sql,
    List<Object?> args,
    Object? Function(Map<String, Object?> row) identity,
  ) {
    if (args.any((v) => v == null || v == '')) {
      return ReferenceMatch(ReferenceMatchStatus.unknown, const []);
    }
    try {
      final rows = [
        for (final r in db.select(sql, args))
          Map<String, Object?>.unmodifiable(r),
      ];
      final values = rows.map(identity).toSet();
      return ReferenceMatch(
        rows.isEmpty
            ? ReferenceMatchStatus.unknown
            : values.length == 1
            ? ReferenceMatchStatus.matched
            : ReferenceMatchStatus.ambiguous,
        rows,
      );
    } catch (e) {
      return ReferenceMatch(
        ReferenceMatchStatus.unavailable,
        const [],
        issue: '$e',
      );
    }
  }

  StationCodeEntry _entry(Row r, CuLookupContext context) {
    final sourceKey = '${r['source_key']}';
    final required = r['required_transaction_type'] as int;
    final carrier = required == -1
        ? CityUnionLookupRules.carrierForKey(sourceKey)
        : required;
    final presentation = CityUnionLookupRules.presentation(carrier);
    final labels = CityUnionLookupRules.labelsAt(
      sourceKey,
      context.transactionTime,
      r['line_name'] as String?,
      r['station_name'] as String?,
    );
    var line = labels.$1;
    if (context.useLocalWalletRules && (line ?? '').trim().isEmpty) {
      for (final key in [r['line_key'], r['line_code']]) {
        if (key is! String || key.isEmpty) continue;
        final route = lookupRoute(
          regionCode: context.regionCode,
          lineCode: key,
        );
        if (route.status == ReferenceMatchStatus.unknown) continue;
        line = route.value?['line_name'] as String?;
        break;
      }
    }
    return StationCodeEntry(
      code: '${r['match_key']}',
      system: 'cu',
      kind: presentation?.$1 ?? r['transport_type'] as String?,
      type:
          presentation?.$2 ??
          switch (r['transport_type']) {
            'metro' => '地铁',
            'bus' => '公交',
            'brt' => 'BRT',
            'intercity_rail' => '铁路',
            _ => null,
          },
      line: line,
      station: labels.$2,
      lineCode: r['line_code'] as String?,
      stationCode: r['station_code'] as String?,
      lineKey: r['line_key'] as String?,
      sourceField: r['source_field'] as String?,
      sourceKey: r['source_key'] as String?,
      rawValueJson: r['raw_value_json'] as String?,
      datasetFile: 'cu:${r['region_code']}:station_lookup',
    );
  }

  StationCodeEntry? _prefixEntry(
    Map<String, Object?> row,
    CuLookupContext context,
  ) {
    final system = row['system_name'] as String;
    final line = row['line_name'] as String;
    final station = row['station_name'] as String;
    // Empty triples are intentional stopping rules, not invented locations.
    if (system.isEmpty && line.isEmpty && station.isEmpty) return null;
    final key = row['match_key'] as String;
    final labels = CityUnionLookupRules.labelsAt(
      key,
      context.transactionTime,
      line.isEmpty ? null : line,
      station.isEmpty ? null : station,
    );
    final carrier = CityUnionLookupRules.carrierForKey(key);
    final presentation = CityUnionLookupRules.presentation(carrier);
    final route = lookupRoute(
      regionCode: context.regionCode,
      lineCode: key,
    ).value;
    return StationCodeEntry(
      code: key,
      system: 'cu',
      kind: presentation?.$1,
      type: presentation?.$2,
      line: [
        if (system.isNotEmpty) system,
        if (labels.$1?.isNotEmpty == true) labels.$1!,
      ].join(' · '),
      station: labels.$2,
      lineKey: route?['line_key'] as String?,
      lineCode: route?['line_code'] as String?,
      sourceKey: key,
      sourceField: row['source_field'] as String?,
      rawValueJson: row['value_json'] as String?,
      datasetFile: 'cu:${context.regionCode}:cu_prefix_dictionary',
    );
  }

  List<RegionOverview> queryOverviews() => [
    for (final r in db.select(
      'SELECT r.region_code,r.region_name,COUNT(s.station_id) AS entries,'
      "COUNT(DISTINCT COALESCE(NULLIF(s.line_name,''),'未标注线路')) AS lines "
      'FROM regions r LEFT JOIN stations s ON s.region_code=r.region_code '
      'GROUP BY r.region_code,r.region_name ORDER BY r.region_code',
    ))
      RegionOverview(
        code: '${r['region_code']}',
        lineCount: r['lines'] as int,
        stationCount: r['entries'] as int,
      ),
  ];

  void close() => package.close();
}
