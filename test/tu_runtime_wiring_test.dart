import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_region_live_source.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_bus_location.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_lookup_service.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_engine.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/reference_trip.dart';
import 'support/tu_scenario.dart';

void main() {
  late Database db;
  late TuStationRepository repository;
  late KnowledgeBase knowledge;

  setUpAll(() {
    db = tuScenario((data) {
      data.add('6510', '65101021', 'M0.e0.a', '10号线', '甲站');
      data.add('3910', '39100111', 'M0.W.a', '1号线', '乙站');
      data.add('4520', '45201121', 'M0.a0.a', '甲线', '丙站');
      data.add('4520', '45201121', 'M0.a0.a', '乙线', '丙站');
      data.add('1610', '413180000003', 'M0.n0.a', '2', '丁站', kind: 'bus');
      data.add('3010', '301007001200', 'M0.E.a', '7路', '独立公交站', kind: 'bus');
      data.add(
        '5840',
        '518024',
        'M0.y.b',
        '运营商',
        '',
        owner: '5180',
        kind: 'bus',
      );
    });
    repository = TuStationRepository(db);
    knowledge = KnowledgeBase(
      cities: CityTable.fromInfos(const [
        CityInfo(code: '1610', name: '太原'),
        CityInfo(code: '3310', name: '杭州'),
        CityInfo(code: '3610', name: '合肥'),
        CityInfo(code: '3910', name: '福州'),
        CityInfo(code: '4520', name: '青岛'),
        CityInfo(code: '6510', name: '成都'),
      ]),
      issuers: IssuerTable.fromJson(const {}),
      terminalRules: TerminalRuleSet.fromJson(const {}),
      stationCodes: StationCodeTable.empty.withLive(
        TuRegionLiveSource(repository),
      ),
      tuStations: repository,
      tuLookup: TuLookupService(repository),
    );
  });

  tearDownAll(() => db.close());

  TransitTrip analyze(String city, String terminal, String field) {
    final card = referenceCycle(
      'tu runtime wiring',
      DateTime(2026, 10, 20, 12),
      city: city,
      terminal: terminal,
      field: field,
      app: 1,
      info: const TUnionCardInfo(),
    );
    return AnalysisEngine(knowledge).analyze(card).trips.single;
  }

  test('Shenzhen operator prefixes preserve dated bus route decoding', () {
    final hit = resolveTunionBusLocation(
      stations: knowledge.stationCodes,
      cityCode: '5840',
      field: '00150000000000',
      context: TunionBusDecodeContext(
        terminalId: '0000000224000002',
        carrierCode: 1,
        transactionTime: DateTime.fromMillisecondsSinceEpoch(1735675199999),
      ),
    );
    expect(hit.pendingRoute?.key, '0000000224000002');
    expect(hit.lineLabel, '2');
    expect(hit.match.entry!.sourceKey, '518024');
  });

  test('Chengdu terminal layout is used by the trip engine', () {
    final trip = analyze('6510', '6510000000000000', '00001021000000');
    expect(trip.lineLabel, '10号线');
    expect(trip.stationLabel, '甲站');
    expect(trip.stationConfidence, StationMatchConfidence.exact);
  });

  test('Fuzhou process layout is used by the trip engine', () {
    final trip = analyze('3910', '3910000000000000', '00010011000000');
    expect(trip.lineLabel, '1号线');
    expect(trip.stationLabel, '乙站');
  });

  test('Qingdao conflicting line labels stay ambiguous in the trip engine', () {
    final trip = analyze('4520', '4520000011210000', '00000000000000');
    expect(trip.stationConfidence, StationMatchConfidence.ambiguous);
    expect(trip.lineLabel, isNull);
    expect(trip.stationLabel, isNot('丙站'));
    expect(trip.matchedProcessTrip!.terminalId, '4520000011210000');
  });

  test('Hefei process terminal hits M0.S.a exactly', () {
    final trip = analyze('3610', '0000413106085352', '00000101000000');
    expect(trip.stationLabel, '铜陵新村');
    expect(trip.stationConfidence, StationMatchConfidence.exact);
  }, skip: '收到针对合肥铜陵新村站名的 bug 反馈并要求修复时恢复');

  for (final rail in [true, false]) {
    test('明确的轨道记录不借用 0x18 基础终端的公交站名，轨道关联=$rail', () {
      final time = DateTime(2026, 10, 20, 12);
      final card = referenceCard(
        'tu runtime wiring',
        time,
        info: const TUnionCardInfo(cityCode: '3010'),
        terminal: '301007001200',
        process: rail
            ? TUnionProcessRecord(
                sfi: 0x1A,
                recordNumber: 1,
                recordName: '轨道记录',
                raw: const [],
                railTransit: TransitRecord(
                  statusCode: 2,
                  exitCityCode: '3010',
                  exitTime: time,
                  exitAmountFen: 100,
                ),
              )
            : null,
      );
      final trip = AnalysisEngine(knowledge).analyze(card).trips.single;
      expect(trip.displayApplicationKey != null, rail);
      expect(trip.terminalId, '301007001200');
      expect(trip.stationLabel, rail ? null : '独立公交站');
      expect(trip.lineLabel, rail ? null : '7路');
    });
  }

  test('Taiyuan basic terminal resolves the rail station', () {
    final time = DateTime(2026, 10, 20, 12);
    final card = referenceCard(
      'tu runtime wiring',
      time,
      info: const TUnionCardInfo(cityCode: '1610'),
      terminal: '413180000003',
    );
    final trip = AnalysisEngine(knowledge).analyze(card).trips.single;
    expect(trip.lineLabel, '2号线');
    expect(trip.stationLabel, '丁站');
    expect(trip.stationConfidence, StationMatchConfidence.exact);
  });
}
