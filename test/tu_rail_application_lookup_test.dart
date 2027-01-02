import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_application_display.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/reference_controller.dart';
import 'support/tu_scenario.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const city = '2900';
  const rows = [
    ('3114', 'M0.I.a', 'bus', '', '公交别名'),
    ('0000000000003115', 'M0.S.c', 'brt', '', '快速公交站'),
    ('290000010099', 'M0.S.c', 'bus', '88路', '公交站'),
    ('2233', 'M0.I.a', 'brt', '2路', ''),
    ('3116', 'M0.i1.a', 'metro', '5号线', '甲站'),
    ('3116', 'M0.i1.a', 'metro', '5号线', '乙站'),
    ('3117', 'M0.I.a', 'bus', '8路', '公交别名'),
    ('3117', 'M0.i1.a', 'tram', '8号线', '有轨站'),
    ('3118', '', '', '旧线', '旧站'),
    ('3119', 'M0.i1.a', 'light_rail', '7支线', '轻轨站'),
    ('3120', 'M0.i1.a', 'intercity_rail', '7号线', '城际站'),
    ('3901', 'M0.i1.a', 'metro', '9号线', '原站名'),
    ('290000100100', 'M0.i0.a', 'metro', '10号线', '十号线站'),
    ('290000100200', 'M0.i0.a', 'metro', 'S10号线', '市域站'),
    ('3916', 'M0.i1.a', 'metro', '16号线', '十六号线站'),
  ];
  late ReferenceDataController controller;
  setUpAll(() async {
    controller = await openTestReference(
      'trafarch-rail-1a-',
      () => stationScenario((data) {
        for (final (key, field, kind, line, station) in rows) {
          data.add(city, key, field, line, station, kind: kind);
        }
      }),
    );
    expect(controller.knowledge!.loadIssues, isEmpty);
  });

  final memory = KnowledgeBase.fromJsonStrings(
    stationCodes: StationCodeTable.fromDatasets([
      for (final (key, field, kind, line, station) in rows)
        StationDataset(
          file: 'synthetic',
          cityCode: city,
          kind: kind.isEmpty ? 'mixed' : kind,
          codes: {
            key: StationCodeEntry(
              code: key,
              sourceField: field,
              line: line,
              station: station,
            ),
          },
        ),
    ]),
  );

  for (final live in [false, true]) {
    Map capture({String? station, int? line}) {
      final display = captureRailApplicationDisplay(
        live ? controller.knowledge! : memory,
        TransitRecord(
          statusCode: 1,
          entryCityCode: city,
          entryStationId: station,
          entryLineCode: line,
        ),
      );
      return display['entry'] as Map? ?? const {};
    }

    for (final suffix in ['3114', '3115', '3116']) {
      test('1A 不捕获公交站或歧义站名 $suffix live=$live', () {
        final entry = capture(station: '000000000000$suffix');
        expect(entry['station'], isNull);
        expect(entry['line'], isNull);
      });
    }

    // 0x10 has conflicting line fragments. Its decimal spelling (16) alone
    // cannot settle that conflict even though a unique 16号线 exists.
    for (final line in [1, 2, 7, 0x10]) {
      test('1A 线路片段与数字索引都不采纳公交或歧义线路 $line live=$live', () {
        expect(capture(line: line)['line'], isNull);
      });
    }

    test('1A 保留旧键和混合来源中的唯一轨道名称 live=$live', () {
      expect(capture(station: '0000000000003118')['station'], '旧站');
      expect(capture(station: '0000000000003119')['station'], '轻轨站');
      expect(capture(station: '0000000000003120')['station'], '城际站');
      expect(capture(station: '0000000000003117')['station'], '有轨站');
      expect(capture(line: 8)['line'], '8号线');
      expect(capture(line: 5)['line'], '5号线');
    });
  }

  test('旧混合表仅靠类型列标明公交时也不能成为 1A 轨道完整键', () {
    final legacy = KnowledgeBase.fromJsonStrings(
      stationCodes: StationCodeTable.fromDatasets(const [
        StationDataset(
          file: 'legacy',
          cityCode: city,
          codes: {
            '290000010012': StationCodeEntry(
              code: '290000010012',
              type: '公交',
              line: '1路',
              station: '公交站',
            ),
          },
        ),
      ]),
    );
    final captured = captureRailApplicationDisplay(
      legacy,
      const TransitRecord(
        statusCode: 1,
        entryCityCode: city,
        entryStationId: '0000000000000012',
        entryLineCode: 1,
      ),
    );
    expect(captured, isEmpty);
  });

  test('控制器保留轨道站点的歧义及来源，不把公交别名当作站名', () {
    StationMatch match(String id) =>
        controller.resolveStationMatch(city, '000000000000$id');
    expect(match('3114').confidence, StationMatchConfidence.unmatched);
    expect(match('3115').confidence, StationMatchConfidence.unmatched);
    final conflict = match('3116');
    expect(conflict.confidence, StationMatchConfidence.ambiguous);
    expect(
      conflict.candidates.map((e) => e.station),
      unorderedEquals(['甲站', '乙站']),
    );
    expect(match('3117').stationName, '有轨站');
    expect(match('3118').stationName, '旧站');
  });

  test('轨道线路查询与通用终端线路查询互不污染', () {
    final table = controller.knowledge!.stationCodes;
    expect(table.lookupLineName(cityCode: city, rawLineCode: '2'), '2路');
    expect(controller.resolveLineName(city, '2'), isNull);
    expect(controller.resolveLineName(city, '1'), isNull);
    expect(controller.resolveLineName(city, '7'), isNull);
    expect(controller.resolveLineName(city, '8'), '8号线');
    expect(
      table.matchTuLineByCardValue(cityCode: city, rawLineCode: '1').lineName,
      '88路',
    );
  });

  test('用户站名覆盖保留原始来源，更新后重新核对数字线路名', () {
    expect(controller.resolveLineName(city, '9'), '9号线');
    final repository = controller.knowledge!.tuStations!;
    repository.upsertOverride(
      regionCode: city,
      sourceKey: '3901',
      sourceField: 'M0.i1.a',
      stationName: '自定站',
      lineName: '9支线',
      transportType: 'metro',
    );
    final match = controller.resolveStationMatch(city, '0000000000003901');
    expect(match.entry?.userOverride, isTrue);
    expect(match.entry?.sourceField, 'M0.i1.a');
    expect(match.entry?.rawValueJson, '["","9号线","原站名"]');
    expect(match.stationName, '自定站');
    expect(controller.resolveLineName(city, '9'), '9支线');
  });
}
