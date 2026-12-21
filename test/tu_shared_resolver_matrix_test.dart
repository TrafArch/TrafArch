import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_region_live_source.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_cycle_station_resolver.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_lookup_service.dart';

import 'support/tu_scenario.dart';

// Minimal parser inputs exercise byte order, source namespaces, leading
// zeros and fallback boundaries without checking a particular data release.
void main() {
  late Database db;
  late TuStationRepository repository;
  late TuLookupService lookup;
  late StationCodeTable stations;

  setUpAll(() {
    db = tuScenario((data) {
      for (final v in _vectors) {
        data.add(v.city, v.key, v.source, v.line, v.station);
      }
    });
    repository = TuStationRepository(db);
    lookup = TuLookupService(repository);
    stations = StationCodeTable.empty.withLive(TuRegionLiveSource(repository));
  });
  tearDownAll(() => db.close());

  StationMatch resolve(_Vector vector, {String? field, int? appType = 1}) =>
      resolveTuCycleStation(
        stations: stations,
        lookup: lookup,
        cityCode: vector.city,
        field: field ?? vector.field,
        terminalId: vector.terminal,
        appType: appType,
      );

  for (final vector in _vectors) {
    test(
      'shared TU resolver ${vector.city}/${vector.key} preserves station and source',
      () {
        final rawValue = jsonEncode(['', vector.line, vector.station]);
        // The final byte is reserved. Querying the six-byte form must retain
        // the same source key, including zeros and hexadecimal letters.
        for (final field in [vector.field, vector.field.substring(0, 12)]) {
          final match = resolve(vector, field: field);
          final reason = '${vector.city}/$field/${vector.terminal}';
          expect(
            match.confidence,
            StationMatchConfidence.exact,
            reason: reason,
          );
          expect(match.lineName, vector.line, reason: reason);
          expect(match.stationName, vector.station, reason: reason);
          expect(match.entry?.system, 'tu', reason: reason);
          expect(match.entry?.sourceKey, vector.key, reason: reason);
          expect(match.entry?.sourceField, vector.source, reason: reason);
          expect(match.entry?.rawValueJson, rawValue, reason: reason);
          expect(match.candidates.map((entry) => entry.sourceKey).toSet(), {
            vector.key,
          }, reason: reason);
          expect(
            match.evidence.any(
              (entry) =>
                  entry.sourceKey == vector.key &&
                  entry.sourceField == vector.source &&
                  entry.rawValueJson == rawValue,
            ),
            isTrue,
            reason: reason,
          );
        }
        expect(repository.queryIssue, isNull);
      },
    );
  }

  test(
    'shared TU resolver gives identical raw fields independent city meanings',
    () {
      const field = '00010101000000';
      final hefei = resolve(_vectors[0], field: field);
      final guiyang = resolve(_vectors[1], field: field);
      expect(hefei.stationName, '甲站');
      expect(hefei.entry?.sourceKey, '361000010101');
      expect(hefei.entry?.sourceField, 'M0.W.a');
      expect(guiyang.stationName, '乙站');
      expect(guiyang.entry?.sourceKey, '70100101');
      expect(guiyang.entry?.sourceField, 'M0.e0.a');
    },
  );

  test(
    'shared TU resolver cannot borrow stations for missing or unknown cities',
    () {
      for (final city in <String?>[null, '', '0000', 'FFFF', '9999', '112']) {
        for (final vector in _vectors) {
          final match = resolveTuCycleStation(
            stations: stations,
            lookup: lookup,
            cityCode: city,
            field: vector.field,
            terminalId: vector.terminal,
            appType: 1,
          );
          expect(match.isUnmatched, isTrue, reason: '$city/${vector.field}');
          expect(match.lineName, isNull);
          expect(match.stationName, isNull);
          expect(match.candidates, isEmpty);
        }
      }
      expect(repository.queryIssue, isNull);
    },
  );

  test(
    'shared TU resolver rejects bus and unknown industry rail fallbacks',
    () {
      // These cities have no Beijing industry-00 exception. Even the exact
      // terminal must not bypass the application classification gate.
      for (final vector in _vectors) {
        for (final appType in <int?>[null, 0, 2, 0xFE]) {
          final match = resolve(vector, appType: appType);
          expect(
            match.isUnmatched,
            isTrue,
            reason: '${vector.city}/${vector.field}/$appType',
          );
          expect(match.stationName, isNull);
          expect(match.candidates, isEmpty);
        }
      }
      expect(repository.queryIssue, isNull);
    },
  );
}

class _Vector {
  const _Vector(
    this.city,
    this.field,
    this.key,
    this.source,
    this.line,
    this.station, {
    this.terminal,
  });

  final String city;
  final String field;
  final String key;
  final String source;
  final String line;
  final String station;
  final String? terminal;
}

const _vectors = [
  _Vector('3610', '00010101000000', '361000010101', 'M0.W.a', '1号线', '甲站'),
  _Vector('7010', '00010101000000', '70100101', 'M0.e0.a', '1号线', '乙站'),
  _Vector('2210', '000A0403000000', '2210000A0403', 'M0.i0.a', '10号线', '丙站'),
  _Vector(
    '7910',
    '00000000000000',
    '79100001000A',
    'M0.e0.a',
    '甲线',
    '丁站',
    terminal: '7910000001100000',
  ),
  _Vector('5810', '00180001FFFF00', '581000180001', 'M0.a0.a', '乙线', '戊站'),
];
