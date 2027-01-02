import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_user_store.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tu_lookup_service.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';

import 'support/published_reference_fixture.dart';
import 'support/reference_stations.dart';
import 'support/reference_storage.dart';
import 'support/test_database.dart';
import 'support/tu_scenario.dart';

const _walletRecord = '0001000000000000C80912345678901220240501083000';
const _cycle =
    '0400001234567890120108001900300000000000C800000E01'
    '20240501083000100001011000FFFFFFFF000000000000';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void addStation(TuScenario data, [String name = '示例站']) =>
      data.add('1000', '100008001900', 'M0.i0.a', '示例线', name);

  void addHistory(TuScenario data, Object rules) {
    data.history.add({
      'source_key': '100008001900',
      'source_field': 'history',
      'raw_value': rules,
    });
  }

  for (final bad in <Map<String, Object>>[
    {'priority': '未知'},
    for (final bounds in [
      [null, 4],
      [0, '4'],
      [0, 4.5],
      [4, 4],
      [0, 13],
    ])
      {
        'layout': {'cityCode': bounds},
      },
  ]) {
    test('TU 单条终端规则类型异常时仍加载有效规则及过程站名 $bad', () async {
      const match = {'terminalPrefix': '1234'};
      const layout = {
        'lineCode': [0, 2],
      };
      final app = await _readWithTu(
        addStation,
        terminalRules: [
          {
            'id': 'invalid',
            'match': match,
            'priority': 100,
            'layout': layout,
            ...bad,
          },
          {'id': 'valid', 'match': match, 'layout': layout},
        ],
      );
      expect(app.knowledgeBase, isNotNull);
      _expectRead(app);
      expect(app.analysis!.trips.single.location?.ruleId, 'valid');
      expect(app.knowledgeBase!.terminalRules.length, 1);
    });
  }

  for (final raw in [
    '{"broken":',
    '["类型","不应当成站名"]',
    '["类型","其他线路",null]',
    '["类型","示例线","示例站"]',
  ]) {
    test('TU 北京过程终端的附加值损坏时保留独立站名和读卡原文 $raw', () async {
      const terminal = '0000123456789012';
      final valid = raw.contains('示例站');
      final app = await _readWithTu((data) {
        data.add(
          '1000',
          '1000$terminal',
          'M0.S.a',
          valid ? '列线路' : '示例线',
          valid ? '列站名' : '示例站',
          rawValueJson: raw,
        );
      });
      _expectRead(app);
      final match = app.knowledgeBase!.tuLookup!.resolveProcess(
        city: '1000',
        terminal: terminal,
      );
      expect(match.entry?.rawValueJson, raw);
      expect(match.entry?.sourceKey, '1000$terminal');
      expect(match.evidence.map((e) => e.rawValueJson), everyElement(raw));
    });
  }

  const terminal = '0000123456789012';
  const key = '1000$terminal';
  List<StationMatch> processMatches(TuLookupService lookup) => [
    lookup.resolveProcess(city: '1000', terminal: terminal),
    lookup.resolveCycle(
      city: '1000',
      terminalId: terminal,
      field: '08001900300000',
      appType: 1,
    ),
  ];

  for (final (raw, valid) in [
    ('["轨道","示例线","示例站"]', true),
    ('["轨道","其他线路",null]', false),
    ('{"broken":', false),
  ]) {
    test('TU 北京过程终端按城市和来源应用用户修正，移除后恢复原名称 $raw', () async {
      final app = await _readWithTu((data) {
        data.add(
          '1000',
          key,
          'M0.S.a',
          valid ? '列线路' : '示例线',
          valid ? '列站名' : '示例站',
          rawValueJson: raw,
        );
        data.add('2900', '2900$terminal', 'M0.S.a', '异地线', '异地站');
        addStation(data, '不能替代精确过程终端的站点');
      });
      _expectRead(app);
      final lookup = app.knowledgeBase!.tuLookup!;
      final repository = app.knowledgeBase!.tuStations!;
      void edit(String? field, String station, {String? line}) {
        repository.upsertOverride(
          regionCode: '1000',
          sourceKey: key,
          sourceField: field,
          stationName: station,
          lineName: line,
          transportType: 'metro',
        );
      }

      void check(String line, String station, {required bool edited}) {
        for (final match in processMatches(lookup)) {
          expect(match.confidence, StationMatchConfidence.exact);
          expect(match.stationName, station);
          expect(match.lineName, line);
          expect(match.entry!.userOverride, edited);
          expect(match.entry!.rawValueJson, raw);
          expect(match.evidence, isNotEmpty);
          for (final item in match.evidence) {
            expect(item.sourceField, 'M0.S.a');
            expect(item.sourceKey, key);
            expect(item.rawValueJson, raw);
          }
        }
      }

      edit('M0.i0.a', '其他来源');
      check('示例线', '示例站', edited: false);
      edit(null, '通用修正');
      check('示例线', '通用修正', edited: true);
      edit('M0.S.a', '修正站', line: '修正线');
      check('修正线', '修正站', edited: true);
      expect(
        lookup.resolveProcess(city: '2900', terminal: terminal).stationName,
        '异地站',
      );
      await app.scan.scanOnce();
      _expectRead(app, line: '修正线', station: '修正站');

      // Only the disposable test's user database is edited.
      final users = await ReferenceUserStore.open();
      try {
        users.db.execute(
          'DELETE FROM tu_user_station_overrides WHERE region_code=? AND source_key=?',
          ['1000', key],
        );
      } finally {
        users.close();
      }
      check('示例线', '示例站', edited: false);
      await app.scan.scanOnce();
      _expectRead(app);
    });
  }

  test('TU 北京过程终端的原始名称冲突不能因同键用户修正变成唯一命中', () async {
    final app = await _readWithTu((data) {
      for (final station in ['甲站', '乙站']) {
        data.add('1000', key, 'M0.S.a', '同线路', station);
      }
      addStation(data, '不可回退');
    });
    app.knowledgeBase!.tuStations!.upsertOverride(
      regionCode: '1000',
      sourceKey: key,
      sourceField: 'M0.S.a',
      stationName: '修正站',
      transportType: 'metro',
    );
    for (final match in processMatches(app.knowledgeBase!.tuLookup!)) {
      expect(match.confidence, StationMatchConfidence.ambiguous);
      expect(match.stationName, isNull);
      expect(
        match.candidates.map((e) => e.station),
        unorderedEquals(['甲站', '乙站']),
      );
    }
  });

  for (final value in <Object>[
    '缺少规则',
    [
      [
        {r'$date_literal': '2026-01-01T00:00:00Z'},
        '*',
        '*',
      ],
    ],
    [
      [
        {r'$date_literal': '2026-01-01T00:00:00Z'},
        '*',
        '*',
        null,
      ],
    ],
    for (final cutoff in [
      '错误日期',
      '2026-02-31T00:00:00Z',
      '2026-01-01T25:00:00Z',
      '2026-01-01T01:60:00+08:00',
      '2026-01-01T10:00:60.123Z',
      '2026-01-01T10:00:00+08:99',
      '2026-01-01T10:00:00+14:30',
      '2026-01-01T10:00:00-15:00',
      '20260101T100000-2400',
    ])
      previousStation(cutoff, '错误站名'),
  ]) {
    test('TU 历史名称规则不完整时沿用原站名和已读流水 $value', () async {
      final app = await _readWithTu((data) {
        addStation(data);
        addHistory(data, value);
      });
      _expectRead(app);
      expect(
        app.knowledgeBase!.tuStations!
            .railHistory('100008001900')
            .single
            .rawValue,
        value,
      );
    });
  }

  // The card records 08:30 without an offset. The first three boundaries
  // are one instant; the test phone's time zone cannot settle their order.
  for (final (cutoff, previous) in [
    ('2024-05-01T10:00:00+08:00', false),
    ('2024-05-01T02:00:00Z', false),
    ('2024-05-01T02:00:00+00:00', false),
    ('2024-05-01T12:00:00Z', false),
    ('2024-05-01T22:30:00Z', false),
    ('2024-05-01T22:30:01Z', true),
    ('2024-05-01T10:00:00', true),
    ('2024-05-01T08:30:00', false),
  ]) {
    test('TU 未核实时区的交易不会借用手机时区选择旧名 $cutoff', () async {
      final app = await _readWithTu((data) {
        addStation(data, previous ? '基础站名' : '示例站');
        addHistory(data, previousStation(cutoff, previous ? '示例站' : '旧站名'));
      });
      _expectRead(app);
      final snapshot = CardSessionSnapshot.decode(
        app.completedCardCapture!.sessionDataJson!,
      )!;
      expect(snapshot.context.timeZoneOffsetMinutes, isNull);
      expect(app.analysis!.trips.single.time.hour, 8);
    });
  }

  for (final zone in ['+08:00', '+14:00', '-14:00']) {
    test('TU 有效历史名称按来源时区执行，保留原始记录 $zone', () async {
      final app = await _readWithTu((data) {
        addStation(data, '现名');
        addHistory(data, previousStation('2026-01-01T00:00:00$zone', '示例站'));
      });
      _expectRead(app);
    });
  }

  for (final (section, item) in <(String, Map<String, Object>)>[
    ('轨道前缀', {'source_field': 'M0.i0.a', 'source_key': '222'}),
    ('轨道前缀', {'source_field': 'M0.i0.a', 'source_key': 222008}),
    ('轨道前缀', {'source_key': '222008'}),
    ('轨道前缀', {'source_field': '', 'source_key': '222008'}),
    ('终端别名', {'source_key': '331000020099'}),
    ('终端别名', {'source_field': 'M0.s.a', 'source_key': 331000020099}),
    ('站名历史', {'source_key': '331000020001'}),
    ('站名历史', {'source_field': 'history', 'source_key': 331000020001}),
  ]) {
    test('TU 另一城市的$section缺少有效索引时保留本城站点和历史规则 $item', () async {
      final app = await _readWithTu((data) {
        addStation(data, '新站名');
        final rows = switch (section) {
          '终端别名' => data.aliases,
          '站名历史' => data.history,
          _ => data.prefixes,
        };
        rows.add({
          ...item,
          'raw_value': ['轨道', '其他城市线路', ''],
        });
        data.aliases.add({
          'source_field': 'M0.s.a',
          'source_key': '331000020002',
          'raw_value': '00020002',
        });
        data.prefixes.add({
          'source_key': '100008',
          'source_field': 'M0.i0.a',
          'raw_value': ['轨道', '示例线', ''],
        });
        addHistory(data, previousStation('2026-01-01', '示例站'));
      });
      _expectRead(app);
      final repository = app.knowledgeBase!.tuStations!;
      expect(repository.queryIssue, isNull);
      expect(repository.railPrefixes.single.sourceKey, '100008');
      expect(
        repository.terminalAliases('331000020002').single.rawValue,
        '00020002',
      );
    });
  }

  for (final value in [
    ['轨道', '不完整线路'],
    ['轨道', '不完整线路', null],
    '错误类型',
  ]) {
    test('TU 可选轨道前缀缺失字段不影响同城有效站点和钱包 $value', () async {
      final app = await _readWithTu((data) {
        addStation(data);
        data.prefixes.add({
          'source_key': '100099',
          'source_field': 'M0.i0.a',
          'raw_value': value,
        });
      });
      _expectRead(app);
      expect(
        app.knowledgeBase!.tuStations!.railPrefixes.single.rawValue,
        value,
      );
    });
  }
}

void _expectRead(
  AppDependencies app, {
  String line = '示例线',
  String station = '示例站',
}) {
  expect(app.knowledgeBase!.packageHashes, contains('TU'));
  expect(app.knowledgeBase!.packageHashes, isNot(contains('CU')));
  expect(app.error, isNull);
  final capture = app.completedCardCapture!;
  expect(capture.balanceFen, 10000);
  final snapshot = CardSessionSnapshot.decode(capture.sessionDataJson!)!;
  for (final trip in [app.analysis!.trips.single, snapshot.trips.single]) {
    expect(trip.rawHex, _walletRecord);
    expect(trip.amountFen, 200);
    expect(trip.lineLabel, line);
    expect(trip.stationLabel, station);
    expect(trip.matchedProcessTrip!.rawHex, _cycle);
  }
}

Future<AppDependencies> _readWithTu(
  TuSetup setup, {
  List<Map<String, Object>>? terminalRules,
}) async {
  useTemporarySupport('trafarch-tu-lookup-');
  final fixture = stationScenario(setup);
  final package = terminalRules == null
      ? fixture.packages['TU']!
      : publishTuFixture(fixture.tu, {
          'tunion_terminal_rules': jsonEncode(terminalRules),
        });
  final app = AppDependencies(
    channel: _RailWallet(),
    bundle: StationPackageBundle(rootBundle, {'TU': package}),
    database: testDatabase(),
    settingsStore: MemorySettingsStore(),
  );
  addTearDown(app.dispose);
  await app.scan.scanOnce();
  return app;
}

class _RailWallet implements NfcChannel {
  bool selected = false;

  @override
  Future<NfcScanResult> scanOnce() async => NfcScanResult(
    uid: '01020304',
    technologies: const ['IsoDep'],
    isoDepConnected: true,
    timestamp: DateTime.utc(2026, 12, 27),
  );

  @override
  Future<void> stopScan() async {}

  @override
  Future<List<int>> transceive(List<int> bytes) async {
    final command = LocalHex.bytesToHex(bytes);
    if (bytes[1] == 0xA4) {
      selected = command == '00A4040008A00000063201010500';
      return selected ? [0x90, 0] : [0x6A, 0x82];
    }
    if (!selected) return [0x6A, 0x82];
    return LocalHex.hexToBytes(switch (command) {
      '00B0950000' =>
        '02002900123456780101031000000000000000012024010120291231AABB9000',
      '805C000204' => '000027109000',
      '00B201C500' => '${_walletRecord}9000',
      '00B201F500' => '${_cycle}9000',
      _ => '6A83',
    });
  }
}
