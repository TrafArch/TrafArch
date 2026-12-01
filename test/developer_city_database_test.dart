import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_application_display.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_region_live_source.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_bus_location.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_lookup_service.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_record_context.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

// Expectations are frozen from the supplied developer database, independently
// of the published assets. This verifies data retention and query reachability;
// it does not claim that every key has a verified physical-card field layout.
void main() {
  late Database tu;
  late TuStationRepository repository;
  late List<Map<String, dynamic>> rows;

  setUpAll(() {
    tu = sqlite3.open(
      'assets/data/TrafArch_Database_TU.sqlite',
      mode: OpenMode.readOnly,
    );
    repository = TuStationRepository(tu);
    final fixture = jsonDecode(
      File('test/fixtures/developer_tu_city_rows.json').readAsStringSync(),
    );
    rows = ((fixture is Map ? fixture['rows'] : fixture) as List)
        .cast<Map<String, dynamic>>();
  });
  tearDownAll(() => tu.close());

  test(
    'conflicting developer keys do not silently replace complete locations',
    () {
      final lookup = TuLookupService(repository);
      final tianjin = lookup.resolveCycle(
        city: '1121',
        field: '00060032000000',
        appType: 1,
      );
      expect(tianjin.stationName, '黑牛城道');
      expect(tianjin.entry?.sourceKey, '112100060032');
      expect(
        repository
            .findStations(regionCode: '1121', sourceKey: '00060032')
            .map((r) => r.stationName),
        contains('医大二院'),
      );
      final dongguan = lookup.resolveCycle(
        city: '6020',
        field: '00020208000000',
        appType: 1,
      );
      expect(dongguan.confidence, StationMatchConfidence.ambiguous);
      expect(
        dongguan.candidates.map((r) => r.station).toSet(),
        containsAll(['鸿福路', '市民中心']),
      );
    },
  );

  test('both published protocols contain no shared community table', () {
    for (final protocol in ['TU', 'CU']) {
      final db = sqlite3.open(
        'assets/data/TrafArch_Database_$protocol.sqlite',
        mode: OpenMode.readOnly,
      );
      try {
        expect(
          db.select(
            "SELECT name FROM sqlite_master WHERE name LIKE 'community_%'",
          ),
          isEmpty,
        );
        expect(db.select('PRAGMA integrity_check').single.values, ['ok']);
        expect(db.select('PRAGMA foreign_key_check'), isEmpty);
      } finally {
        db.close();
      }
    }
  });

  test('all 427 developer additions remain in their owning city tables', () {
    expect(rows, hasLength(427));
    for (final expected in rows) {
      final city = expected['city'] as String;
      final table = expected['table'] as String;
      final key = expected['source_key'] as String;
      final source = expected['source_field'] as String;
      final reason = '$city/$source/$key';
      expect(repository.findRegion(regionCode: city)?.tableName, table);
      final found = repository
          .findStations(regionCode: city, sourceKey: key, sourceField: source)
          .where((r) => r.stationId == expected['station_id'])
          .toList();
      expect(found, hasLength(1), reason: reason);
      final actual = found.single;
      expect(actual.lineName, expected['line_name'], reason: reason);
      expect(actual.stationName, expected['station_name'], reason: reason);
      expect(actual.rawValueJson, expected['raw_value_json'], reason: reason);
      expect(
        tu.select(
          'SELECT station_id FROM all_records '
          'WHERE region_code=? AND station_id=? AND source_field=? AND source_key=?',
          [city, expected['station_id'], source, key],
        ),
        hasLength(1),
        reason: '$reason is visible in the original view',
      );
    }
    expect(repository.queryIssue, isNull);
  });

  test(
    'developer city counts, Xiamen Line 6 additions and deliberate Nanjing removals are retained',
    () {
      expect(
        tu.select('SELECT COUNT(*) AS c FROM all_records').single['c'],
        8136,
      );
      final xiamen = repository.findStations(
        regionCode: '3930',
        sourceField: 'M0.W.a',
        sourceKey: '39300618',
      );
      expect(xiamen, hasLength(1));
      expect(xiamen.single.stationName, '官任');
      expect(xiamen.single.lineName, '6号线');
      expect(
        tu.select(
          'SELECT COUNT(*) AS c FROM all_records '
          'WHERE region_code=? AND line_name=?',
          ['3930', '6号线'],
        ).single['c'],
        23,
      );
      expect(
        tu.select('SELECT COUNT(*) AS c FROM "region_南京_3010"').single['c'],
        273,
      );
      expect(
        tu.select(
          'SELECT station_id FROM "region_南京_3010" WHERE source_field=?',
          ['M0.E.a'],
        ),
        isEmpty,
      );
    },
  );

  test('Xiamen Line 4 resolves all twelve decimal stations in order', () {
    const names = [
      '集美软件园北',
      '后溪',
      '厦门北站',
      '官浔',
      '丙洲',
      '城场',
      '西岩',
      '洪坑',
      '前浯',
      '洞庭',
      '机场西',
      '翔安机场',
    ];
    final lookup = TuLookupService(repository);
    for (final (index, name) in names.indexed) {
      final code = '04${(index + 1).toString().padLeft(2, '0')}';
      final match = lookup.resolveCycle(
        city: '3930',
        field: '${code}0000000000',
        appType: 1,
      );
      expect(match.confidence, StationMatchConfidence.exact, reason: code);
      expect(match.stationName, name, reason: code);
      expect(match.lineName, '4号线', reason: code);
      expect(match.entry?.sourceField, 'M0.W.a');
      expect(match.entry?.sourceKey, '3930$code');
    }
    expect(
      lookup.resolveRailKey(city: '3930', key: '39300315').lineName,
      '3号线',
    );
    expect(
      lookup.resolveRailKey(city: '3930', key: '3930040A').isUnmatched,
      isTrue,
    );
  });

  test('Xiamen BRT reaches knowledge coverage and cycle display', () async {
    final live = TuRegionLiveSource(repository);
    final coverage = await live.linesForRegion('3930', 'tu');
    expect(
      coverage.singleWhere((row) => row.line == '4号线').stations,
      hasLength(12),
    );
    final brt = await live.searchEntries('3930', 'tu', 'brt');
    expect(brt, hasLength(45));
    for (final entry in brt) {
      expect(entry.line, 'BRT');
      expect(entry.kind, 'brt');
      expect(entry.sourceField, 'M0.S.c');
    }
    final stations = StationCodeTable.empty.withLiveSources([live]);
    final location = resolveTunionBusLocation(
      stations: stations,
      cityCode: '3930',
      field: '21010000000000',
    );
    expect(location.lineLabel, 'BRT');
    expect(location.stationLabel, '第一码头');
    expect(location.match.entry?.sourceKey, '39302101');
    expect(location.match.entry?.rawValueJson, '["","","第一码头"]');

    final cycle = TUnionTripRecord(
      typeCode: 6,
      terminalId: '0000000000000001',
      appTypeCode: 0x0D,
      lineStationCode: '21010000000000',
      amountFen: 200,
      balanceFen: 1000,
      time: DateTime(2026, 11, 29),
      cityCode: '3930',
    );
    expect(busContextForCycle(cycle).carrierCode, 13);
    expect(busContextForCycle(cycle).routeFallbackAllowed, isFalse);
    final knowledge = KnowledgeBase.fromJsonStrings(stationCodes: stations);
    final display = captureProcessDisplay(knowledge, cycle);
    expect(display['line'], 'BRT');
    expect(display['station'], '第一码头');
  });

  test('Beijing suburban railway resolves the Tielu station code', () {
    final match = TuLookupService(repository).resolveCycle(
      city: '1000',
      field: '55001600000000',
      appType: 0x0E,
    );
    expect(match.confidence, StationMatchConfidence.exact);
    expect(match.lineName, '城市副中心线');
    expect(match.stationName, '铁路');
    expect(match.entry?.sourceKey, '1000550016');
    expect(match.entry?.sourceField, 'M0.i0.a');
    expect(match.entry?.rawValueJson, '["","城市副中心线","铁路"]');
  });

  test('Chengdu additions resolve each supplied code in station order', () {
    const sections = [
      ('02', 53, '龙泉驿火车站 大面铺 连山坡 界牌 书房 龙平路 龙泉驿'),
      ('10', 18, '武侯祠 高升桥 红牌楼'),
      (
        '13',
        21,
        '龙安 龙华寺 三圣花乡 幸福梅林 娇子立交 四川师大 净居寺 三官堂 九眼桥 新南门 华西坝 '
            '文翁石室 小南街 青羊宫 杜甫草堂 光华村 东坡路 万寿桥 培风 万家湾 瓦窑滩',
      ),
      (
        '17',
        30,
        '阳公桥 龙爪堰 清水河大桥 浣花里 省骨科医院 小南街 人民公园 西大街 城隍庙 红星桥 '
            '建设北路 踏水桥 二仙桥 机车厂 人民塘 航天路 威灵 高洪',
      ),
    ];
    final lookup = TuLookupService(repository);
    for (final (line, first, stations) in sections) {
      final lineName = '${int.parse(line)}号线';
      final names = stations.split(' ');
      for (var index = 0; index < names.length; index++) {
        final localCode = '$line${first + index}';
        final key = '6510$localCode';
        final match = lookup.resolveCycle(
          city: '6510',
          field: '0000${localCode}000000',
          appType: 1,
        );
        expect(match.confidence, StationMatchConfidence.exact, reason: key);
        expect(match.lineName, lineName, reason: key);
        expect(match.stationName, names[index], reason: key);
        expect(match.entry?.sourceKey, key);
        expect(match.entry?.sourceField, 'M0.e0.a');
      }
    }

    final longquanyi = tu.select(
      'SELECT station_id,source_key FROM "region_成都_6510" '
      'WHERE line_name=? AND station_name=? ORDER BY source_key',
      ['2号线', '龙泉驿'],
    );
    expect(longquanyi.map((row) => row['source_key']), ['65100252', '65100259']);
    expect(longquanyi.map((row) => row['station_id']).toSet(), hasLength(2));

    expect(
      lookup.resolveRailKey(city: '6510', key: '6510131321').stationName,
      '龙安',
    );
    expect(repository.queryIssue, isNull);
  });

  test('Nantong line two codes resolve through the cycle lookup', () {
    const names = [
      '幸福',
      '南通火车站',
      '长岸',
      '北大街',
      '北城大桥',
      '钟秀西路',
      '和平桥',
      '体育公园',
      '易家桥',
      '文峰',
      '五一路',
      '园林路',
      '汽车东站',
      '通富北路',
      '观音山',
      '南通东站',
      '先锋',
    ];
    final lookup = TuLookupService(repository);
    for (var i = 0; i < names.length; i++) {
      final code =
          '0002${(0x15 + i).toRadixString(16).toUpperCase().padLeft(4, '0')}';
      final result = lookup.resolveCycle(
        city: '3060',
        field: '${code}000000',
        appType: 1,
      );
      expect(result.stationName, names[i], reason: code);
      expect(result.entry?.sourceKey, '3060$code');
      expect(result.entry?.line, '2号线');
    }
    expect(repository.queryIssue, isNull);
  });

  test('TU synchronization preserves the approved CU Jinan package', () {
    expect(
      sha256
          .convert(
            File('assets/data/TrafArch_Database_CU.sqlite').readAsBytesSync(),
          )
          .toString(),
      '77ba3ad4310782f7625f7b1b1f87a7bc99fee2420cf9060477b614f1580c6ed3',
    );
    final manifest = jsonDecode(
      File('assets/data/reference_manifest.json').readAsStringSync(),
    ) as Map;
    expect(manifest.keys.where((k) => '$k'.startsWith('community_')), isEmpty);
    expect(
      (manifest['sources'] as List).where(
        (s) => '${s['id']}'.startsWith('tripreader_community_'),
      ),
      isEmpty,
    );
  });
}
