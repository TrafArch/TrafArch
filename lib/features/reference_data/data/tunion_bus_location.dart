import '../domain/beijing_bus_decoder.dart';
import '../domain/tu_lookup_service.dart';
import 'tu_region_live_source.dart';
import '../domain/station_codes.dart';
import '../domain/taiyuan_bus_decoder.dart';
import '../domain/tunion_city_bus_decoder.dart';

export '../domain/tunion_city_bus_decoder.dart' show TunionBusDecodeContext;

/// Bus display labels are resolved separately from rail fragment matching.
/// A numbered stop is deliberately kept distinct from a database station name.
class TunionBusLocation {
  final String? lineLabel;
  final String? stationLabel;
  final StationMatch match;

  /// When a formula needs an online route name, the key belongs to this
  /// record only. It is never used to replace primary station evidence.
  final ({String key, String? formula})? pendingRoute;

  const TunionBusLocation({
    this.pendingRoute,
    this.lineLabel,
    this.stationLabel,
    this.match = StationMatch.unmatched,
  });

  /// Formula labels also count as a result, even without a station table row.
  bool get isExplicitMiss =>
      match.isUnmatched && lineLabel == null && stationLabel == null;

  TunionBusLocation withSupplement(TunionBusLocation? supplement) {
    if (supplement == null) return this;
    if (pendingRoute != null) {
      // A route-name lookup must not replace station or operator evidence.
      return TunionBusLocation(
        lineLabel: supplement.lineLabel ?? lineLabel,
        stationLabel: stationLabel,
        match: match,
      );
    }
    return isExplicitMiss ? supplement : this;
  }

  static const unknown = TunionBusLocation();
}

TunionBusLocation resolveTunionBusLocation({
  required StationCodeTable stations,
  required String? cityCode,
  required String? field,
  TunionBusDecodeContext context = const TunionBusDecodeContext(),
}) {
  StationMatch? compatibility;
  final live = stations.live;
  if (live is TuRegionLiveSource) {
    final special = TuLookupService(live.repository)
        .resolveShenzhenTerminal(city: cityCode, terminal: context.terminalId);
    if (!special.isUnmatched) {
      // Operator-only prefixes must not suppress Shenzhen's dated route decoding.
      if (special.confidence != StationMatchConfidence.exact ||
          (special.stationName ?? '').isNotEmpty) {
        return TunionBusLocation(
          lineLabel: special.lineName,
          stationLabel: special.stationName,
          match: special,
        );
      }
      compatibility = special;
    }
  }
  if (cityCode == null ||
      field == null ||
      !RegExp(r'^[0-9A-Fa-f]{14}$').hasMatch(field)) {
    return TunionBusLocation.unknown;
  }
  final exact =
      compatibility ??
      stations.matchBusLineStationField(field: field, cityCode: cityCode);
  if (!exact.isUnmatched && exact.entry == null) {
    return TunionBusLocation(match: exact);
  }
  final match = !exact.isUnmatched
      ? exact
      : _sourceBusPrefix(stations, cityCode, field) ?? exact;
  if (match.confidence == StationMatchConfidence.ambiguous ||
      match.confidence == StationMatchConfidence.unavailable) {
    return TunionBusLocation(match: match);
  }
  final fallbackAllowed = context.routeFallbackAllowed != false;
  final decoded = fallbackAllowed
      ? decodeBeijingBus(cityCode: cityCode, field: field)
      : null;
  ({String key, String? formula})? pendingRoute;
  StationMatch? aliasIssue;
  String? shanghaiName(int code) {
    final key = '$code';
    final alias = stations.matchTuBusKey(
      cityCode: '2900',
      key: key,
      sourceField: 'M0.I.a',
    );
    if (alias.isUnmatched) {
      if (match.isUnmatched) pendingRoute = (key: key, formula: null);
      return null;
    }
    if (alias.confidence != StationMatchConfidence.exact ||
        (alias.stationName ?? '').trim().isEmpty) {
      aliasIssue = alias;
      return null;
    }
    // M0.I.a stores the route label in the station field of the TU triplet.
    return alias.stationName;
  }

  // Beijing already resolved the Simplified Chinese line with its stop
  // ordinal. Other cities and languages use the same shared formulas here.
  final line = !fallbackAllowed
      ? null
      : switch ((cityCode, context.language)) {
          ('1000', 1) => decoded?.lineLabel,
          ('1610', 1) => decodeTaiyuanBusLine(cityCode: cityCode, field: field),
          _ => decodeTunionCityBusLine(
            cityCode: cityCode,
            field: field,
            context: context,
            shanghaiRouteName: shanghaiName,
          ),
        };
  if (aliasIssue != null && match.isUnmatched) {
    return TunionBusLocation(match: aliasIssue!);
  }
  final terminal = context.terminalId;
  if (fallbackAllowed &&
      (match.isUnmatched || compatibility != null) &&
      cityCode == '5840' &&
      context.carrierCode == 1 &&
      terminal != null &&
      RegExp(r'^00000002[0-9a-fA-F]{8}$').hasMatch(terminal) &&
      context.transactionTime != null &&
      context.transactionTime!.millisecondsSinceEpoch < 1735675200000) {
    pendingRoute = (key: terminal.toUpperCase(), formula: line);
  }
  return TunionBusLocation(
    pendingRoute: pendingRoute,
    lineLabel: compatibility != null
        ? line ?? match.lineName
        : match.lineName ?? line,
    stationLabel: compatibility != null
        ? decoded?.stationLabel
        : (match.stationName ?? '').trim().isNotEmpty
        ? match.stationName
        : decoded?.stationLabel,
    match: match,
  );
}

/// m756j(city + txLine, mode=4) checks longest prefixes in M0.S.c before m764r.
/// Restrict this path to that proven namespace: terminal tables such as Taiyuan
/// M0.n0.a, Nanjing M0.E.a and Chengdu M0.b.a use different input fields.
StationMatch? _sourceBusPrefix(
  StationCodeTable stations,
  String city,
  String field,
) {
  if (!RegExp(r'^[0-9]{4}$').hasMatch(city)) return null;
  final key = '$city${field.substring(0, 12).toUpperCase()}';
  for (var length = key.length; length >= 5; length--) {
    final candidate = key.substring(0, length);
    final match = stations.matchTuBusKey(
      cityCode: city,
      key: candidate,
      sourceField: 'M0.S.c',
    );
    if (!match.isUnmatched) return match;
  }
  return null;
}

/// 1A stores the same bus fields separately, with a one-byte stop ordinal.
/// Require complete fields before applying a city-specific decoding rule.
String? busRecordLocationField(
  String? line,
  String? station,
  String? operator,
) {
  if (line == null ||
      station == null ||
      operator == null ||
      !RegExp(r'^[0-9A-Fa-f]{4}$').hasMatch(line) ||
      !RegExp(r'^[0-9A-Fa-f]{2}$').hasMatch(station) ||
      !RegExp(r'^[0-9A-Fa-f]{4}$').hasMatch(operator)) {
    return null;
  }
  return '${line}00$station${operator}00';
}
