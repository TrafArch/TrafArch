import '../../protocols/transit/tunion/tunion_models.dart';
import '../../services/downloaded_bus_tu.dart' show OpenedBusTuPack;
import '../reference_data/data/bus_tu/bus_tu.dart';
import '../reference_data/data/tunion_bus_location.dart';
import '../reference_data/data/tunion_knowledge_base.dart';
import '../reference_data/domain/station_codes.dart';
import 'tunion_record_context.dart';

typedef OpenDownloadedBusDatabase = Future<OpenedBusTuPack?> Function();

typedef DownloadedBusCaptureIdentity = ({int revision, String sha256});

typedef DownloadedBusCycleSupplements = ({
  DownloadedBusCaptureIdentity identity,
  Map<TUnionTripRecord, TunionBusLocation> locations,
});

/// Resolve only this capture's 0x1E records, using one immutable reference
/// connection. No lookup is retained for later scans or archive restoration.
Future<DownloadedBusCycleSupplements?> supplementBusCycles({
  required KnowledgeBase knowledge,
  required Iterable<TUnionProcessRecord> records,
  required OpenDownloadedBusDatabase open,
}) async {
  if (!knowledge.packageHashes.containsKey('TU') ||
      knowledge.loadIssues.containsKey('TU')) {
    return null;
  }
  final pending = <TUnionTripRecord, (_CycleLookup, TunionBusLocation)>{};
  for (final process in records) {
    final record = process.trip;
    if (process.sfi != 0x1E ||
        process.isBlank ||
        record == null ||
        !(record.isConsume || record.isEntry) ||
        !isTunionBusCycle(record)) {
      continue;
    }
    final lookup = _CycleLookup.fromRecord(record);
    if (lookup == null) continue;

    // Trip analysis may use a verified city alias; the independent captured
    // process display uses the original city. Do not replace either result.
    final context = busContextForCycle(record);
    TunionBusLocation primary(String city) => resolveTunionBusLocation(
      stations: knowledge.stationCodes,
      cityCode: city,
      field: record.lineStationCode,
      context: context,
    );
    final current = primary(lookup.city);
    if (!current.isExplicitMiss && current.pendingRoute == null) continue;
    if (lookup.city != record.cityCode &&
        !primary(record.cityCode!).isExplicitMiss) {
      continue;
    }
    pending[record] = (lookup, current);
  }
  // A recorded error during any primary query is not an explicit miss.
  if (pending.isEmpty || knowledge.stationCodes.live?.queryIssue != null) {
    return null;
  }
  BusTuDatabase? bus;
  try {
    final opened = await open();
    if (opened == null) return null;
    bus = BusTuDatabase.fromReadOnlyDatabase(opened.database);
    final locations = <TUnionTripRecord, TunionBusLocation>{};
    for (final item in pending.entries) {
      final (input, current) = item.value;
      if (current.pendingRoute case final route?) {
        final name = bus.lookupRouteName(input.city, route.key, item.key.time);
        final label = _label(name);
        if (label == null) continue;
        // Shenzhen's historical route must agree with the formula when it
        // produced a number. The operator label is not a route number.
        final formula = route.formula;
        if (formula != null && !label.contains(formula)) continue;
        locations[item.key] = TunionBusLocation(lineLabel: label);
        continue;
      }
      final match = bus.lookupTuRecord(
        input.bytes,
        cityCode: int.parse(input.city),
        classification: input.classification,
        carrier: input.carrier,
        amountCents: -item.key.amountFen,
        date: item.key.time,
        showBeijingBusStop: true,
      );
      final location = _displayLocation(match, input.carrier);
      if (location != null) locations[item.key] = location;
    }
    if (locations.isEmpty) return null;
    return (
      identity: (revision: opened.revision, sha256: opened.sha256),
      locations: Map<TUnionTripRecord, TunionBusLocation>.unmodifiable(
        locations,
      ),
    );
  } catch (_) {
    // A missing, inaccessible or incompatible optional catalog must not make
    // successful card acquisition fail.
    return null;
  } finally {
    try {
      bus?.close();
    } catch (_) {
      // Closing this optional read-only connection cannot invalidate results.
    }
  }
}

TunionBusLocation? _displayLocation(BusLookupResult? result, int carrier) {
  if (result == null) return null;
  final historical = result.historicalEntry;
  final current = result.staticEntry;
  final line = _label(result.routeName);
  final station = _label(current?.stopName);
  // Neither the source triplet's generic caption nor an operator, service or
  // vehicle name is a station. A Beijing ordinal remains a display label only.
  final stopOrdinal = result.numberedStop;
  final stationLabel =
      station ??
      (stopOrdinal == null || stopOrdinal <= 0 ? null : '第$stopOrdinal站');
  if (line == null && stationLabel == null) return null;
  // A placeholder or operator row can influence rule ordering, but it is
  // never the source of a derived route or proof of a station match.
  final row =
      historical ??
      (station != null || (line != null && line == current?.routeName)
          ? current
          : null);
  final brt = (row?.carrier ?? carrier) == 13;
  final match = row == null
      ? StationMatch.unmatched
      : StationMatch.fromCandidates([
          StationCodeEntry(
            code: row.key,
            type: brt ? 'BRT' : '公交',
            kind: brt ? 'brt' : 'bus',
            system: 'tu',
            line: line,
            station: station,
            sourceField: row.sourceField,
            sourceKey: row.key,
            rawValueJson: row.valueJson,
          ),
        ]);
  return TunionBusLocation(
    lineLabel: line,
    stationLabel: stationLabel,
    match: match,
  );
}

String? _label(String? text) =>
    text == null || text.trim().isEmpty ? null : text;

class _CycleLookup {
  const _CycleLookup(this.city, this.bytes, this.classification, this.carrier);

  final String city;
  final List<int> bytes;
  final int classification;
  final int carrier;

  static final _rawHex = RegExp(r'^(?:[0-9A-F]{2}){48,}$');
  static final _cityCode = RegExp(r'^[0-9]{4}$');

  static _CycleLookup? fromRecord(TUnionTripRecord record) {
    // This is the original 1E payload (the parser already removes any 70 TLV).
    // A 1A reconstruction, issuer city or shorter record cannot provide it.
    final raw = record.rawHex?.toUpperCase();
    if (raw == null || !_rawHex.hasMatch(raw)) return null;
    final originalCity = raw.substring(64, 68);
    if (record.cityCode != originalCity ||
        record.terminalId.toUpperCase() != raw.substring(2, 18) ||
        record.lineStationCode.toUpperCase() != raw.substring(20, 34)) {
      return null;
    }
    final city = normalizeTunionAcquirerCity(
      originalCity,
      rawCity36: cycleCityPair(record, 36),
    );
    if (city == null ||
        !_cityCode.hasMatch(city) ||
        city == '0000' ||
        city == '9999') {
      return null;
    }
    final context = busContextForCycle(record, cityCode: city);
    final carrier = context.carrierCode;
    final classification = context.classificationCode;
    if (classification == null || !const {1, 13}.contains(carrier)) return null;
    return _CycleLookup(
      city,
      [
        for (var i = 0; i < raw.length; i += 2)
          int.parse(raw.substring(i, i + 2), radix: 16),
      ],
      classification,
      carrier!,
    );
  }
}
