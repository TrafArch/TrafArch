import 'package:transit_card_analyzer/features/reference_data/data/tu_region_live_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_lookup_service.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_bus_location.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_station_repository.dart';

import 'support/reference_stations.dart';

void main() {
  late Database db;
  late TuStationRepository repo;

  const shanghai = (name: '上海', code: '2900');
  const beijing = (name: '北京', code: '1000');
  void metro(
    ({String name, String code}) city,
    int id,
    String line,
    String station,
    String field,
    String key, [
    String confidence = 'high',
  ]) {
    final (:code, :name) = city;
    db.execute(
      'INSERT INTO "region_${name}_$code" VALUES'
      "(?,'metro',?,?,?,?,?,?,?,NULL,?)",
      [id, line, station, '$name地铁', field, key, code, name, confidence],
    );
  }

  setUp(() {
    db = sqlite3.openInMemory();
    createTestRegions(db);
    createTestStations(db, 'region_上海_2900');
    createTestStations(db, 'region_北京_1000');

    db.execute(
      "INSERT INTO regions VALUES(1,'2900','上海','上海市','region_上海_2900','tu')",
    );
    db.execute(
      "INSERT INTO regions VALUES(2,'1000','北京','北京市','region_北京_1000','tu')",
    );

    // 上海：12 位 source_key，线路/站点片段右填充零
    metro(shanghai, 1, '10号线', '航中路', 'M0.i0.a', '290000100018');
    metro(shanghai, 2, '2号线', '人民广场', 'M0.i1.a', '290000200031');
    // 北京：8 位 source_key
    db.execute(
      "INSERT INTO \"region_北京_1000\" VALUES"
      "(3,'bus','1路','四惠枢纽','北京公交','M0.i0.a','10000118',"
      "'1000','北京',NULL,'high')",
    );

    TuStationRepository.ensureAppTables(db);
    repo = TuStationRepository(db, userDatabase: db);
  });

  tearDown(() {
    db.close();
  });

  group('Shenzhen compatibility terminal through real repository', () {
    const terminal = '00000002ABCDEF12';
    late TuLookupService service;
    void insert(String key, String field, String station) {
      db.execute(
        'INSERT INTO sz(transport_type,line_name,station_name,source_field,'
        'source_key,source_region_code,raw_value_json) VALUES(?,?,?,?,?,?,?)',
        [
          'bus',
          '兼容线路',
          station,
          field,
          key,
          '5180',
          '["公交","兼容线路","$station"]',
        ],
      );
      repo.invalidate();
    }

    StationMatch terminalMatch(String? city, String? terminal) =>
        service.resolveShenzhenTerminal(city: city, terminal: terminal);

    StationMatch cycle({
      String? city = '5840',
      String? id = terminal,
      int? app = 1,
    }) => service.resolveCycle(
      city: city,
      field: '00000000000000',
      terminalId: id,
      appType: app,
    );
    TunionBusLocation bus() => resolveTunionBusLocation(
      stations: StationCodeTable.empty.withLive(TuRegionLiveSource(repo)),
      cityCode: '5840',
      field: '00000000000000',
      context: const TunionBusDecodeContext(terminalId: terminal),
    );
    setUp(() {
      db.execute('CREATE TABLE sz AS SELECT * FROM "region_上海_2900" WHERE 0');
      db.execute("INSERT INTO regions VALUES(3,'5840','深圳','广东','sz','tu')");
      service = TuLookupService(repo);
      insert('5180A', 'M0.y.b', '短前缀');
      insert('5180ABCDEF', 'M0.y.b', '长前缀');
      insert('5180ABCDEF12', 'M0.S.c', '异源不可命中');
      insert('5840000000000000', 'M0.i0.a', '轨道兜底');
    });
    test(
      'longest restricted prefix preserves keys, owner and raw evidence',
      () {
        final hit = cycle();
        expect(hit.stationName, '长前缀');
        expect(hit.entry?.sourceKey, '5180ABCDEF');
        expect(hit.entry?.sourceField, 'M0.y.b');
        expect(hit.entry?.rawValueJson, '["公交","兼容线路","长前缀"]');
        expect(bus().stationLabel, '长前缀');
        expect(cycle(id: terminal.toLowerCase()).stationName, '长前缀');
        expect(
          repo.findByKey('5840', '5180ABCDEF').single.sourceRegionCode,
          '5180',
        );
        expect(repo.findByKey('5180', '5180ABCDEF'), isEmpty);
        expect(repo.findByKey('5840', '5840ABCDEF'), isEmpty);
      },
    );
    test('same longest prefix ambiguity stops shorter and broad fallbacks', () {
      insert('5180ABCDEF', 'M0.y.b', '冲突站');
      expect(cycle().confidence, StationMatchConfidence.ambiguous);
      expect(bus().match.confidence, StationMatchConfidence.ambiguous);
      expect(bus().stationLabel, isNull);
    });
    test('process exact wins before compatibility branch', () {
      insert('5840$terminal', 'M0.S.a', '过程精确');
      expect(cycle().stationName, '过程精确');
    });
    test('city, terminal length, hex and application boundaries', () {
      for (final city in [null, '5180', '5830']) {
        expect(terminalMatch(city, terminal).isUnmatched, isTrue);
      }
      for (final id in [
        null,
        '',
        '00000002ABCDEF1',
        '00000002ABCDEF123',
        '00000003ABCDEF12',
        '00000002ABCDEFGH',
      ]) {
        expect(terminalMatch('5840', id).isUnmatched, isTrue);
      }
      for (final app in [null, 0, 2, 255]) {
        expect(cycle(app: app).isUnmatched, isTrue);
      }
      db.execute("DELETE FROM sz WHERE source_field='M0.y.b'");
      insert('5180', 'M0.y.b', '不足五位');
      expect(terminalMatch('5840', terminal).isUnmatched, isTrue);
      insert('5180A', 'M0.y.b', '五位可用');
      expect(cycle().stationName, '五位可用');
    });
    test('unavailable query stops rail and bus fallback', () {
      repo.queryIssue = 'test failure';
      expect(cycle().confidence, StationMatchConfidence.unavailable);
      expect(bus().match.confidence, StationMatchConfidence.unavailable);
      expect(bus().lineLabel, isNull);
    });
  });

  group('地区定位', () {
    test('按编码唯一定位地区', () {
      final region = repo.findRegion(regionCode: '2900');
      expect(region, isNotNull);
      expect(region!.regionName, '上海');
      expect(region.tableName, 'region_上海_2900');
    });

    test('编码与名称同时给出时按 AND 组合', () {
      expect(repo.findRegion(regionCode: '2900', regionName: '上海'), isNotNull);
      expect(repo.findRegion(regionCode: '2900', regionName: '北京'), isNull);
    });

    test('两者都未提供时抛 ArgumentError', () {
      expect(() => repo.findRegion(), throwsArgumentError);
    });

    test('名称重复导致多命中时返回 null（不擅自选第一条）', () {
      db.execute(
        "INSERT INTO regions VALUES(3,'2901','上海','上海市','region_上海_2900','tu')",
      );
      repo.invalidate();
      expect(repo.findRegion(regionName: '上海'), isNull);
    });
  });

  List<TuStationRecord> find(
    String city,
    String key, {
    String? sourceField,
    String? transportType,
  }) => repo.findStations(
    sourceKey: key,
    regionCode: city,
    sourceField: sourceField,
    transportType: transportType,
  );

  group('source_key 精确查询', () {
    test('地区 + source_key 命中唯一站点', () {
      final rows = find('2900', '290000100018');
      expect(rows, hasLength(1));
      expect(rows.first.stationName, '航中路');
      expect(rows.first.lineName, '10号线');
      expect(rows.first.sourceField, 'M0.i0.a');
      expect(rows.first.transportType, 'metro');
      expect(rows.first.confidence, 'high');
    });

    test('source_field 收窄可区分同键多来源', () {
      metro(shanghai, 4, '10号线', '航中路', 'M0.i0.b', '290000100018', 'medium');
      repo.invalidate();
      expect(find('2900', '290000100018'), hasLength(2));
      final narrowed = find('2900', '290000100018', sourceField: 'M0.i0.a');
      expect(narrowed, hasLength(1));
      expect(narrowed.first.confidence, 'high');
    });

    test('transport_type 不匹配时不返回（不模糊匹配）', () {
      expect(find('2900', '290000100018', transportType: 'bus'), isEmpty);
    });

    test('空编码 / 未知地区返回空', () {
      expect(find('2900', '  '), isEmpty);
      expect(find('9999', '290000100018'), isEmpty);
    });

    test('片段切分：12 位取 5-8 / 9-12，8 位取 5-6 / 7-8', () {
      final sh = find('2900', '290000100018').first;
      expect(sh.segments, ('0010', '0018'));
      final bj = find('1000', '10000118').first;
      expect(bj.segments, ('01', '18'));
    });
  });

  group('跨地区查询', () {
    test('无地区线索时按 source_key 遍历各地区表', () {
      final rows = repo.findStationsAcrossRegions(sourceKey: '10000118');
      expect(rows, hasLength(1));
      expect(rows.first.regionCode, '1000');
    });

    test('limit 生效', () {
      expect(
        repo.findStationsAcrossRegions(sourceKey: '10000118', limit: 0),
        isEmpty,
      );
    });
  });

  group('片段查询（0x1A / 0x1E 通道）', () {
    test('线路 + 站点片段命中（右填充零）', () {
      final rows = repo.fragLineStation('2900', '10', '18');
      expect(rows, hasLength(1));
      expect(rows.first.stationName, '航中路');
    });

    test('左填充零同样命中', () {
      metro(shanghai, 5, '3号线', '测试站', 'M0.i2.a', '290000030008');
      repo.invalidate();
      expect(repo.fragLineStation('2900', '3', '8'), hasLength(1));
    });

    test('8 位编码按 2 位线路 / 2 位站点命中', () {
      final rows = repo.fragLineStation('1000', '1', '18');
      expect(rows, hasLength(1));
      expect(rows.first.stationName, '四惠枢纽');
    });

    test('站点片段单独命中可跨线路', () {
      metro(shanghai, 6, '11号线', '另一个18号站', 'M0.i3.a', '290000110018');
      repo.invalidate();
      expect(repo.fragStation('2900', '18'), hasLength(2));
    });

    test('未命中返回空（不猜测）', () {
      expect(repo.fragStation('2900', '99'), isEmpty);
      expect(repo.fragLineStation('9999', '1', '1'), isEmpty);
    });
  });

  group('线路号 + 站点尾码（0x1E 兜底通道）', () {
    test('line_name 数字 + source_key 末两位命中', () {
      final rows = repo.lineStationTail('2900', '10', '18');
      expect(rows, hasLength(1));
      expect(rows.first.stationName, '航中路');
    });

    test('尾码 "00" 参与匹配（不因零值被丢弃）', () {
      metro(shanghai, 8, '5号线', '零号站', 'M0.i4.a', '290000050000');
      repo.invalidate();
      final rows = repo.lineStationTail('2900', '5', '00');
      expect(rows, hasLength(1));
      expect(rows.first.stationName, '零号站');
    });

    test('未命中返回空', () {
      expect(repo.lineStationTail('2900', '99', '18'), isEmpty);
    });
  });

  group('歧义不泄露站名', () {
    test('同键不同站名时 stationName / entry 均为 null', () {
      metro(shanghai, 10, '10号线', '另一个航中路', 'M0.i0.d', '290000100018', 'low');
      repo.invalidate();
      final r = repo.resolve(sourceKey: '290000100018', regionCode: '2900');
      expect(r.confidence, TuStationMatchConfidence.ambiguous);
      expect(r.stationName, isNull);
      expect(r.entry, isNull);
      expect(r.candidates, hasLength(2));
    });
  });

  group('缺列与 code_source 回退', () {
    test('请求 source_field 收窄但表无该列时返回空（不放大结果）', () {
      db.execute('''
CREATE TABLE "region_缺列_3000"(
  station_id INTEGER PRIMARY KEY,
  transport_type TEXT,
  line_name TEXT,
  station_name TEXT,
  source_key TEXT
)''');
      db.execute(
        "INSERT INTO regions VALUES(4,'3000','缺列','X','region_缺列_3000','tu')",
      );
      db.execute(
        "INSERT INTO \"region_缺列_3000\" VALUES"
        "(1,'metro','1号线','甲','300000010001')",
      );
      repo.invalidate();
      expect(find('3000', '300000010001', sourceField: 'M0.i0.a'), isEmpty);
      expect(find('3000', '300000010001'), hasLength(1));
      expect(
        repo.queryOverviews().firstWhere((o) => o.code == '3000').stationCount,
        1,
      );
    });

    test('无 source_key/source_field 时按 regions.code_source 指定列查询', () {
      db.execute('''
CREATE TABLE "region_回退_4000"(
  station_id INTEGER PRIMARY KEY,
  transport_type TEXT,
  line_name TEXT,
  station_name TEXT,
  raw_code TEXT
)''');
      db.execute(
        "INSERT INTO regions VALUES(5,'4000','回退','X','region_回退_4000','raw_code')",
      );
      db.execute(
        "INSERT INTO \"region_回退_4000\" VALUES"
        "(1,'metro','1号线','乙','400000010009')",
      );
      repo.invalidate();
      final rows = find('4000', '400000010009');
      expect(rows, hasLength(1));
      expect(rows.first.stationName, '乙');
    });
  });

  group('用户覆盖优先', () {
    test('覆盖命中时直接返回覆盖结果', () {
      repo.upsertOverride(
        regionCode: '2900',
        sourceKey: '290000100018',
        sourceField: 'M0.i0.a',
        stationName: '航中路（用户修正）',
        lineName: '10号线',
        transportType: 'metro',
      );
      final resolution = repo.resolve(
        sourceKey: '290000100018',
        sourceField: 'M0.i0.a',
        regionCode: '2900',
      );
      expect(resolution.confidence, TuStationMatchConfidence.overridden);
      expect(resolution.stationName, '航中路（用户修正）');
    });

    test('source_field 空值规范化后不产生重复覆盖', () {
      repo.upsertOverride(
        regionCode: '2900',
        sourceKey: '290000200031',
        stationName: '第一次',
        transportType: 'metro',
      );
      repo.upsertOverride(
        regionCode: '2900',
        sourceKey: '290000200031',
        sourceField: '',
        stationName: '第二次',
        transportType: 'metro',
      );
      final rows = db.select(
        'SELECT COUNT(*) AS c FROM tu_user_station_overrides '
        'WHERE source_key = ?',
        ['290000200031'],
      );
      expect((rows.first['c'] as num).toInt(), 1);
      expect(repo.queryOverride('2900', '290000200031')!.stationName, '第二次');
    });
  });

  group('未知站点上报', () {
    test('同键累加命中次数并保留首次时间', () {
      repo.recordUnknownStation(
        regionCode: '2900',
        sourceKey: '290000999999',
        sourceField: 'M0.i9.a',
        transportType: 'metro',
        rawValueJson: '{"v":1}',
        seenAt: DateTime(2026, 1, 1),
      );
      repo.recordUnknownStation(
        regionCode: '2900',
        sourceKey: '290000999999',
        sourceField: 'M0.i9.a',
        transportType: 'metro',
        seenAt: DateTime(2026, 2, 1),
      );
      final row = db.select('SELECT * FROM tu_unknown_station_reports').first;
      expect((row['hit_count'] as num).toInt(), 2);
      expect(row['first_seen_at'], startsWith('2026-01-01'));
      expect(row['last_seen_at'], startsWith('2026-02-01'));
      expect(row['raw_value_json'], '{"v":1}');
    });
  });

  group('解析与统计', () {
    test('唯一候选记精确；站名不一致记歧义', () {
      expect(
        repo.resolve(sourceKey: '290000100018', regionCode: '2900').confidence,
        TuStationMatchConfidence.exact,
      );
      metro(shanghai, 7, '10号线', '另一个航中路', 'M0.i0.c', '290000100018', 'low');
      repo.invalidate();
      expect(
        repo.resolve(sourceKey: '290000100018', regionCode: '2900').confidence,
        TuStationMatchConfidence.ambiguous,
      );
    });

    test('地区覆盖概况按原始表实时统计', () {
      final overviews = repo.queryOverviews();
      expect(overviews, hasLength(2));
      final sh = overviews.firstWhere((o) => o.code == '2900');
      expect(sh.stationCount, 2);
      expect(sh.lineCount, 2);
      expect(repo.datasetCount, 2);
      expect(repo.stationCount, 3);
    });
  });

  group('表名转义', () {
    test('恶意表名不会破坏 SQL', () {
      db.execute(
        "INSERT INTO regions VALUES"
        "(9,'9999','恶意','X','region_\"bad', 'tu')",
      );
      repo.invalidate();
      // 表不存在 → 返回空，不抛异常
      expect(find('9999', '1'), isEmpty);
    });
  });

  group('北京 10 位 HEX 编码（昌平线 0x5E）', () {
    setUp(() {
      metro(beijing, 20, '昌平线', '昌平西山口', 'M0.i0.a', '10005E0013');
      metro(beijing, 21, '昌平线', '北邵洼', 'M0.i1.a', '10005E001B');
      metro(beijing, 22, '昌平线', '西二旗', 'M0.i2.a', '10005E0029');
      // 5 号线同站号：验证 5E 不会再被当成 5
      metro(beijing, 23, '5号线', '五号线测试站', 'M0.i3.a', '1000050013');
      // 十进制撞码回归：0x1B 的十进制 27 等于真实站码 0x27，
      // 0x1D 的十进制 29 等于真实站码 0x29。
      metro(beijing, 24, '昌平线', '南邵', 'M0.i4.a', '10005E001D');
      metro(beijing, 25, '昌平线', '生命科学园', 'M0.i5.a', '10005E0027');
      repo.invalidate();
    });

    test('10 位键切分为 2 位线路 + 4 位站点', () {
      final row = find('1000', '10005E0013').first;
      expect(row.segments, ('5E', '0013'));
    });

    test('线路 5E + 站点 13 命中昌平线，不落入 5 号线', () {
      final rows = repo.fragLineStation('1000', '5E', '13');
      expect(rows, hasLength(1));
      expect(rows.first.lineName, '昌平线');
      expect(rows.first.stationName, '昌平西山口');
    });

    test('含 A-F 的站点码 001B 可命中', () {
      final rows = repo.fragLineStation('1000', '5E', '1B');
      expect(rows, hasLength(1));
      expect(rows.first.stationName, '北邵洼');
    });

    test('线路 5 只命中 5 号线（5E 不参与 5 的匹配）', () {
      final rows = repo.fragLineStation('1000', '5', '13');
      expect(rows, hasLength(1));
      expect(rows.first.lineName, '5号线');
    });

    StationMatch beijingField(String field) {
      final table = StationCodeTable.empty.withLiveSources([
        TuRegionLiveSource(repo),
      ]);
      final match = table.matchLineStationField(field: field, cityCode: '1000');
      expect(match.confidence, StationMatchConfidence.exact);
      return match;
    }

    test('0x1E 字段 005E0029 命中昌平线西二旗', () {
      final m = beijingField('005E0029000000');
      expect(m.lineName, '昌平线');
      expect(m.stationName, '西二旗');
    });

    test('0x1E 001B 不被十进制撞码 0027 干扰（北邵洼）', () {
      final m = beijingField('005E001B000000');
      expect(m.stationName, '北邵洼');
    });

    test('0x1E 001D 命中南邵而非西二旗（十六进制 29 撞码）', () {
      final m = beijingField('005E001D000000');
      expect(m.stationName, '南邵');
    });

    test('内存索引（fromDatasets）同样按 HEX 口径命中', () {
      final table = StationCodeTable.fromDatasets([
        StationDataset(
          file: 'tu:1000',
          cityCode: '1000',
          system: 'tu',
          kind: 'metro',
          codes: {
            for (final (key, code, name) in [
              ('10005E001B', '001B', '北邵洼'),
              ('10005E0027', '0027', '生命科学园'),
            ])
              key: StationCodeEntry(
                code: key,
                line: '昌平线',
                station: name,
                system: 'tu',
                kind: 'metro',
                lineCode: '5E',
                stationCode: code,
              ),
          },
        ),
      ]);
      final m = table.matchLineStationField(
        field: '005E001B000000',
        cityCode: '1000',
      );
      expect(m.confidence, StationMatchConfidence.exact);
      expect(m.stationName, '北邵洼');
    });
  });
}
