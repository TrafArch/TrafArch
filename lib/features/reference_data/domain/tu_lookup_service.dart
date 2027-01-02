import 'dart:convert';

import 'station_codes.dart';
import 'tu_station_models.dart' show TuStationOverride;
import 'tunion_bus_caller.dart';

/// Offline inputs with separate namespaces for rail keys and local terminals.
/// No issuer fallback or record mutation is permitted at this boundary.
abstract interface class TuLookupDataSource {
  String? get queryIssue;
  Iterable<StationCodeEntry> railCandidates(String city);
  List<StationCodeEntry> localTerminalCandidates(
    String sourceField,
    String terminal,
  );
  List<TuLookupValue> terminalAliases(String terminal);
  List<TuLookupValue> processTerminalCandidates(String city, String terminal);
  List<TuLookupValue> railHistory(String key);
}

/// Optional access to the original rail rows inside each city table.
/// These remain city-owned source keys, not a shared supplemental namespace.
abstract interface class TuCityRailFieldSource {
  Iterable<StationCodeEntry> cityRailFieldCandidates(String city);
}

/// Intercity locations stay in their native city tables. This optional source
/// admits only complete station rows below a source-classified intercity line;
/// it never exposes a nationwide station-suffix search.
abstract interface class TuIntercityRailSource {
  Iterable<TuIntercityRailCandidate> intercityRailCandidates(String city);
}

class TuIntercityRailCandidate {
  const TuIntercityRailCandidate({
    required this.city,
    required this.prefix,
    required this.station,
  });

  final String city;
  final TuLookupValue prefix;
  final StationCodeEntry station;
}

class TuLookupValue {
  final String sourceField;
  final String sourceKey;
  final Object? rawValue;
  final StationCodeEntry? sourceEntry;
  final TuStationOverride? processOverride;

  const TuLookupValue(
    this.sourceField,
    this.sourceKey,
    this.rawValue, {
    this.sourceEntry,
    this.processOverride,
  });

  /// Rail prefixes allow trailing columns. Keep the complete value for
  /// evidence, and do not apply this rule to process-terminal triples.
  (String, String, String)? get railLabels => switch (rawValue) {
    [String type, String line, String station, ...] => (type, line, station),
    _ => null,
  };

  String? get railPrefixLine => switch (railLabels) {
    (_, final line, '') when line.trim().isNotEmpty => line,
    _ => null,
  };

  StationCodeEntry asEntry(String? type, String? line, String? station) =>
      StationCodeEntry(
        code: sourceKey,
        sourceKey: sourceKey,
        sourceField: sourceField,
        type: type,
        line: line,
        station: station,
        system: 'tu',
        kind: 'metro',
        datasetFile: 'tu:lookup',
        rawValueJson: sourceEntry?.rawValueJson ?? jsonEncode(rawValue),
      );

  String? get intercityLine {
    if (railPrefixLine case final line?
        when line.contains('城际') &&
            RegExp(r'^\d{4}[0-9A-F]{2}(?:[0-9A-F]{2})?$').hasMatch(sourceKey)) {
      return line;
    }
    return null;
  }

  bool containsStation(String key, String? station) =>
      key.length == (sourceKey.length == 6 ? 8 : 12) &&
      key.startsWith(sourceKey) &&
      (station ?? '').trim().isNotEmpty;

  StationMatchEvidence get evidence => StationMatchEvidence(
    sourceField: sourceField,
    sourceKey: sourceKey,
    rawValueJson: sourceEntry?.rawValueJson ?? jsonEncode(rawValue),
  );
}

/// Original m756j(type=3), m759m and m761o lookup semantics (Simplified Chinese).
/// City-specific cycle adapters use only their verified field/terminal slices.
/// Industry 00 can query a Beijing rail location only with the source-proven
/// terminal classification. Missing dates use base names, not the current
/// clock. The caller retains the original record city and application type.
class TuLookupService {
  final TuLookupDataSource source;
  const TuLookupService(this.source);

  StationMatch get _miss => source.queryIssue == null
      ? StationMatch.unmatched
      : StationMatch.unavailable;

  StationMatch resolveRailKey({
    required String? city,
    required String key,
    DateTime? time,
    bool wallClockUsesUtcCarrier = false,
  }) {
    if (!_validCity(city)) return StationMatch.unmatched;
    final normalized = key.toUpperCase();
    if (!RegExp(r'^[0-9A-F]{5,32}$').hasMatch(normalized) ||
        !normalized.startsWith(city!)) {
      return StationMatch.unmatched;
    }
    final rows = StationCodeTable.longestTuRailCandidates(
      city,
      normalized,
      source.railCandidates(city),
    );
    if (source.queryIssue != null) return StationMatch.unavailable;
    if (rows.isEmpty) return _miss;
    return _datedRailMatch(
      rows,
      normalized,
      time,
      wallClockUsesUtcCarrier: wallClockUsesUtcCarrier,
    );
  }

  /// A terminal layout can find an exact station without using a terminal
  /// alias. Apply history to that same row without searching other keys.
  StationCodeEntry datedTerminalStation(
    StationCodeEntry row, {
    required String city,
    required DateTime time,
    required bool wallClockUsesUtcCarrier,
  }) =>
      datedRailStation(
        row,
        city: city,
        time: time,
        wallClockUsesUtcCarrier: wallClockUsesUtcCarrier,
      ).entry ??
      row;

  /// Apply the indexed history of an already confirmed source row. A cycle
  /// completion also needs the history evidence and any lookup failure.
  StationMatch datedRailStation(
    StationCodeEntry row, {
    required String city,
    required DateTime time,
    bool wallClockUsesUtcCarrier = false,
  }) {
    final key = row.sourceKey;
    if (row.userOverride ||
        !_validCity(city) ||
        key == null ||
        row.sourceField == null ||
        row.sourceField!.isEmpty ||
        StationCodeTable.longestTuRailCandidates(city, key, [row]).isEmpty) {
      return StationMatch.fromCandidates([row]);
    }
    return _datedRailMatch(
      [row],
      key,
      time,
      wallClockUsesUtcCarrier: wallClockUsesUtcCarrier,
    );
  }

  StationMatch _datedRailMatch(
    List<StationCodeEntry> rows,
    String key,
    DateTime? time, {
    bool wallClockUsesUtcCarrier = false,
  }) {
    final evidence = <StationMatchEvidence>[];
    var candidates = rows;
    if (time != null) {
      // The history prefix is selected against the entire input, independently
      // of the base key length, as in the original nested prefix search.
      final history = source.railHistory(key);
      if (source.queryIssue != null) return StationMatch.unavailable;
      if (history.isNotEmpty) {
        // Local TU values carry the card's civil fields. Comparing their
        // device epoch against an instant would change names when travelling.
        final instant = time.isUtc && !wallClockUsesUtcCarrier;
        final clock = time.toUtc().add(time.timeZoneOffset);
        final longest = history
            .map((e) => e.sourceKey.length)
            .reduce((a, b) => a > b ? a : b);
        for (final item in history.where(
          (e) => e.sourceKey.length == longest,
        )) {
          final rules = item.rawValue;
          if (rules is! List) continue;
          for (final rule in rules) {
            // An incomplete cutoff breaks the ordering of this rename chain.
            // Keep the last verified labels and the original source values.
            if (rule case [
              Map date,
              String type,
              String line,
              String station,
              ...,
            ]) {
              final cutoff = _historyCutoff(date[r'$date_literal']);
              if (cutoff == null) break;
              // Two instants or two civil clocks are comparable directly. If
              // only one is zoned, apply a historical label only when the order
              // is certain for every supported offset. Otherwise keep the
              // verified base label, just as for a missing transaction clock.
              final margin = instant == cutoff.zoned
                  ? Duration.zero
                  : _maxHistoryOffset;
              if (cutoff.clock.difference(clock) <= margin) break;
              candidates = [
                for (final row in candidates)
                  // User presentation overrides keep priority over dated names.
                  if (row.userOverride)
                    row
                  else
                    _presentation(
                      row,
                      type: type == '*' ? row.type : type,
                      line: line == '*' ? row.line : line,
                      station: station == '*' ? row.station : station,
                    ),
              ];
              evidence.add(item.evidence);
            } else {
              break;
            }
          }
        }
      }
    }
    return StationMatch.fromCandidates(candidates, evidence: evidence);
  }

  // DateTime.tryParse can carry overflowing fields into the next day.
  // Validate the written fields before applying the source's UTC offset.
  static final _historyTimestamp = RegExp(
    r'^(\d{4})-?(\d{2})-?(\d{2})'
    r'(?:[ T](\d{2})(?::?(\d{2})(?::?(\d{2})(?:[.,]\d+)?)?)?'
    r'(?: ?(?<zone>[zZ]|[+-](?<offsetHour>\d{2})(?::?(?<offsetMinute>\d{2}))?))?)?$',
  );

  static const _maxHistoryOffset = Duration(hours: 14);

  static ({DateTime clock, bool zoned})? _historyCutoff(Object? value) {
    if (value is! String) return null;
    final fields = _historyTimestamp.firstMatch(value);
    if (fields == null) return null;
    int part(int index) => int.parse(fields[index] ?? '0');
    final (year, month, day) = (part(1), part(2), part(3));
    final (hour, minute, second) = (part(4), part(5), part(6));
    final offsetHour = int.parse(fields.namedGroup('offsetHour') ?? '0');
    final offsetMinute = int.parse(fields.namedGroup('offsetMinute') ?? '0');
    if (hour > 23 || minute > 59 || second > 59) return null;
    if (offsetMinute > 59 ||
        offsetHour * 60 + offsetMinute > _maxHistoryOffset.inMinutes) {
      return null;
    }
    final date = DateTime.utc(year, month, day);
    if (year == 0 || month != date.month || day != date.day) return null;
    if (fields[4] == null) return (clock: date, zoned: false);
    final zoned = fields.namedGroup('zone') != null;
    final clock = DateTime.tryParse(zoned ? value : '${value}Z');
    return clock == null ? null : (clock: clock, zoned: zoned);
  }

  /// Original m762p exact key: city + 16-character process terminal in M0.S.a.
  StationMatch resolveProcess({
    required String? city,
    required String terminal,
  }) {
    if (!_validCity(city)) return StationMatch.unmatched;
    final q = terminal.toUpperCase();
    if (!RegExp(r'^[0-9A-F]{16}$').hasMatch(q)) return StationMatch.unmatched;
    final rows = source.processTerminalCandidates(city!, q);
    if (source.queryIssue != null) return StationMatch.unavailable;
    if (rows.isEmpty) return _miss;
    final original = StationMatch.fromCandidates(
      [for (final row in rows) _localPresentationRow(row)],
      evidence: [for (final row in rows) row.evidence],
    );
    // All rows share one city, terminal and source. A shared edit cannot
    // disambiguate conflicting originals or replace their raw evidence.
    final edit = rows.first.processOverride;
    if (edit == null || original.confidence != StationMatchConfidence.exact) {
      return original;
    }
    return StationMatch.fromCandidates(
      original.candidates.map((row) => edit.toEntry(original: row)),
      evidence: rows.map((row) => row.evidence),
    );
  }

  /// Shenzhen compatibility keys remain owned by TU city 5840, but retain
  /// their original 5180 prefix and M0.y.b provenance. Never query rail maps.
  StationMatch resolveShenzhenTerminal({
    required String? city,
    required String? terminal,
  }) {
    final q = terminal?.toUpperCase();
    if (city != '5840' ||
        q == null ||
        !RegExp(r'^00000002[0-9A-F]{8}$').hasMatch(q)) {
      return StationMatch.unmatched;
    }
    final key = '5180${q.substring(8)}';
    for (var length = key.length; length >= 5; length--) {
      final prefix = key.substring(0, length);
      final rows = source.localTerminalCandidates('M0.y.b', prefix);
      if (source.queryIssue != null) return StationMatch.unavailable;
      final candidates = rows
          .where(
            (row) =>
                row.sourceField == 'M0.y.b' &&
                (row.sourceKey ?? row.code) == prefix,
          )
          .toList();
      if (candidates.isNotEmpty) return StationMatch.fromCandidates(candidates);
    }
    return _miss;
  }

  StationMatch resolveCycle({
    required String? city,
    required String field,
    String? terminalId,
    DateTime? time,
    required int? appType,
  }) {
    if (!_validCity(city)) return StationMatch.unmatched;
    final raw = field.toUpperCase();
    // The parser retains the reserved trailing byte; original pos is 6 bytes.
    if (!RegExp(r'^(?:[0-9A-F]{12}|[0-9A-F]{14})$').hasMatch(raw)) {
      return StationMatch.unmatched;
    }
    final original = _resolveCycleNative(
      city: city!,
      raw: raw,
      terminalId: terminalId,
      time: time,
      appType: appType,
    );
    final verified = _verifiedCycleStation(original, city, field, appType);
    if (verified != null) return verified;
    final citySource = source;
    if (appType != 1 ||
        citySource is! TuCityRailFieldSource ||
        original.confidence == StationMatchConfidence.ambiguous ||
        original.confidence == StationMatchConfidence.unavailable ||
        (original.stationName ?? '').trim().isNotEmpty) {
      return original;
    }
    const railKinds = StationCodeTable.railKinds;
    final originalKind = original.entry?.kind;
    if (originalKind != null && !railKinds.contains(originalKind)) {
      return original;
    }
    final pos = raw.substring(0, 12);
    final full = '$city$pos';
    var longest = 0;
    final candidates = <StationCodeEntry>[];
    for (final row
        in (citySource as TuCityRailFieldSource).cityRailFieldCandidates(
          city,
        )) {
      if (row.system != 'tu' || !railKinds.contains(row.kind)) continue;
      final key = row.sourceKey ?? row.code;
      // A city-prefixed key consumes four fewer position characters. Equal
      // position prefixes retain all evidence, irrespective of spelling.
      final prefixedLength = key.startsWith(city) && full.startsWith(key)
          ? key.length - city.length
          : 0;
      final bareLength = pos.startsWith(key) ? key.length : 0;
      final consumed = prefixedLength > bareLength
          ? prefixedLength
          : bareLength;
      if (consumed < 4 || consumed > 12 || consumed < longest) continue;
      if (consumed > longest) {
        candidates.clear();
        longest = consumed;
      }
      candidates.add(row);
    }
    if (source.queryIssue != null) return StationMatch.unavailable;
    if (candidates.isEmpty) return original;
    final extra = _datedRailMatch(candidates, full, time);
    if (extra.confidence == StationMatchConfidence.unavailable) return extra;
    final line = (original.lineName ?? '').trim();
    if (line.isNotEmpty &&
        extra.candidates.any((row) => (row.line ?? '').trim() != line)) {
      return original;
    }
    return StationMatch(
      extra.entry,
      extra.confidence,
      candidates: extra.candidates,
      evidence: [...original.evidence, ...extra.evidence],
    );
  }

  StationMatch? _verifiedCycleStation(
    StationMatch original,
    String? city,
    String field,
    int? appType,
  ) {
    // 2026-11-01 physical capture: both Shiqiao entry and exit carry this
    // complete 1E position. The packaged Qintai label was inferred from a
    // station order, not independently observed. Correct only this verified
    // layout at runtime; do not reverse the other unverified Line 6 codes.
    if (city != '5210' ||
        appType != 1 ||
        !const {'000606510651', '00060651065100'}.contains(field) ||
        original.confidence != StationMatchConfidence.exact ||
        original.candidates.isEmpty ||
        original.candidates.any(
          (row) =>
              row.userOverride ||
              row.system != 'tu' ||
              row.kind != 'metro' ||
              row.sourceField != 'M0.W.a' ||
              row.sourceKey != '521000060651' ||
              row.line != '6号线' ||
              row.station != '琴台',
        )) {
      return null;
    }
    return StationMatch.fromCandidates(
      [
        for (final row in original.candidates)
          _presentation(row, type: row.type, line: row.line, station: '石桥'),
      ],
      evidence: [
        ...original.evidence,
        const StationMatchEvidence(
          sourceField: 'TrafArch.verified_cycle_station',
          sourceKey: '5210/1E/000606510651',
          rawValueJson:
              '{"station":"石桥","basis":"user-confirmed-20261101",'
              '"captureSha256":"8c762b58313cee6238692239105b07184647eaafbf52c45c3740e25394da9ec2"}',
        ),
      ],
    );
  }

  StationMatch _resolveCycleNative({
    required String city,
    required String raw,
    String? terminalId,
    DateTime? time,
    required int? appType,
  }) {
    if (appType == 0x0A) return _resolveIntercityCycle(city, raw, time);
    final pos = raw.substring(0, 12);
    final q = terminalId?.toUpperCase();
    // The Beijing suburban railway capture uses the same full native
    // city/line/station key as metro, with industry 0E retained verbatim.
    // Do not enable metro terminal aliases or byte-fragment fallbacks here.
    if (appType == 0x0E && city == '1000') {
      return resolveRailKey(city: city, key: '$city$pos', time: time);
    }
    if (appType != 0x01) {
      if (appType != 0x00 || !TunionBusCaller.hasBeijingRailTerminal(city, q)) {
        return StationMatch.unmatched;
      }
      // Resolve only the original city + pos in the native rail source. A
      // station label does not make this an entry/exit or a refund record.
      return resolveRailKey(city: city, key: '$city$pos', time: time);
    }
    final validTerminal = q != null && RegExp(r'^[0-9A-F]{16}$').hasMatch(q);
    if (validTerminal) {
      final exact = resolveProcess(city: city, terminal: q);
      if (!exact.isUnmatched) return exact;
    }
    final shenzhen = resolveShenzhenTerminal(city: city, terminal: q);
    if (!shenzhen.isUnmatched) return shenzhen;
    final terminal = validTerminal ? q : null;
    final special = TunionBusCaller.specialRailKey(city, pos, terminal);
    if (special != null) {
      final hit = resolveRailKey(city: city, key: special, time: time);
      if (!hit.isUnmatched) return hit;
    }
    final generic = resolveRailKey(city: city, key: '$city$pos', time: time);
    if (!generic.isUnmatched) return generic;
    final fallback = TunionBusCaller.terminalRailKey(city, terminal);
    if (fallback != null) {
      return resolveRailKey(city: city, key: fallback, time: time);
    }
    return _miss;
  }

  StationMatch _resolveIntercityCycle(String city, String raw, DateTime? time) {
    final intercitySource = source;
    if (intercitySource is! TuIntercityRailSource ||
        raw.length != 14 ||
        !raw.endsWith('000000')) {
      return StationMatch.unmatched;
    }
    final nativeField = StationCodeTable.tuRailSourceField(city);
    final byCity = <String, List<TuIntercityRailCandidate>>{};
    for (final candidate
        in (intercitySource as TuIntercityRailSource).intercityRailCandidates(
          city,
        )) {
      final row = candidate.station;
      final prefix = candidate.prefix;
      final key = row.sourceKey ?? row.code;
      final owner = candidate.city;
      // The native source dictionary, application 0A and full field layout
      // establish the namespace. Names classify a source line, never a city
      // alias. Two-byte and four-byte source keys are kept distinct.
      if (!_validCity(owner) ||
          prefix.sourceField != nativeField ||
          row.sourceField != prefix.sourceField ||
          row.system != 'tu' ||
          !const {'metro', 'intercity_rail'}.contains(row.kind) ||
          prefix.intercityLine == null ||
          !prefix.sourceKey.startsWith(owner) ||
          !prefix.containsStation(key, row.station) ||
          key != '$owner${raw.substring(0, key.length - 4)}') {
        continue;
      }
      byCity.putIfAbsent(owner, () => []).add(candidate);
    }
    if (source.queryIssue != null) return StationMatch.unavailable;
    if (byCity.isEmpty) return _miss;
    final rows = <StationCodeEntry>[];
    final evidence = <StationMatchEvidence>[];
    for (final group in byCity.entries) {
      final match = _datedRailMatch(
        [for (final item in group.value) item.station],
        '${group.key}${raw.substring(0, 12)}',
        time,
      );
      if (match.confidence == StationMatchConfidence.unavailable) return match;
      rows.addAll(match.candidates);
      evidence.addAll([
        ...match.evidence,
        for (final item in group.value) item.prefix.evidence,
      ]);
    }
    final match = StationMatch.fromCandidates(rows);
    // Identical labels in two different city mappings still lack a unique
    // endpoint. Never let display-name equality hide a namespace collision.
    final confidence = byCity.length > 1
        ? StationMatchConfidence.ambiguous
        : match.confidence;
    return StationMatch(
      match.entry,
      confidence,
      candidates: match.candidates,
      evidence: evidence,
      resolvedCityCode: confidence == StationMatchConfidence.exact
          ? byCity.keys.single
          : null,
    );
  }

  StationMatch resolveBasic({
    required String? city,
    required String terminal,
    DateTime? time,
    bool wallClockUsesUtcCarrier = false,
  }) {
    if (!_validCity(city)) return StationMatch.unmatched;
    final key = terminal.toUpperCase();
    if (!RegExp(r'^[0-9A-F]{12}$').hasMatch(key)) return StationMatch.unmatched;
    String? field;
    if (city == '1610') {
      field = 'M0.n0.a';
    } else if (city == '3010') {
      field = 'M0.E.a';
    } else if (city == '6510') {
      field = 'M0.b.a';
    } else if (const ['3310', '3350', '3370'].contains(city)) {
      final aliases = source.terminalAliases(key);
      if (source.queryIssue != null) return StationMatch.unavailable;
      // m761o tries s, t, u in order. An unresolved alias must not turn into
      // an unrelated local-terminal fallback, even if C.b contains this key.
      for (final aliasField in const ['M0.s.a', 'M0.t.a', 'M0.u.a']) {
        final hits = aliases.where((e) => e.sourceField == aliasField).toList();
        if (hits.isEmpty) continue;
        final targets = hits.map((e) => e.rawValue).toSet();
        if (targets.length != 1) {
          return StationMatch(
            null,
            StationMatchConfidence.ambiguous,
            evidence: hits.map((e) => e.evidence).toList(),
          );
        }
        final hit = resolveRailKey(
          city: city,
          key: '$city${targets.single}',
          time: time,
          wallClockUsesUtcCarrier: wallClockUsesUtcCarrier,
        );
        return StationMatch(
          hit.entry,
          hit.confidence,
          candidates: hit.candidates,
          evidence: [...hits.map((e) => e.evidence), ...hit.evidence],
        );
      }
      field = 'M0.C.b';
    }
    if (field == null) return StationMatch.unmatched;
    final rows = source.localTerminalCandidates(field, key);
    if (source.queryIssue != null) return StationMatch.unavailable;
    if (rows.isEmpty) return _miss;
    return StationMatch.fromCandidates([
      for (final row in rows) _localPresentation(row, field),
    ]);
  }

  static bool _validCity(String? city) =>
      city != null &&
      RegExp(r'^\d{4}$').hasMatch(city) &&
      city != '0000' &&
      city != '9999';

  static StationCodeEntry _localPresentationRow(TuLookupValue row) =>
      switch (row.rawValue) {
        [String type, String line, String station] => row.asEntry(
          type,
          line,
          station,
        ),
        _ => row.sourceEntry ?? row.asEntry(null, null, null),
      };

  static StationCodeEntry _localPresentation(
    StationCodeEntry row,
    String field,
  ) {
    if (row.userOverride || row.rawValueJson == null) return row;
    // The region's line and station columns are independent of this optional
    // source representation. Keep them if its layout cannot be verified.
    final Object? raw;
    try {
      raw = jsonDecode(row.rawValueJson!);
    } on FormatException {
      return row;
    }
    final pair = field == 'M0.n0.a' || field == 'M0.C.b';
    if (raw is! List ||
        raw.length != (pair ? 2 : 3) ||
        raw.any((value) => value is! String)) {
      return row;
    }
    if (pair) {
      final line = raw[0] as String;
      return _presentation(
        row,
        type: '',
        line: RegExp(r'^\d+$').hasMatch(line) ? '$line号线' : line,
        station: raw[1] as String,
        kind: field == 'M0.n0.a' ? 'metro' : 'intercity_rail',
      );
    }
    return _presentation(
      row,
      type: raw[0] as String,
      line: raw[1] as String,
      station: raw[2] as String,
    );
  }

  static StationCodeEntry _presentation(
    StationCodeEntry row, {
    String? type,
    String? line,
    String? station,
    String? kind,
  }) => StationCodeEntry(
    code: row.code,
    type: type,
    line: line,
    station: station,
    system: row.system,
    kind: kind ?? row.kind,
    datasetFile: row.datasetFile,
    lineCode: row.lineCode,
    stationCode: row.stationCode,
    sourceField: row.sourceField,
    sourceKey: row.sourceKey,
    rawValueJson: row.rawValueJson,
    lineKey: row.lineKey,
    userOverride: row.userOverride,
    overrideUpdatedAt: row.overrideUpdatedAt,
  );
}
