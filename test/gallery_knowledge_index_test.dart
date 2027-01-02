import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_lookup_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_knowledge_index.dart';

import 'support/online_reference_fixture.dart';
import 'support/reference_storage.dart';
import 'support/test_database.dart' show MissingTestAssets;
import 'support/tu_scenario.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('knowledge-index-');
    addTearDown(() => directory.delete(recursive: true));
  });

  String package(String name, List<int> bytes) =>
      (File.fromUri(directory.uri.resolve(name))..writeAsBytesSync(bytes)).path;

  for (final view in [null, ...CuView.values]) {
    test('CU 不同城市复用站点 ID 时，终端编码只归属本市站点 ${view ?? '完整视图'}', () async {
      setSupportPath((_) async => directory.path);
      addTearDown(() => setSupportPath(null));
      final controller = testReferences(MissingTestAssets());
      final bytes = cuFixture(
        view: view,
        addRows: (db) => db.execute('''
          INSERT INTO regions VALUES (2,'3000','3000','乙市','station_lookup',1);
          INSERT INTO station_lookup (region_code,match_key,match_mode,
            required_transaction_type,priority,station_id,transport_type,
            line_name,station_name,source_field,source_key)
            VALUES ('3000','300011023400','exact',-1,1,1,'metro',
              '乙线','乙站','乙来源','30001102');
          INSERT INTO station_registry SELECT region_code,station_id FROM station_lookup;
          INSERT INTO terminal_index VALUES ('3000','300011023400','exact',-1,1,1);
        '''),
      );
      await installStations(controller, 'CU', 1, bytes);
      final index = await GalleryKnowledgeIndex.loadPaths(
        controller.knowledge!.packagePaths,
      );
      List<(String, String, String?)> hits(String key) => index
          .search(key)[GalleryKnowledgeKind.code]!
          .map((hit) => (hit.city.code, hit.station!.name, hit.source))
          .toList();
      expect(hits('300011023400'), [('3000', '乙站', '乙来源')]);
      expect(hits('200011023400'), [('2000', '测试站', 'M0.B.b')]);
    });
  }

  group('TU 线路前缀', () {
    late TuLookupService lookup;
    late GalleryKnowledgeIndex index;
    const extra = ['轨道', '附加列线路', '', '附加值', 7];
    setUp(() async {
      setSupportPath((_) async => directory.path);
      addTearDown(() => setSupportPath(null));
      final controller = testReferences(MissingTestAssets());
      final fixture = stationScenario((data) {
        data.add('1000', '10000A', 'M0.i0.a', '同码线', '同码站');
        for (final (key, value) in [
          ('100008', extra),
          ('100009', [null, '类型损坏', '']),
          ('10000A', ['轨道', '同码线', '', '附加值']),
          ('10000B', ['轨道', '站点记录', '非空站名', '附加值']),
          ('10000C', ['轨道', '站名损坏', null]),
          ('10000D', ['轨道', 5, '']),
        ]) {
          data.prefixes.add({
            'source_field': 'M0.i0.a',
            'source_key': key,
            'raw_value': value,
          });
        }
      });
      await installStations(controller, 'TU', 1, fixture.tu);
      final active = controller.knowledge!;
      lookup = active.tuLookup!;
      index = await GalleryKnowledgeIndex.loadPaths(active.packagePaths);
    });

    test('附加列保留在原文中，线路名、完整前缀与本地原码都可查', () {
      final read = lookup.resolveRailKey(city: '1000', key: '1000080012');
      expect(read.lineName, '附加列线路');
      expect(jsonDecode(read.entry!.rawValueJson!), extra);
      expect(index.search('附加列线路')[GalleryKnowledgeKind.line], hasLength(1));
      for (final key in ['100008', '08']) {
        final hit = index.search(key)[GalleryKnowledgeKind.code]!.single;
        expect(hit.line!.name, '附加列线路');
        expect(hit.source, 'M0.i0.a');
        expect(hit.code, key);
        expect(hit.station, isNull);
      }
    });

    test('前三项类型损坏时读卡和搜索均忽略该项，带站名的记录不当成线路前缀', () {
      for (final key in ['100009', '10000C', '10000D']) {
        expect(
          lookup.resolveRailKey(city: '1000', key: key).isUnmatched,
          isTrue,
        );
        expect(index.search(key), isEmpty);
      }
      expect(index.search('类型损坏'), isEmpty);
      expect(index.search('站点记录')[GalleryKnowledgeKind.line], isNull);
    });

    test('同键站点与线路分别保留，不能消除读卡歧义或伪造站点', () {
      final read = lookup.resolveRailKey(city: '1000', key: '10000A');
      expect(read.confidence, StationMatchConfidence.ambiguous);
      expect(read.stationName, isNull);
      final codes = index.search('10000A')[GalleryKnowledgeKind.code]!;
      expect(
        codes.map((hit) => hit.station?.name),
        unorderedEquals(['同码站', null]),
      );
      expect(index.search('同码站')[GalleryKnowledgeKind.station], hasLength(1));
      expect(index.search('同码线')[GalleryKnowledgeKind.line], hasLength(1));
    });
  });

  test('浏览索引跳过不展示的原始字段，精简表仍保留原码和来源', () async {
    final path = File.fromUri(directory.uri.resolve('compact.sqlite')).path;
    final db = sqlite3.open(path);
    try {
      db.execute('''
        CREATE TABLE regions(region_id INTEGER, region_code TEXT,
          region_name TEXT, province TEXT);
        INSERT INTO regions VALUES (1,'0900','测试城','测试省');
        CREATE TABLE records(station_id INTEGER, station_name TEXT);
        INSERT INTO records VALUES (2,'乙站'), (1,'甲站');
        CREATE VIEW all_records AS
          SELECT 1 AS region_id, station_id, '测试线路' AS line_name,
            station_name, '00aB' AS source_key, '原字段' AS source_field,
            abs(-9223372036854775808) AS raw_value_json
          FROM records;
      ''');
    } finally {
      db.close();
    }
    // 在合成视图中，只有读入无关的 raw_value_json 列才会触发整数溢出。
    final index = await GalleryKnowledgeIndex.loadPaths({'TU': path});
    final codes = index.search('００ＡＢ')[GalleryKnowledgeKind.code]!;
    expect(codes.map((hit) => hit.station!.name), ['甲站', '乙站']);
    expect(codes.map((hit) => hit.source), everyElement('原字段'));
    expect(codes.map((hit) => hit.code), everyElement('00aB'));
  });

  test('精确编码优先，同级前缀按原顺序，名称子串和线路别名仍可命中', () {
    final fixture = stationScenario((data) {
      data.city('0900', '零号城');
      data.add('0900', '00ab9', '来源一', '支线', '起点');
      data.add('0900', '00AB', '来源二', '支线', '换乘');
      data.add('0900', '00ab2', '来源三', '环线', '换乘');
      data.add('0900', '00ＡＢ', '来源四', '环线', '终点');
      data.add('0900', '900ab', '来源五', '含00ab的线路', '末站');
      data.add('0900', '00', '来源六', '支线', '');
    });
    final index = GalleryKnowledgeIndex.fromPaths({
      'TU': package('search.sqlite', fixture.tu),
    });
    List<String> matches(String query) => index
        .search(query)[GalleryKnowledgeKind.code]!
        .map((hit) => hit.code!)
        .toList();
    expect(matches('  ００Ａｂ '), ['00AB', '00ＡＢ', '00ab9', '00ab2']);
    expect(matches('0'), ['00ab9', '00AB', '00ab2', '00ＡＢ', '00']);
    expect(matches('00'), ['00', '00ab9', '00AB', '00ab2', '00ＡＢ']);
    expect(matches('00ab2'), ['00ab2']);
    expect(index.search('ab')[GalleryKnowledgeKind.code], isNull);
    expect(
      index.search('ab')[GalleryKnowledgeKind.line]!.single.title,
      '含00ab的线路',
    );
    expect(index.search('00')[GalleryKnowledgeKind.line]!.last.title, '支线');
    expect(index.search('换乘')[GalleryKnowledgeKind.station], hasLength(2));
  });

  test('各体系共用索引内的概况，同名站点只在同城去重，线路与原码全部保留', () async {
    final fixture = stationScenario((data) {
      data.add('1000', 'A11', '来源', '甲线', '换乘');
      data.add('1000', 'A12', '来源', '乙线', '换乘');
      data.add('1000', 'A13', '来源', '丙线', '途中');
      data.add('1000', 'A14', '来源', '丁线', '末站');
      data.add('2000', 'B11', '来源', '甲线', '换乘');
    });
    final index = await GalleryKnowledgeIndex.loadPaths({
      'TU': package('tu.sqlite', fixture.tu),
      'CU': package('cu.sqlite', fixture.cu),
    });
    final tu = index.overview('TU');
    expect(tu, same(index.overview('TU')));
    expect(tu.cities.map((city) => city.code), ['1000', '2000']);
    expect(() => tu.cities.clear(), throwsUnsupportedError);
    expect(tu.lineCount, 5);
    expect(tu.stationCount, 4);
    final first = GalleryKnowledgeCityView.fromCity(tu.cities.first);
    expect(first.lineCount, 4);
    expect(first.stationCount, 3);
    expect(first.lines.last.stationCount, 1);
    expect(first.lines.last.stations.single.codes, ['A14']);
    expect(
      index.search('A14')[GalleryKnowledgeKind.code]!.single.city,
      same(tu.cities.first),
    );
    final cu = index.overview('CU');
    expect(cu.cities.map((city) => city.code), ['1000', '2000']);
    expect(cu.lineCount, 2);
    expect(cu.stationCount, 1);
    expect(
      GalleryKnowledgeCityView.fromCity(cu.cities.first).stationCount,
      isNull,
    );
    expect(GalleryKnowledgeIndex.fromPaths({}).overview('CU').cities, isEmpty);
  });

  test('同一资料包复用线路与站点，声明数变化和新资料包不沿用旧值', () {
    final fixture = stationScenario((data) {
      data.city('0900', '测试城');
      data.add('0900', 'A01', '来源一', '10号线', '换乘');
      data.add('0900', 'A01', '来源二', '10号线', '换乘');
      data.add('0900', 'A02', '来源三', '10号线', '换乘');
      data.add('0900', 'B01', '来源一', '2号线', '换乘');
      data.add('0900', 'B02', '来源一', '2号线', '终点');
    });
    final index = GalleryKnowledgeIndex.fromPaths({
      'TU': package('first.sqlite', fixture.tu),
    });
    final city = index.cities.single;
    final first = GalleryKnowledgeCityView.fromCity(city);
    expect(first.stationCount, 2);
    expect(first.lineCount, 2);
    expect(first.codeCount, 5);
    expect(first.lines.map((line) => line.name), ['2号线', '10号线']);
    expect(first.lines.last.stations.single.codes, ['A01', 'A02']);
    index.applyDeclaredLineCounts({
      'tu': {'0900': 12},
    });
    final second = GalleryKnowledgeCityView.fromCity(city);
    expect(second.lineCount, 12);
    expect(first.lineCount, 2);
    expect(second.lines, same(first.lines));
    expect(second.lines.first.stations, same(first.lines.first.stations));
    expect(() => second.lines.first.stations.clear(), throwsUnsupportedError);
    expect(
      () => second.lines.last.stations.single.codes.clear(),
      throwsUnsupportedError,
    );

    final next = stationScenario((data) {
      data.city('0900', '更新测试城');
      data.add('0900', 'C01', '新来源', '2号线', '新站');
    });
    final updated = GalleryKnowledgeIndex.fromPaths({
      'TU': package('second.sqlite', next.tu),
    });
    final fresh = GalleryKnowledgeCityView.fromCity(updated.cities.single);
    expect(fresh.stationCount, 1);
    expect(fresh.lineCount, 1);
    expect(fresh.lines.single.stations.single.codes, ['C01']);
    expect(updated.search('A01'), isEmpty);
  });
}
