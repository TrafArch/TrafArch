import '../../protocols/transit/tunion/tunion_models.dart';
import '../../protocols/transit/tunion/tunion_process_parser.dart';
import '../archive/domain/captured_archive_time.dart';
import '../archive/domain/card_session_snapshot.dart';
import '../transit_analysis/shanghai_balance_display.dart';
import '../transit_analysis/tunion_analysis_models.dart';
import 'expert_formatters.dart';
import 'recovered_raw_evidence.dart';

typedef RecoveredProcessEvidence = ({
  List<TUnionProcessRecord> records,
  ExpertValues values,
});

String? _key(Object? hex) => hex is String && hex.isNotEmpty
    ? hex.replaceAll(' ', '').toUpperCase()
    : null;

/// A corrupt snapshot row can be skipped during decoding. Never join by the
/// filtered list index or attach conflicting interpretations of one payload.
Map<String, T?> _index<T>(Iterable<T> rows, Object? Function(T) raw) {
  final result = <String, T?>{};
  for (final row in rows) {
    final key = _key(raw(row));
    if (key != null) result[key] = result.containsKey(key) ? null : row;
  }
  return result;
}

RecoveredProcessEvidence recoveredProcessEvidence(
  CardSessionSnapshot? snapshot,
  Map? decoded, {
  required bool includeShanghaiOverdraft,
}) {
  final cycles = _index(
    snapshot?.processTrips ?? const <TUnionTripRecord>[],
    (r) => r.rawHex,
  );
  final rails = _index(
    snapshot?.rails ?? const <TransitRecord>[],
    (r) => r.rawHex,
  );
  final railSources = _index(
    (snapshot?.recordProvenance.entries ?? const <MapEntry<String, dynamic>>[])
        .where((entry) => RegExp(r'^rails\[\d+\]$').hasMatch(entry.key))
        .map((entry) => entry.value)
        .whereType<Map>(),
    (source) => source['rawHex'],
  );
  final buses = _index(
    snapshot?.buses ?? const <BusTransitRecord>[],
    (r) => r.rawHex,
  );
  final fields = <String, Map<String, Map?>>{};
  for (final group in ['cycle', 'rails', 'buses']) {
    final rows = snapshot?.extensions[group];
    if (rows is List) {
      fields[group] = _index(rows.whereType<Map>(), (r) => r['rawHex']);
    }
  }

  final captured = <Object, Map>{};
  final cities = <String, Set<String>>{};
  void rememberCity(Object? code, Object? display) {
    if (code is! String || display is! Map) return;
    final name = display['cityName'];
    if (name is String && name.trim().isNotEmpty) {
      (cities[code] ??= {}).add(name);
    }
  }

  final records = <TUnionProcessRecord>[];
  for (final row in capturedProcessRows(
    decoded?['processRecords'],
    () => snapshot?.rawEvidence ?? const [],
  )) {
    final hex = _key(row.rawHex)!;
    final bytes = [
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];
    final group = switch ((row.sfi, row.number)) {
      (0x1A, 0 || 1) => 'rails',
      (0x1A, 2) => 'buses',
      (0x1E, > 0) => 'cycle',
      _ => null,
    };
    final payload = TUnionProcessParser.recordPayload(
      bytes,
      bus: group == 'buses',
    );
    final key = _key(hexBytes(payload));
    // A whole-file fallback can carry a rail prefix. Only the original
    // capture can confirm that interpretation, never infer a bus boundary.
    final source = railSources[key];
    final matchesRail = railSources.containsKey(key)
        ? source != null &&
              source['sfi'] == row.sfi &&
              source['recordNumber'] == row.number
        : row.number == 1;
    var rail = group == 'rails' && matchesRail ? rails[key] : null;
    if (rail != null &&
        rail.entryTime == null &&
        rail.exitTime == null &&
        TUnionProcessParser.isEmptyRailApplication(payload)) {
      rail = TransitRecord(
        statusCode: rail.statusCode,
        issuerCustom: rail.issuerCustom,
        rawHex: rail.rawHex,
      );
    }
    var bus = group == 'buses' ? buses[key] : null;
    if (bus != null &&
        (bus.transactionAmountFen != null || bus.mileage != null) &&
        TUnionProcessParser.isBusTailOnly(payload)) {
      bus = null;
    }
    final trip = group == 'cycle' ? cycles[key] : null;
    final record = trip ?? rail ?? bus;
    final data = fields[group]?[key];
    if (record != null && data != null) {
      captured[record] = data;
      final display = data['capturedDisplay'];
      if (display is Map) {
        rememberCity(data['cityCode'], display);
        for (final side in ['entry', 'exit']) {
          rememberCity(data['${side}CityCode'], display[side]);
        }
      }
    }
    records.add(
      TUnionProcessRecord(
        sfi: row.sfi,
        recordNumber: row.number,
        recordName: row.number == 0 ? '整体数据（未能按记录序号切分）' : '记录 ${row.number}',
        recordNumberIsReliable: row.reliable,
        raw: bytes,
        trip: trip,
        railTransit: rail,
        busTransit: bus,
      ),
    );
  }

  String? clock(Object record, String key) {
    final data = captured[record];
    final clocks = data?['capturedTimes'];
    if (clocks is! Map) return null;
    return readCapturedArchiveTime(
      clocks[key],
      data?[key],
    )?.text.substring(0, 19).replaceAll(RegExp(r'\D'), '');
  }

  final context = snapshot?.context;
  final currency = switch ((context?.currencyCode, context?.minorUnitDigits)) {
    ('CNY', 2) => Currency.cny,
    ('HKD', 2) => Currency.hkd,
    ('MOP', 2) => Currency.mop,
    _ => const Currency(code: '', symbol: '', unit: '未知'),
  };
  return (
    records: records,
    values: ExpertValues(
      currency: currency,
      cityNameOf: (code) => cities[code]?.singleOrNull,
      capturedClock: clock,
      balanceDisplay: ShanghaiBalanceDisplay.forCard(
        includeShanghaiOverdraft: includeShanghaiOverdraft,
        parserId: context?.systemId,
        applicationId: context?.applicationId,
        cardType: context?.displayCardType,
        currencyCode: currency.code,
      ),
    ),
  );
}
