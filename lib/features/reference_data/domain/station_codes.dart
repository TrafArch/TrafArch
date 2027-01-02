/// 一条线路及其站点集合（知识库页线路行）。
class RegionLineCoverage {
  final String line;
  final List<String> stations;

  const RegionLineCoverage(this.line, this.stations);
}

/// A reference entry preserves its raw identifiers separately from display names.
/// TU and CU use separate query paths and city namespaces. User edits alter the
/// presentation only; original keys, line codes and raw values remain available.
class StationCodeEntry {
  /// 编码原文（codes 的键，如 "0231"）。
  final String code;

  /// 类型（如 "地铁" / "BRT" / "公交"）。
  final String? type;

  /// 线路名（如 "2号线"）。
  final String? line;

  /// 站点名（如 "苏洋"）。
  final String? station;

  /// 卡片体系：tu（交通联合）/ cu（城建）/ yct（一卡通）。
  final String? system;

  /// 数据类别：metro / brt / bus / bike 等。
  final String? kind;

  /// 来源数据集文件（相对路径，溯源用）。
  final String? datasetFile;

  /// 交通联合站点：源自 source_key 的「线路号片段」——12 位编码取 5-8
  /// 位、10 位编码取 5-6 位、8 位编码取 5-6 位。非 TU 数据集或未切出
  /// 片段时为 null。
  final String? lineCode;

  /// 交通联合站点：源自 source_key 的「站点号片段」——12 位编码取 9-12
  /// 位、10 位编码取 7-10 位、8 位编码取 7-8 位。非 TU 数据集或未切出
  /// 片段时为 null。
  final String? stationCode;

  final String? sourceField;
  final String? sourceKey;
  final String? rawValueJson;
  final String? lineKey;
  final bool userOverride;
  final String? overrideUpdatedAt;

  const StationCodeEntry({
    required this.code,
    this.type,
    this.line,
    this.station,
    this.system,
    this.kind,
    this.datasetFile,
    this.lineCode,
    this.stationCode,
    this.sourceField,
    this.sourceKey,
    this.rawValueJson,
    this.lineKey,
    this.userOverride = false,
    this.overrideUpdatedAt,
  });

  StationMatchEvidence get evidence => StationMatchEvidence(
    sourceField: sourceField ?? '',
    sourceKey: sourceKey ?? code,
    rawValueJson: rawValueJson,
  );

  /// 展示标签（如 "地铁 · 2号线 · 苏洋"）；各字段全空时返回 null。
  String? get displayLabel {
    final parts = <String>[
      if (type != null && type!.isNotEmpty) type!,
      if (line != null && line!.isNotEmpty) line!,
      if (station != null && station!.isNotEmpty) station!,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

/// 运行期点查数据源契约：[StationCodeTable] 的 live 模式经此接口委派到持久化
/// 库。接口不依赖 SQLite，参考数据适配器负责实现查询与资源生命周期。
abstract class LiveStationSource {
  /// 所属体系：tu（交通联合）/ cu（城市一卡通）。
  String get system;
  String? get queryIssue => null;

  StationCodeEntry? lookupEntry(String cityKey, String key);
  String? lookupLineNameDigits(String cityKey, String digits);
  List<StationCodeEntry> fragLineStation(
    String cityKey,
    String lineNum,
    String stationNum,
  );
  List<StationCodeEntry> fragStation(String cityKey, String stationNum);
  List<StationCodeEntry> fragLine(String cityKey, String lineNum);
  Iterable<StationCodeEntry> lineNameEntryCandidates(String cityKey);
}

/// Point lookup preserving all candidates in the existing TU bus tables.
abstract interface class TuBusKeySource {
  StationMatch matchTuBusKey({
    required String cityCode,
    required String key,
    String? sourceField,
  });
}

/// A single-entry lookup loses same-key conflicts and transport types.
abstract interface class TuRailKeySource {
  Iterable<StationCodeEntry> railKeyEntries(String city, String key);
  Iterable<String> railLineNames(String city, String digits);
}

/// 站点和线路代码数据集。
class StationDataset {
  /// 数据集相对路径（如 Fujian/Fuzhou/metro-tu.csv，溯源用）。
  final String file;

  /// 交通联合城市代码；prefix 模式数据集为 null（不参与查询）。
  final String? cityCode;

  /// 卡片体系：tu（交通联合）/ cu（城建）/ yct（一卡通）。
  final String system;

  /// 数据类别：metro / brt / bus / mixed 等。
  final String kind;

  /// 编码 → 条目。
  final Map<String, StationCodeEntry> codes;

  const StationDataset({
    required this.file,
    this.cityCode,
    this.system = 'tu',
    this.kind = 'mixed',
    this.codes = const {},
  });
}

/// 站点/线路代码表：按 (城市代码, 编码) 精确查询线路/站点名称。
/// 未收录的编码返回 null（不做模糊或跨城匹配，保持未知）。
class StationCodeTable {
  bool get _queryFailed =>
      _liveSources.any((source) => source.queryIssue != null);
  StationMatch get _miss =>
      _queryFailed ? StationMatch.unavailable : StationMatch.unmatched;

  /// "规范化城市代码|编码" → 条目。
  final Map<String, StationCodeEntry> _entries;
  final Map<String, List<StationCodeEntry>> _tuByFullKey;

  /// "规范化城市代码|线路号数字" → 线路名（line_name）。
  final Map<String, String> _lineNames;
  final Map<String, Set<String>> _railLineNames;

  /// "city|lineNum|stationNum" → TU source_field 片段候选（1E / 1A 线路+站点组合）。
  final Map<String, List<StationCodeEntry>> _tuByLineStation;

  /// "city|stationNum" → TU source_field 站点片段候选（1A 站点单独匹配）。
  final Map<String, List<StationCodeEntry>> _tuByStation;

  /// "city|lineNum" → TU source_field 线路片段候选（1A 线路单独匹配）。
  final Map<String, List<StationCodeEntry>> _tuByLine;

  /// 持久化知识库点查源列表（内存索引未命中时按顺序回落到持久化库）。
  final List<LiveStationSource> _liveSources;

  const StationCodeTable._(
    this._entries,
    this._tuByFullKey,
    this._lineNames,
    this._railLineNames,
    this._tuByLineStation,
    this._tuByStation,
    this._tuByLine,
    this._liveSources,
  );

  /// 空表（无站点数据时的降级值）。
  static const empty = StationCodeTable._({}, {}, {}, {}, {}, {}, {}, []);

  /// 首个 live 源（兼容旧字段语义）。
  LiveStationSource? get live =>
      _liveSources.isEmpty ? null : _liveSources.first;

  /// 以一组 live 点查源包装（替换原有 live 源）。
  StationCodeTable withLiveSources(Iterable<LiveStationSource> sources) {
    final next = <LiveStationSource>[];
    for (final s in sources) {
      if (s.system != 'tu' || next.any((e) => identical(e, s))) continue;
      next.add(s);
    }
    if (next.length == _liveSources.length &&
        next.indexed.every((p) => identical(p.$2, _liveSources[p.$1]))) {
      return this;
    }
    return StationCodeTable._(
      _entries,
      _tuByFullKey,
      _lineNames,
      _railLineNames,
      _tuByLineStation,
      _tuByStation,
      _tuByLine,
      List<LiveStationSource>.unmodifiable(next),
    );
  }

  /// 以单个 live 点查源包装（兼容旧调用）。
  StationCodeTable withLive(LiveStationSource? source) =>
      withLiveSources([?source]);

  LiveStationSource? get _tuSource {
    for (final source in _liveSources) {
      if (source.system == 'tu') return source;
    }
    return null;
  }

  /// 由数据集列表构建查询表：跳过无城市键的数据集。
  /// 同城市同编码冲突时保留类别优先级更高的条目
  /// （地铁 > BRT > 公交 > 自行车 > 其它）。
  factory StationCodeTable.fromDatasets(Iterable<StationDataset> datasets) {
    final entries = <String, StationCodeEntry>{};
    final byFullKey = <String, List<StationCodeEntry>>{};
    final lineNames = <String, String>{};
    final railLineNames = <String, Set<String>>{};
    final byLineStation = <String, List<StationCodeEntry>>{};
    final byStation = <String, List<StationCodeEntry>>{};
    final byLine = <String, List<StationCodeEntry>>{};
    for (final dataset in datasets) {
      if (dataset.system != 'tu') continue;
      final cityCode = dataset.cityCode;
      if (cityCode == null || cityCode.isEmpty) continue;
      final cityKey = _normalizeCity(cityCode);
      dataset.codes.forEach((code, source) {
        // Dataset metadata applies when a row does not override it.
        final entry = StationCodeEntry(
          code: source.code,
          type: source.type,
          line: source.line,
          station: source.station,
          system: source.system ?? dataset.system,
          kind: source.kind ?? dataset.kind,
          datasetFile: source.datasetFile ?? dataset.file,
          lineCode: source.lineCode,
          stationCode: source.stationCode,
          sourceField: source.sourceField,
          sourceKey: source.sourceKey,
          rawValueJson: source.rawValueJson,
          lineKey: source.lineKey,
          userOverride: source.userOverride,
          overrideUpdatedAt: source.overrideUpdatedAt,
        );
        final indexKey = '$cityKey|$code';
        (byFullKey[indexKey] ??= []).add(entry);
        final existing = entries[indexKey];
        if (existing == null ||
            kindPriority(entry.kind) < kindPriority(existing.kind)) {
          entries[indexKey] = entry;
        }
        // 线路号索引：从 line_name 提取数字（"1号线"/"S1线" → "1"），
        // 与卡片上报线路号对齐；同键保留首个（不覆盖）。
        final lineDigits = lineNameDigitsOf(entry.line);
        if (lineDigits != null) {
          lineNames.putIfAbsent('$cityKey|$lineDigits', () => entry.line!);
          if (isRailFallback(entry)) {
            (railLineNames['$cityKey|$lineDigits'] ??= {}).add(entry.line!);
          }
        }
        // TU source_field 十六进制片段索引（1E / 1A 匹配主通道）：
        // 卡片线路 / 站点为 1~2 字节有效值，而库片段可能是 2 位（8 / 10 位
        // 码）或 4 位（12 位码 / 北京 10 位码，含补零）。按「完整值 / 前两位
        // / 后两位」多口径登记十六进制文本键；进制转译只在查询侧分轮进行，
        // 避免把 0x1B 的十进制 27 与库中真实站码 0x27 混为一谈。
        if (entry.system == 'tu') {
          final (lineCode, stationCode) = _tuSegmentsOf(entry);
          if (lineCode != null && stationCode != null) {
            final stationKeys = _tuFragmentKeys(stationCode);
            for (final lineKey in _tuFragmentKeys(lineCode)) {
              (byLine['$cityKey|$lineKey'] ??= []).add(entry);
              for (final stationKey in stationKeys) {
                (byLineStation['$cityKey|$lineKey|$stationKey'] ??= []).add(
                  entry,
                );
              }
            }
            for (final stationKey in stationKeys) {
              (byStation['$cityKey|$stationKey'] ??= []).add(entry);
            }
          }
        }
      });
    }
    return StationCodeTable._(
      entries,
      byFullKey,
      lineNames,
      railLineNames,
      byLineStation,
      byStation,
      byLine,
      const [],
    );
  }

  /// 类别优先级（数值越小越优先）：地铁 > BRT > 公交 > 自行车 > 其它。
  static int kindPriority(String? kind) => switch (kind) {
    'metro' => 0,
    'brt' => 1,
    'bus' => 2,
    'bike' => 3,
    _ => 4,
  };

  static String _normalizeCity(String cityCode) =>
      cityCode.replaceAll(' ', '').toUpperCase();

  /// 线路名中的数字（首个连续数字段）：如 "1号线"→"1"、"S1线"→"1"、
  /// "机场线"→null；去前导零（"01"→"1"）。
  static String? lineNameDigitsOf(String? line) {
    if (line == null) return null;
    final m = RegExp(r'(\d+)').firstMatch(line);
    if (m == null) return null;
    final trimmed = m.group(1)!.replaceFirst(RegExp(r'^0+'), '');
    return trimmed.isEmpty ? '0' : trimmed;
  }

  /// 编码末四位（仅数字）：取字符串末尾连续数字的最后 4 位；不足 4 位
  /// 返回 null。与数据库「后四位」站点键口径一致。
  static String? tailFourDigits(String rawCode) => tailDigitsOf(rawCode, 4);

  /// 编码末尾连续数字的最后 [n] 位；不足返回 null（供 live 源默认实现）。
  static String? tailDigitsOf(String code, int n) {
    final m = RegExp(r'(\d+)$').firstMatch(code);
    if (m == null) return null;
    final digits = m.group(1)!;
    return digits.length >= n ? digits.substring(digits.length - n) : null;
  }

  /// 站点编码的「后四位」候选键（含进制转译，按优先级）：
  /// 1) 直接取末尾连续数字的后四位（BCD / 十进制形态，与库同口径即命中）；
  /// 2) 整串按十六进制解析为十进制后再取末四位（卡片以 HEX 读取、库以
  ///    十进制登记时的转译对齐）。均不命中时不产出（保持未知，不猜测）。
  static List<String> tailMatchKeys(String rawCode) {
    final out = <String>[];
    final dec = tailFourDigits(rawCode);
    if (dec != null) out.add(dec);
    if (RegExp(r'^[0-9A-Fa-f]+$').hasMatch(rawCode)) {
      try {
        final asDec = BigInt.parse(rawCode, radix: 16).toString();
        final t = tailFourDigits(asDec);
        if (t != null && !out.contains(t)) out.add(t);
      } catch (_) {
        // 超长 / 非法十六进制：跳过转译候选
      }
    }
    return out;
  }

  /// 按城市 + 编码查询；未收录返回 null（live 模式先查内存再点查持久化库）。
  StationCodeEntry? lookup({required String code, String? cityCode}) {
    if (code.isEmpty || cityCode == null || cityCode.isEmpty) return null;
    final cityKey = _normalizeCity(cityCode);
    final hit = _entries['$cityKey|$code'];
    if (hit != null) return hit;
    for (final source in _liveSources) {
      final entry = source.lookupEntry(cityKey, code);
      if (entry != null) return entry;
    }
    return null;
  }

  /// 站点查询（兼容卡片侧多种编码形态）：先按完整编码精确命中，未命中
  /// 再依次按「后四位」候选键（含 HEX→十进制转译）命中（数据库站点即以
  /// 末四位登记）；均未命中返回 null（保持未知，不猜测）。
  StationCodeEntry? lookupStation({required String rawCode, String? cityCode}) {
    if (rawCode.isEmpty) return null;
    final full = lookup(code: rawCode, cityCode: cityCode);
    if (full != null) return full;
    for (final key in tailMatchKeys(rawCode)) {
      final hit = lookup(code: key, cityCode: cityCode);
      if (hit != null) return hit;
    }
    return null;
  }

  /// 线路号 → 线路名：卡片线路号数字与 line_name 提取的数字精确匹配
  /// （如线路号 1 → "1号线"）；未命中返回 null（不猜测）。
  String? lookupLineName({required String rawLineCode, String? cityCode}) {
    if (cityCode == null || cityCode.isEmpty) return null;
    // 含 A-F 的 HEX 线路码（如昌平线 5E）不能按纯数字提取，否则 5E 会被
    // 当成 5 号线；此类编码只走 matchTuLineByCardValue 的精确通道。
    if (RegExp(r'[A-Fa-f]').hasMatch(rawLineCode)) return null;
    final digits = lineNameDigitsOf(rawLineCode);
    if (digits == null) return null;
    final cityKey = _normalizeCity(cityCode);
    final hit = _lineNames['$cityKey|$digits'];
    if (hit != null) return hit;
    for (final source in _liveSources) {
      final name = source.lookupLineNameDigits(cityKey, digits);
      if (name != null) return name;
    }
    return null;
  }

  /// 组合查询：候选编码按"最具体优先"依次精确匹配
  /// （城市+线路+站点完整键 → 线路+站点 → 站点 → 线路）；未收录返回 null。
  StationCodeEntry? lookupLineStation({
    String? lineCode,
    String? stationCode,
    String? cityCode,
    bool railOnly = false,
  }) {
    final line = lineCode ?? '';
    final station = stationCode ?? '';
    final candidates = <String>[
      // TU databases retain the complete source_key, including the city prefix.
      if (cityCode != null &&
          cityCode.isNotEmpty &&
          line.isNotEmpty &&
          station.isNotEmpty)
        '${_normalizeCity(cityCode)}$line$station',
      if (line.isNotEmpty && station.isNotEmpty) '$line$station',
      if (station.isNotEmpty) station,
      if (line.isNotEmpty) line,
    ];
    for (final candidate in candidates) {
      if (railOnly) {
        if (cityCode == null) return null;
        final match = matchTuRailKeyExact(cityCode: cityCode, key: candidate);
        if (match.isUnmatched) continue;
        return match.confidence == StationMatchConfidence.exact
            ? match.entry
            : null;
      }
      final entry = lookup(code: candidate, cityCode: cityCode);
      if (entry != null) return entry;
    }
    return null;
  }

  /// Original type-3 map selection, before any byte-fragment interpretation.
  static String? tuRailSourceField(String city) {
    if (!RegExp(r'^\d{4}$').hasMatch(city)) return null;
    final first = city.codeUnitAt(0);
    return first < 0x33
        ? 'M0.i0.a'
        : first == 0x33
        ? 'M0.W.a'
        : first < 0x36
        ? 'M0.a0.a'
        : 'M0.e0.a';
  }

  /// Published Wuhan city rows retain M0.W.a provenance. Admit that exact
  /// city/source pair without changing the original type-3 map selection.
  static bool isTuRailSourceField(String city, String? field) {
    final native = tuRailSourceField(city);
    return native != null &&
        (field == native || (city == '5210' && field == 'M0.W.a'));
  }

  static const railKinds = {'metro', 'tram', 'light_rail', 'intercity_rail'};
  static const _nonRailTypes = {'公交', 'BRT', '自行车'};

  // Older city tables and mixed datasets can lack a transport classification.
  // Preserve those legacy keys while excluding explicitly non-rail records.
  static bool allowsRailFallback(String? kind, String? sourceField) =>
      railKinds.contains(kind) ||
      (const {null, '', 'mixed', 'other'}.contains(kind) &&
          !const {'M0.S.c', 'M0.I.a', 'M0.b.a'}.contains(sourceField));

  static bool isRailFallback(StationCodeEntry entry) =>
      (entry.system == null || entry.system == 'tu') &&
      !_nonRailTypes.contains(entry.type) &&
      allowsRailFallback(entry.kind, entry.sourceField);

  /// Exact point lookup for a rail endpoint, including old city-relative keys.
  StationMatch matchTuRailKeyExact({
    required String cityCode,
    required String key,
  }) {
    final city = _normalizeCity(cityCode);
    if (city.isEmpty || key.isEmpty) return _miss;
    final entries = <StationCodeEntry>[
      ...?_tuByFullKey['$city|$key'],
      for (final source in _liveSources)
        if (source is TuRailKeySource)
          ...(source as TuRailKeySource).railKeyEntries(city, key)
        else
          ?source.lookupEntry(city, key),
    ];
    if (_queryFailed) return StationMatch.unavailable;
    final rail = entries.where(isRailFallback);
    final edits = rail.where((e) => e.userOverride);
    return StationMatch.fromCandidates(edits.isEmpty ? rail : edits);
  }

  /// 1A uses the full station id and its historical four-digit spellings only
  /// after a real miss. Never relax an ambiguous or unavailable result.
  StationMatch resolveTuRailStation({
    required String cityCode,
    required String rawStationId,
    int? lineValue,
  }) {
    final match = matchTuStationByCardId(
      cityCode: cityCode,
      rawStationId: rawStationId,
      lineValue: lineValue,
    );
    if (!match.isUnmatched) return match;
    for (final key in {rawStationId, ...tailMatchKeys(rawStationId)}) {
      final exact = matchTuRailKeyExact(cityCode: cityCode, key: key);
      if (!exact.isUnmatched) return exact;
    }
    return _miss;
  }

  /// Rail-only fragments and digit aliases must agree within each tier.
  String? resolveTuRailLineName({
    required String cityCode,
    required String rawLineCode,
    String? alternateCode,
  }) {
    final city = _normalizeCity(cityCode);
    if (city.isEmpty) return null;
    for (final code in {rawLineCode, ?alternateCode}) {
      final fragment = _normalizeHexSegment(code);
      if (fragment != null) {
        final names = <String>{
          for (final row in [
            ...?_tuByLine['$city|$fragment'],
            for (final source in _liveSources)
              ...source.fragLine(city, fragment),
          ])
            if (isRailFallback(row) && (row.line ?? '').isNotEmpty) row.line!,
        };
        if (_queryFailed || names.length > 1) return null;
        if (names.isNotEmpty) return names.single;
      }
      if (RegExp(r'[A-Fa-f]').hasMatch(code)) continue;
      final digits = lineNameDigitsOf(code);
      if (digits == null) continue;
      final names = <String>{
        ...?_railLineNames['$city|$digits'],
        for (final source in _liveSources.whereType<TuRailKeySource>())
          ...source.railLineNames(city, digits),
      };
      if (_queryFailed || names.length > 1) return null;
      if (names.isNotEmpty) return names.single;
    }
    return null;
  }

  static bool _railEntry(StationCodeEntry entry, String city) {
    if (_nonRailTypes.contains(entry.type)) return false;
    if (entry.system != null && entry.system != 'tu') return false;
    if (entry.sourceField != null && entry.sourceField!.isNotEmpty) {
      if (!isTuRailSourceField(city, entry.sourceField)) return false;
      if (entry.sourceField != tuRailSourceField(city) &&
          !railKinds.contains(entry.kind)) {
        return false;
      }
    }
    return entry.kind != 'bus' && entry.kind != 'brt' && entry.kind != 'bike';
  }

  /// Select every candidate at the longest original prefix (minimum length 5).
  /// Never collapse distinct names at this stage or fall back on ambiguity.
  static List<StationCodeEntry> longestTuRailCandidates(
    String city,
    String key,
    Iterable<StationCodeEntry> entries,
  ) {
    var longest = 4;
    final matches = <StationCodeEntry>[];
    for (final entry in entries) {
      final code = entry.sourceKey ?? entry.code;
      if (!_railEntry(entry, city) ||
          !code.startsWith(city) ||
          code.length < 5 ||
          code.length < longest ||
          !key.startsWith(code)) {
        continue;
      }
      if (code.length > longest) {
        matches.clear();
        longest = code.length;
      }
      matches.add(entry);
    }
    return matches;
  }

  StationMatch matchTuRailKey({required String cityCode, required String key}) {
    final city = _normalizeCity(cityCode);
    final raw = key.toUpperCase();
    if (tuRailSourceField(city) == null ||
        !raw.startsWith(city) ||
        !RegExp(r'^[0-9A-F]{5,32}$').hasMatch(raw)) {
      return _miss;
    }
    // Resolve one longest prefix across all sources. lookupEntry would
    // collapse both missing and ambiguous keys to null.
    final memory = _tuByFullKey.entries
        .where((e) => e.key.startsWith('$city|'))
        .expand((e) => e.value);
    final disk = _liveSources
        .where((s) => s.system == 'tu')
        .expand((s) => s.lineNameEntryCandidates(city));
    final longest = longestTuRailCandidates(city, raw, memory.followedBy(disk));
    return longest.isEmpty ? _miss : StationMatch.fromCandidates(longest);
  }

  /// 0x1A 站点匹配置信版：给定线路号字节时优先「城市+线路+站点」三键组合
  /// （精确）；无线路号时只按站点末 4 位单维查表（精确）；候选站名不唯一
  /// 记歧义；查不到表一律 unmatched（已取消末 2 位站名推测通道）。
  /// [lineValue] 为卡片线路号原始字节值，同时按十进制 / HEX 两种口径尝试
  /// （兼容进制约定差异）。
  StationMatch matchTuStationByCardId({
    required String rawStationId,
    String? cityCode,
    int? lineValue,
  }) {
    if (cityCode == null || cityCode.isEmpty) return _miss;
    // 站点码为 BCD / HEX 文本：末尾片段按 HEX 口径归一化（去前导零、
    // 保留 A-F）；按纯数字提取会把 001B 截成 1，与库内口径失配。
    final stationHex = _normalizeHexSegment(rawStationId);
    if (stationHex == null) {
      return _miss;
    }
    String? tail(int width) => stationHex.length <= width
        ? stationHex
        : _normalizeHexSegment(stationHex.substring(stationHex.length - width));
    final stationNum2 = tail(2);
    final stationNum4 = tail(4);
    final cityKey = _normalizeCity(cityCode);
    final tuSource = _tuSource;
    // Try untruncated station bytes with the line before fragment indexes.
    // A complete key conflict must remain ambiguous, never degrade to last2.
    if (lineValue != null &&
        stationNum4 != null &&
        lineValue >= 0 &&
        lineValue <= 255) {
      for (final line in _lineValueCandidates(lineValue)) {
        final exact = <StationCodeEntry>[];
        for (final lineWidth in const [4, 2]) {
          if (line.length > lineWidth) continue;
          for (final stationWidth in const [4, 2]) {
            if (stationNum4.length > stationWidth) continue;
            final key =
                '$cityKey${line.padLeft(lineWidth, '0')}${stationNum4.padLeft(stationWidth, '0')}';
            final match = matchTuRailKey(cityCode: cityKey, key: key);
            exact.addAll(
              match.candidates.where((e) => (e.sourceKey ?? e.code) == key),
            );
          }
        }
        if (exact.isNotEmpty) return StationMatch.fromCandidates(exact);
      }
    }
    if (lineValue != null && stationNum2 != null) {
      for (final candidate in _lineValueCandidates(lineValue)) {
        final lineNum = _normalizeHexSegment(candidate);
        if (lineNum == null) continue;
        final hit = _lineStation(tuSource, cityKey, lineNum, stationNum2);
        if (hit != null) return hit;
      }
    }
    // 无线路号（或三键未命中）时只按站点片段单维查表；查不到表直接
    // 未匹配（末 2 位推测通道已取消）。
    if (stationNum4 == null) return _miss;
    return _railFragmentMatch(_tuByStation['$cityKey|$stationNum4']) ??
        _railFragmentMatch(tuSource?.fragStation(cityKey, stationNum4)) ??
        _miss;
  }

  /// 线路号字节的两种展示口径候选：十进制字符串 + HEX 字符串（如 0x15 →
  /// {"21", "15"}），消除卡片写入约定（BCD 文本 vs 十进制值）差异。
  static List<String> _lineValueCandidates(int value) {
    final hex = value.toRadixString(16).toUpperCase();
    final dec = value.toString();
    return hex == dec ? [hex] : [hex, dec];
  }

  /// 0x1A 线路匹配置信版：线路号单维查表命中（精确）；候选线路名不唯一
  /// 记歧义。
  StationMatch matchTuLineByCardValue({
    required String rawLineCode,
    String? cityCode,
  }) {
    if (cityCode == null || cityCode.isEmpty) return _miss;
    final num = _normalizeHexSegment(rawLineCode);
    if (num == null) return _miss;
    final cityKey = _normalizeCity(cityCode);
    final tuSource = _tuSource;
    final rows = _tuByLine['$cityKey|$num'] ?? tuSource?.fragLine(cityKey, num);

    if (rows == null || rows.isEmpty) return _miss;
    final lineNames = rows
        .map((e) => e.line)
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .toSet();
    if (lineNames.length > 1) {
      return StationMatch(_pickBestTu(rows), StationMatchConfidence.ambiguous);
    }
    return StationMatch(_pickBestTu(rows), StationMatchConfidence.exact);
  }

  /// 0x1E 线路+站点字段匹配置信版：前两位（线路代码高字节）非 0 且
  /// 通用站点段（第 5-6 位）已写入时，优先且只按「前 2 位线路 + 第 5-6
  /// 位站点」识别，避免错位布局（第 3-4 位线路 + 第 7-8 位站点）把运营
  /// 代码 / 站点低字节误当线路或站点；否则沿用原双布局探测（兼容福州
  /// 分段布局）。城市 + 线路 + 站点三键联合查表命中，候选站名唯一 → 精确；
  /// 站名不唯一 → 歧义（不强行显示站名）；查不到表 → 未匹配。
  StationMatch matchLineStationField({
    required String field,
    String? cityCode,
  }) {
    if (field.length < 8) return _miss;
    if (cityCode == null || cityCode.isEmpty) return _miss;
    final rawField = field.toUpperCase();
    if (!RegExp(r'^[0-9A-F]+$').hasMatch(rawField)) return _miss;
    final full = matchTuRailKey(
      cityCode: cityCode,
      key:
          '${_normalizeCity(cityCode)}${rawField.length > 12 ? rawField.substring(0, 12) : rawField}',
    );
    if (!full.isUnmatched) return full;
    // 0x1E 字段布局选择：前两位非 0 时卡片按通用布局写入，固定用该
    // 布局，不再尝试错位布局；前两位为 0、或通用站点段未写入（"00"，
    // 福州分段布局的形态）时沿用现有双布局探测。
    final hasFrontLine = _normalizeHexSegment(field.substring(0, 2)) != null;
    final hasFrontStation = _normalizeHexSegment(field.substring(4, 6)) != null;
    final layouts = hasFrontLine && hasFrontStation
        ? const <(int, int)>[(0, 4)]
        : const <(int, int)>[(0, 4), (2, 6)];
    final cityKey = _normalizeCity(cityCode);
    // 0x1E 属于 TU 命名空间，只使用 TU 原表片段查询；CU 有独立查询接口。
    final tuSource = _tuSource;
    // 两轮匹配：第一轮按库内原始 HEX 文本（5E / 1B），第二轮才做进制
    // 转译兜底——避免 0x1B 的十进制 27 与库中真实站码 0x27 撞码。
    for (final round in const [0, 1]) {
      for (final layout in layouts) {
        final lineHex = _normalizeHexSegment(
          field.substring(layout.$1, layout.$1 + 2),
        );
        final stationHex = _normalizeHexSegment(
          field.substring(layout.$2, layout.$2 + 2),
        );
        if (lineHex == null || stationHex == null) continue;
        final lineNum = round == 0 ? lineHex : _hexToDec(lineHex);
        final stationNum = round == 0 ? stationHex : _hexToDec(stationHex);
        if (lineNum == null || stationNum == null) continue;
        final hit = _lineStation(
          tuSource,
          cityKey,
          lineNum,
          stationNum,
          rawField: round == 0 ? rawField : null,
        );
        if (hit != null) return hit;
      }
    }
    return _miss;
  }

  StationMatch? _lineStation(
    LiveStationSource? source,
    String city,
    String line,
    String station, {
    String? rawField,
  }) {
    final memory = _tuByLineStation['$city|$line|$station'];
    late final live = source?.fragLineStation(city, line, station);
    // Old rows and user edits can lack a mode. Only an exact native key
    // verified against both original position bytes can supply that evidence.
    if (rawField != null &&
        (rawField.length == 12 || rawField.length == 14) &&
        city != '0000' &&
        city != '9999') {
      final lineByte = line.padLeft(2, '0');
      final stationByte = station.padLeft(2, '0');
      final native = tuRailSourceField(city);
      if (native != null &&
          (rawField.startsWith('${lineByte}00${stationByte}00') ||
              rawField.startsWith('00${lineByte}00$stationByte'))) {
        final key = '$city$lineByte$stationByte';
        final exact = [
          for (final entry in [...?memory, ...?live])
            if (entry.system == 'tu' &&
                entry.sourceField == native &&
                entry.sourceKey == key &&
                isRailFallback(entry))
              entry,
        ];
        if (_queryFailed) return StationMatch.unavailable;
        final untyped = exact.where((entry) => !railKinds.contains(entry.kind));
        if (untyped.isNotEmpty) {
          // Mixed and other both denote a missing mode. Only their labels
          // can conflict. Keep the full comparison for explicitly typed rows.
          return untyped.length == exact.length
              ? _classifyTu(exact)
              : StationMatch.fromCandidates(exact);
        }
      }
    }
    return _railFragmentMatch(memory) ?? _railFragmentMatch(live);
  }

  // Legacy rail fragments can come from several source fields. Filter by
  // transport before ranking so an in-memory bus hit cannot mask live rail.
  static StationMatch? _railFragmentMatch(List<StationCodeEntry>? rows) {
    if (rows == null || rows.isEmpty) return null;
    final rail = rows.where((entry) => railKinds.contains(entry.kind)).toList();
    return rail.isEmpty ? null : _classifyTu(rail);
  }

  /// 公交/BRT 的 1E 字段只按完整的两字节线路、两字节站点查 TU 库。
  /// 不复用地铁的单字节片段或十进制兜底，防止公交码撞到地铁站。
  StationMatch matchBusLineStationField({
    required String field,
    required String cityCode,
  }) {
    final hex = field.toUpperCase();
    if (!RegExp(r'^[0-9A-F]{14}$').hasMatch(hex)) return _miss;
    final city = _normalizeCity(cityCode);
    final line = hex.substring(0, 4);
    final station = hex.substring(4, 8);
    if (line == '0000' ||
        line == 'FFFF' ||
        station == '0000' ||
        station == 'FFFF') {
      return _miss;
    }
    final key = '$city$line$station';
    return matchTuBusKey(cityCode: city, key: key);
  }

  StationMatch matchTuBusKey({
    required String cityCode,
    required String key,
    String? sourceField,
  }) {
    final city = _normalizeCity(cityCode);
    final disk = _tuSource;
    StationMatch diskMatch() {
      if (disk is TuBusKeySource) {
        return (disk as TuBusKeySource).matchTuBusKey(
          cityCode: city,
          key: key,
          sourceField: sourceField,
        );
      }
      final entry = disk?.lookupEntry(city, key);
      return entry != null && isTuBusKeyEntry(entry, key, sourceField)
          ? StationMatch(entry, StationMatchConfidence.exact)
          : _miss;
    }

    final local = StationMatch.fromCandidates(
      (_tuByFullKey['$city|$key'] ?? const <StationCodeEntry>[]).where(
        (entry) => isTuBusKeyEntry(entry, key, sourceField),
      ),
    );
    // Full keys prefer the TU database, while
    // the source-specific longest prefix path prefers in-memory entries.
    if (sourceField != null && !local.isUnmatched) return local;
    final liveMatch = diskMatch();
    return liveMatch.isUnmatched && !local.isUnmatched ? local : liveMatch;
  }

  static bool isTuBusKeyEntry(
    StationCodeEntry entry,
    String key,
    String? sourceField,
  ) =>
      (entry.system == null || entry.system == 'tu') &&
      (sourceField == null
          ? entry.kind == 'bus' ||
                entry.kind == 'brt' ||
                entry.type == '公交' ||
                entry.type == 'BRT'
          : entry.sourceField == sourceField &&
                (entry.sourceKey == null || entry.sourceKey == key) &&
                (entry.kind == 'bus' || entry.kind == 'brt'));

  /// TU 候选集置信判定：站名唯一 → 精确；站名不唯一 → 歧义；候选全部
  /// 无站名时仍记精确（查表命中，仅缺站名，展示层回退原始编码）。
  static StationMatch _classifyTu(List<StationCodeEntry> rows) {
    rows = _dedupeTu(rows);
    final best = _pickBestTu(rows);
    final names = rows
        .where((e) => kindPriority(e.kind) == kindPriority(best.kind))
        .map((e) => (e.line, e.station))
        .toSet();
    if (names.length > 1) {
      return StationMatch(best, StationMatchConfidence.ambiguous);
    }
    return StationMatch(best, StationMatchConfidence.exact);
  }

  /// TU 候选去重（同一行可能被多个候选组合命中）。
  static List<StationCodeEntry> _dedupeTu(Iterable<StationCodeEntry> rows) {
    final seen = <String>{};
    final out = <StationCodeEntry>[];
    for (final e in rows) {
      final key = '${e.system}|${e.code}|${e.line}|${e.station}';
      if (seen.add(key)) out.add(e);
    }
    return out;
  }

  /// 片段归一化（HEX 口径）：大写、保留 A-F、去前导零；空或全零视为
  /// 未写入（返回 null）。与 TuStationRepository._normalizeFragment 同
  /// 口径，避免 `5E` 被读成 `5`、`001B` 被读成 `1`。
  static String? _normalizeHexSegment(String value) {
    final normalized = normalizeFragment(value);
    return normalized.isEmpty ? null : normalized;
  }

  static String _hexText(String raw) =>
      raw.trim().toUpperCase().replaceAll(RegExp(r'[^0-9A-F]'), '');

  static String normalizeFragment(String raw) =>
      _hexText(raw).replaceFirst(RegExp(r'^0+'), '');

  /// HEX 片段的十进制转译候选（仅查询侧兜底使用，不进入索引键）。
  static String? _hexToDec(String hex) {
    if (!RegExp(r'^[0-9A-F]+$').hasMatch(hex)) return null;
    try {
      return BigInt.parse(hex, radix: 16).toString();
    } catch (_) {
      return null;
    }
  }

  /// source_field 线路 / 站点片段的「位置多口径键」：完整值 / 前两位 /
  /// 后两位（兼容 12 位码左右补零）。**不做进制转译**——索引键必须与
  /// 库内原始编码同口径；HEX→十进制转译只在查询侧分轮兜底，否则
  /// `0x1B`（北邵洼）会以十进制 `27` 混入 `0x27`（生命科学园）的索引。
  static Set<String> _tuFragmentKeys(String fragment) {
    final text = _hexText(fragment);
    if (text.isEmpty) return const {};
    final keys = <String>{};
    void add(String part) {
      final s = part.replaceFirst(RegExp(r'^0+'), '');
      if (s.isNotEmpty) keys.add(s);
    }

    add(text);
    if (text.length > 2) {
      add(text.substring(0, 2));
      add(text.substring(text.length - 2));
    }
    return keys;
  }

  /// 条目线路 / 站点片段：优先使用构建期切好的 lineCode / stationCode；
  /// 缺失时按编码长度回切（12 位 5-8 / 9-12、10 位 5-6 / 7-10、8 位
  /// 5-6 / 7-8）。切分保留 A-F，避免北京 HEX 码被按纯数字误读。
  static (String?, String?) _tuSegmentsOf(StationCodeEntry entry) {
    final line = entry.lineCode;
    final station = entry.stationCode;
    if (line != null && station != null) return (line, station);
    return keySegments(entry.code, relative: true);
  }

  /// Four-character city-relative keys are allowed only in the CSV index.
  static (String?, String?) keySegments(String code, {bool relative = false}) {
    final key = _hexText(code);
    return switch (key.length) {
      4 when relative => (key.substring(0, 2), key.substring(2)),
      12 => (key.substring(4, 8), key.substring(8)),
      8 || 10 => (key.substring(4, 6), key.substring(6)),
      _ => (null, null),
    };
  }

  /// TU 候选集择优：有站点名优先，其次类别优先级（地铁 > BRT > 公交 …）。
  static StationCodeEntry _pickBestTu(List<StationCodeEntry> rows) {
    var best = rows.first;
    var bestScore = _stationMatchScore(best);
    for (var i = 1; i < rows.length; i++) {
      final score = _stationMatchScore(rows[i]);
      if (score < bestScore) {
        best = rows[i];
        bestScore = score;
      }
    }
    return best;
  }

  /// 组合命中择优分值：有站点名优先，其次类别优先级（地铁 > BRT > 公交 …）。
  static int _stationMatchScore(StationCodeEntry entry) =>
      (entry.station?.isNotEmpty == true ? 0 : 100) + kindPriority(entry.kind);
}

/// 站点匹配置信级别（只做查表判定，不做站名推测）：
/// - exact：城市 + 线路 + 站点联合查表命中（无线路号时为站点末 4 位
///   单维查表命中）；
/// - ambiguous：联合命中但候选站名不唯一（禁止展示站名，回退原始编码）；
/// - unmatched：查不到表（展示原始编码，并标注未匹配）。
enum StationMatchConfidence { exact, ambiguous, unmatched, unavailable }

/// 站点匹配结果：候选条目 + 置信级别；歧义 / 未匹配不产出名称。
class StationMatch {
  final StationCodeEntry? entry;
  final StationMatchConfidence confidence;
  final List<StationCodeEntry> candidates;
  final List<StationMatchEvidence> evidence;

  /// Native station-map owner established by the resolver, separate from the
  /// record's acquirer city. It is not proof of a physical municipal boundary.
  final String? _resolvedCityCode;
  String? get resolvedCityCode =>
      confidence == StationMatchConfidence.exact &&
          _resolvedCityCode != null &&
          RegExp(r'^[0-9]{4}$').hasMatch(_resolvedCityCode) &&
          _resolvedCityCode != '0000' &&
          _resolvedCityCode != '9999'
      ? _resolvedCityCode
      : null;

  const StationMatch(
    this.entry,
    this.confidence, {
    this.candidates = const [],
    this.evidence = const [],
    this._resolvedCityCode,
  });

  factory StationMatch.fromCandidates(
    Iterable<StationCodeEntry> rows, {
    Iterable<StationMatchEvidence> evidence = const [],
  }) {
    final candidates = List<StationCodeEntry>.unmodifiable(rows);
    if (candidates.isEmpty) return StationMatch.unmatched;
    final identities = candidates
        .map((e) => (e.kind, e.line ?? '', e.station ?? ''))
        .toSet();
    return StationMatch(
      candidates.first,
      identities.length == 1
          ? StationMatchConfidence.exact
          : StationMatchConfidence.ambiguous,
      candidates: candidates,
      evidence: List.unmodifiable([
        for (final row in candidates) row.evidence,
        ...evidence,
      ]),
    );
  }

  static const unmatched = StationMatch(null, StationMatchConfidence.unmatched);
  static const unavailable = StationMatch(
    null,
    StationMatchConfidence.unavailable,
  );

  bool get isUnmatched => confidence == StationMatchConfidence.unmatched;

  /// 可展示的线路名（仅精确命中给出；歧义与未匹配不给出，不强行显示）。
  String? get lineName =>
      confidence == StationMatchConfidence.exact ? entry?.line : null;

  /// 可展示的站点名（仅精确命中给出；歧义与未匹配不给出，不强行显示）。
  String? get stationName =>
      confidence == StationMatchConfidence.exact ? entry?.station : null;
}

/// Raw source evidence is retained even when names change with transaction date
/// or a terminal alias resolves to no packaged station.
class StationMatchEvidence {
  final String sourceField;
  final String sourceKey;
  final String? rawValueJson;
  const StationMatchEvidence({
    required this.sourceField,
    required this.sourceKey,
    this.rawValueJson,
  });
}
