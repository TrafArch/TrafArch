import 'package:transit_card_analyzer/features/reference_data/data/tu_region_live_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_engine.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_process_parser.dart';

import 'support/tu_scenario.dart';

void main() {
  late Database db;
  late StationCodeTable stations;
  late AnalysisEngine engine;
  setUp(() {
    db = tuScenario((data) {
      data.add('1000', '100004430001', 'M0.S.c', '示例快线', '示例站', kind: 'brt');
      data.add('1000', '100001000A', 'M0.i0.a', '1号线', '甲站');
      data.add('1000', '1000010004', 'M0.i0.a', '1号线', '乙站');
      data.add('1000', '10005E001B', 'M0.i0.a', '示例支线', '丙站');
    });
    stations = StationCodeTable.empty.withLiveSources([
      TuRegionLiveSource(TuStationRepository(db)),
    ]);
    engine = AnalysisEngine(
      KnowledgeBase.fromJsonStrings(stationCodes: stations),
    );
  });
  tearDown(() => db.close());

  test(
    'Beijing bus route and hexadecimal stop ordinal survive 1E annotation',
    () {
      final trip = analyze(engine, '0001000A000100', bus: true);
      expect(trip.lineLabel, '1');
      expect(trip.resolvedBusLineLabel, '1');
      expect(trip.stationLabel, '第10站');
      expect(trip.matchedProcessTrip!.lineCode, '0001');
      expect(trip.matchedProcessTrip!.stationCode, '000A');
    },
  );

  test(
    'Beijing BRT uses full 16-bit line and station codes from the lookup',
    () {
      final trip = analyze(engine, '04430001000100', bus: true);
      expect(trip.lineLabel, '示例快线');
      expect(trip.stationLabel, '示例站');
      expect(trip.stationType, 'BRT');
      expect(trip.stationConfidence, StationMatchConfidence.exact);
    },
  );

  test('bus must not reuse an identical metro code', () {
    final trip = analyze(engine, '5E001B00300000', bus: true);
    expect(trip.stationLabel, isNot('丙站'));
    expect(trip.lineLabel, isNot('示例支线'));
  });

  test(
    'Beijing metro 1A low station codes retain HEX and leading zero semantics',
    () {
      final match = stations.matchTuStationByCardId(
        rawStationId: '000000000000000A',
        cityCode: '1000',
        lineValue: 1,
      );
      expect(match.confidence, StationMatchConfidence.exact);
      expect(match.stationName, '甲站');
      expect(match.lineName, '1号线');
    },
  );

  test(
    'Beijing metro 1A low numeric station is not rejected after zero stripping',
    () {
      final match = stations.matchTuStationByCardId(
        rawStationId: '0000000000000004',
        cityCode: '1000',
        lineValue: 1,
      );
      expect(match.stationName, '乙站');
    },
  );

  test('Beijing metro 1E preserves A-F station and line keys', () {
    final trip = analyze(engine, '5E001B00300000', bus: false);
    expect(trip.lineLabel, '示例支线');
    expect(trip.stationLabel, '丙站');
  });

  test('70-wrapped 1E record decodes the same location as the raw record', () {
    final raw = cycleBytes('04430001000100', bus: true);
    final parsed = const TUnionProcessParser().parseCycleTrip([
      0x70,
      raw.length,
      ...raw,
    ]);
    expect(parsed, isNotNull);
    expect(parsed!.lineStationCode, '04430001000100');
    expect(parsed.cityCode, '1000');
  });
}

final _time = DateTime(2026, 10, 20, 8, 30);

TransitTrip analyze(AnalysisEngine engine, String field, {required bool bus}) {
  final bytes = cycleBytes(field, bus: bus);
  final cycle = const TUnionProcessParser().parseCycleTrip(bytes)!;
  return engine
      .analyze(
        ParsedCard(
          parserName: 'TU regression',
          info: const TUnionCardInfo(cityCode: '1000'),
          selectedAidHex: 'A000000632010105',
          transactions: [
            TUnionTransaction(
              sequence: 1,
              overdraftLimitFen: 0,
              amountFen: 200,
              rawType: 9,
              terminalId: '000000000001',
              time: _time,
            ),
          ],
          transitProcessRecords: [
            TUnionProcessRecord(
              sfi: 0x1E,
              recordNumber: 1,
              recordName: '循环记录 1',
              raw: bytes,
              trip: cycle,
            ),
          ],
        ),
        now: _time,
      )
      .trips
      .single;
}

List<int> cycleBytes(String field, {required bool bus}) => [
  4,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  1,
  bus ? 2 : 1,
  for (var i = 0; i < field.length; i += 2)
    int.parse(field.substring(i, i + 2), radix: 16),
  0,
  0,
  0,
  200,
  0,
  0,
  0x27,
  0x10,
  0x20,
  0x26,
  0x10,
  0x20,
  0x08,
  0x30,
  0,
  0x10,
  0,
  1,
  1,
  0x10,
  0,
  0xFF,
  0xFF,
  0xFF,
  0xFF,
  0,
  0,
  0,
  0,
  0,
  0,
];
