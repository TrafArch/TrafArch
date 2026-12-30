import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/reference_data/data/city_union_region_database.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/transit_analysis/cu_transaction_analysis.dart';
import 'package:transit_card_analyzer/features/trips/cu_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_entry_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';

import 'support/hex_fixture.dart';
import 'support/online_reference_fixture.dart';
import 'support/reference_controller.dart';
import 'support/trip_archive_replay.dart';
import 'support/tu_scenario.dart';

// Synthetic terminals. Their digits deliberately disagree with every label.
const _entry = '4000A0100001';
const _exit = '4000B0200002';
const _bus = '4000CCDD00FF';
const _local = '000040000126000000014000012345678901234520200229203512310000';

String _row(
  int sequence,
  String terminal,
  String clock,
  int amount, {
  int type = 9,
}) =>
    '${sequence.toRadixString(16).padLeft(4, '0')}000000'
    '${amount.toRadixString(16).padLeft(8, '0')}${hexByte(type)}$terminal$clock';

final _in = _row(30, _entry, '20261229235001', 0);
final _out = _row(31, _exit, '20261230001501', 275);
final _sale = _row(29, _bus, '20261229230501', 150, type: 6);

Future<ScanPresentation> _scan(
  KnowledgeBase knowledge,
  List<String> newestFirst, {
  String header = _local,
  String? foreign,
  String? credit,
}) async {
  var selected = false;
  final commands = <String>[];
  final scan = await LocalCardReader((bytes) async {
    final command = toHex(bytes);
    commands.add(command);
    if (bytes[1] == 0xA4) {
      selected = command == '00A4040009A00000000386980701';
      return selected ? [0x90, 0] : [0x6A, 0x82];
    }
    if (!selected) return [0x6A, 0x82];
    return switch (command) {
      '00B095001E' => okHex(header),
      '805C000204' => okHex('000004D2'),
      '00B2018417' when foreign != null => okHex(foreign),
      '00B201D417' when credit != null => okHex(credit),
      _
          when bytes[1] == 0xB2 &&
              bytes[3] == 0xC4 &&
              bytes[2] <= newestFirst.length =>
        okHex(newestFirst[bytes[2] - 1]),
      _ => [0x6A, 0x83],
    };
  }).scan();
  expect(
    commands,
    containsAllInOrder([
      '00A404000DD156000015B9ABB9B2D3A6D3C3',
      '00A4040009A00000000386980701',
      '00B095001E',
      '00B201C417',
      '00A4040008A00000063201010500',
    ]),
  );
  final result = scan.result!;
  return ScanPresentation(
    TransitReadOutcome(result.parsedCard, applications: scan.applications),
    knowledge,
  );
}

CuTerminalRule _rule(
  String key,
  String kind,
  String line,
  String? station, {
  String region = '4000',
  bool prefix = false,
  int requiredType = -1,
}) => CuTerminalRule(
  regionCode: region,
  matchKey: key,
  isPrefix: prefix,
  requiredTxnType: requiredType,
  priority: 1,
  entry: StationCodeEntry(
    code: key,
    kind: kind,
    line: line,
    station: station,
    system: 'cu',
    sourceKey: key,
    sourceField: 'synthetic',
    stationCode: station == null ? null : key.substring(4),
  ),
);

KnowledgeBase _knowledge(List<CuTerminalRule> rules) {
  final empty = KnowledgeBase.empty();
  return KnowledgeBase(
    cities: empty.cities,
    issuers: empty.issuers,
    terminalRules: empty.terminalRules,
    cuCities: CityTable.fromInfos(const [CityInfo(code: '4000', name: '测试地区')]),
    cuTerminals: CityUnionTerminalMatcher(rules),
  );
}

List<JourneyPresentation<TripEntryInfo>> _journeys(
  List<CuTransactionView> rows,
) => projectJourneys(describeCuTrips(rows).map((e) => e.journeyEvent!));

Future<String> _capture(ScanPresentation view) => withStagedTrips(
  view,
  'replay',
  DateTime.utc(2026, 12, 30),
  inspect: (json, _) => json,
);

ArchiveBatchEvidence _batch(String id, String json) => ArchiveBatchEvidence(
  id: id,
  readAt: 0,
  storedParseVersion: CardSessionSnapshot.decode(json)!.parseVersion,
  origin: 'nfc',
  timeSource: 'captured',
  decoded: CardSessionSnapshot.decodeResult(json),
  issues: const [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final rules = [
    _rule(_entry, 'metro', '橙线', '样例甲'),
    _rule(_exit, 'metro', '绿线', '样例乙'),
    _rule(_bus, 'bus', '007A', null),
  ];
  final knowledge = _knowledge(rules);

  test('老版钱包按完整终端查公交和轨道，跨日不同线在同次读取配对并冻结', () async {
    final view = await _scan(knowledge, [_out, _in, _sale]);
    final json = await _capture(view);
    final saved = projectCuBatches([_batch('a', json)]);
    expect(saved.issues, isEmpty);
    for (final txs in [view.cityUnionTransactions, saved.transactions]) {
      expect(txs.map((t) => t.regionCode), everyElement('4000'));
      expect(txs.map((t) => t.carrier), [2, 2, 1]);
      final trips = _journeys(txs);
      expect(trips, hasLength(2));
      final ride = trips.singleWhere((j) => j.state == JourneyState.completed);
      expect(ride.mode, TripModeFilter.rail);
      expect(ride.cityLabel, '测试地区');
      expect(ride.start?.line, '橙线');
      expect(ride.start?.station, '样例甲');
      expect(ride.end?.line, '绿线');
      expect(ride.end?.station, '样例乙');
      expect(ride.duration, const Duration(minutes: 25));
      expect(ride.amountText, '-¥2.75');
      expect(
        ride.events.every(
          (e) => e.payload.fields.any((f) => f.$2.contains('推断')),
        ),
        isTrue,
      );
      final bus = trips.singleWhere((j) => j.mode == TripModeFilter.bus);
      expect(bus.events.single.endpoint.line, '007A');
      expect(bus.amountText, '-¥1.50');
    }
  });

  test('精确且唯一的终端映射优先于地区前缀，不从卡号推算地点', () async {
    const terminal = 'A1F010DE00BA';
    for (final label in ['86', 'K902', '夜间测试线']) {
      final view = await _scan(
        _knowledge([_rule(terminal, 'bus', label, null)]),
        [_row(2, terminal, '20261230080701', 190, type: 6)],
      );
      final ticket = describeCuTrips(view.cityUnionTransactions).single;
      expect(ticket.mode, TripModeFilter.bus);
      expect(ticket.info.line, label == '86' ? '86路' : label);
    }
    final conflict = await _scan(
      _knowledge([
        _rule(terminal, 'bus', '19', null),
        _rule(terminal, 'metro', '甲线', '乙站', region: '1111'),
      ]),
      [_row(2, terminal, '20261230080701', 190)],
    );
    expect(
      conflict.cityUnionTransactions.single.location.status,
      ReferenceMatchStatus.ambiguous,
    );
    expect(
      describeCuTrips(conflict.cityUnionTransactions).single.mode,
      TripModeFilter.other,
    );
  });

  test('06 仅在核实受理地区后可归类公交，未知终端、充值和普通 CU 不借用规则', () async {
    final bare = _knowledge([]);
    final view = await _scan(bare, [
      _out,
      _in,
      _sale,
    ], credit: _row(28, _bus, '20261229210000', 2500, type: 0x12));
    final tickets = describeCuTrips(view.cityUnionTransactions);
    expect(tickets.map((e) => e.mode), [
      TripModeFilter.other,
      TripModeFilter.other,
      TripModeFilter.bus,
      TripModeFilter.other,
    ]);
    expect(tickets[2].info.line, isNull);
    expect(tickets.last.info.isRecharge, isTrue);
    expect(
      _journeys(view.cityUnionTransactions)
          .where((j) => j.state == JourneyState.completed),
      isEmpty,
    );
    final other = await _scan(knowledge, [
      _out,
      _in,
      _sale,
    ], header: _local.replaceFirst('0000', '8698'));
    expect(
      other.cityUnionTransactions.every((t) => t.regionCode == null),
      isTrue,
    );
    final unknown = await _scan(knowledge, [
      for (final term in [
        '413100123456',
        '690001000001',
        '000000000000',
        'FFFFFFFFFFFF',
      ])
        _row(10, term, '20261230080700', 180, type: 6),
    ]);
    expect(
      unknown.cityUnionTransactions.every(
        (t) => t.carrier == null && t.regionCode == null,
      ),
      isTrue,
    );
  });

  test('两次独立扣款、缺槽、超时、模糊地点、错序、插入交易均不能成为完整行程', () async {
    final cases = <List<String>>[
      [_out, _row(30, _entry, '20261229235001', 40)],
      [_out, '0123', _in],
      [_out, _row(27, _entry, '20261229235001', 0)],
      [_out, _row(30, _entry, '20261229121500', 0)],
      [_out, _row(30, _entry, '20261230001501', 0)],
      [_out, _row(30, _entry, '20261230002501', 0)],
      [_out, _row(30, _bus, '20261229235001', 0, type: 6)],
      [_out, _row(30, '4000FFFF8888', '20261229235001', 0)],
    ];
    for (final rows in cases) {
      final view = await _scan(knowledge, rows);
      expect(
        _journeys(view.cityUnionTransactions)
            .where((j) => j.state == JourneyState.completed),
        isEmpty,
      );
    }
    final blocked = await _scan(knowledge, [
      _out,
      _in,
    ], credit: _row(33, _bus, '20261230000300', 500, type: 2));
    expect(
      _journeys(blocked.cityUnionTransactions)
          .where((j) => j.state == JourneyState.completed),
      isEmpty,
    );
    final conflict = await _scan(
      _knowledge([...rules, _rule(_exit, 'metro', '另一条线', '其他站')]),
      [_out, _in],
    );
    expect(
      conflict.cityUnionTransactions.first.location.status,
      ReferenceMatchStatus.ambiguous,
    );
    expect(_journeys(conflict.cityUnionTransactions), hasLength(2));
  });

  test('缺失单侧的不同批次不跨批配对；同批完整后重读单侧仍只计一次', () async {
    final start = await _capture(await _scan(knowledge, [_in]));
    final end = await _capture(await _scan(knowledge, [_out]));
    final both = await _capture(await _scan(knowledge, [_out, _in]));
    final split = projectCuBatches([_batch('a', start), _batch('b', end)]);
    expect(_journeys(split.transactions), hasLength(2));
    for (final versions in [
      [start, both, end],
      [end, start, both],
      [both, both],
    ]) {
      final complete = projectCuBatches([
        for (final (i, j) in versions.indexed) _batch('r$i', j),
      ]);
      expect(complete.transactions, hasLength(2));
      expect(
        _journeys(complete.transactions).single.state,
        JourneyState.completed,
      );
    }
    final broken = jsonDecode(both) as Map<String, dynamic>;
    final captured = broken['cuProjection']['transactions'] as List;
    captured.removeAt(0);
    final orphan = projectCuBatches([
      _batch('broken', jsonEncode(broken)),
      _batch('b', end),
    ]);
    expect(
      _journeys(orphan.transactions)
          .where((j) => j.state == JourneyState.completed),
      isEmpty,
    );
  });

  test('连续交易序号允许回绕，时间窗含 12 小时，超出一秒即不配对', () async {
    for (final seconds in ['00', '01']) {
      final view = await _scan(knowledge, [
        _row(0, _exit, '202612302100$seconds', 125),
        _row(65535, _entry, '20261230090000', 0),
      ]);
      expect(
        _journeys(view.cityUnionTransactions).length,
        seconds == '00' ? 1 : 2,
      );
    }
  });

  test('损坏的快照不凭方向标记配对，完整的原始记录仍可查看', () async {
    final encoded = await _capture(await _scan(knowledge, [_out, _in]));
    for (final edit in [
      'time',
      'amount',
      'labels',
      'slot',
      'clock',
      'link',
      'profile',
    ]) {
      final json = jsonDecode(encoded) as Map;
      final entries = json['cuProjection']['transactions'] as List;
      final row = entries.first;
      switch (edit) {
        case 'time':
          row['timeUtcMillis'] += 1000;
        case 'amount':
          row['record']['amountHex'] = '00000001';
        case 'labels':
          row['location']['candidates'].add({
            ...row['location']['candidates'][0] as Map,
            'station': '歧义',
          });
        case 'slot':
          row['record']['recordNumber'] = 0x30;
          entries.last['record']['recordNumber'] = 0x31;
        case 'clock':
          row['record']['transactionTime'] = '01:02:03';
        case 'link':
          row['inferredMetro']['isEntry'] = true;
        case 'profile':
          (json['rawEvidence'] as List).removeWhere(
            (r) => r['kind'] == 'cu_file' && r['sfi'] == '0x15',
          );
      }
      final restored = projectCuBatches([_batch('changed', jsonEncode(json))]);
      expect(restored.transactions, hasLength(2));
      expect(
        _journeys(restored.transactions)
            .where((j) => j.state == JourneyState.completed),
        isEmpty,
        reason: edit,
      );
    }
  });

  test('没有线路和站点证据时保留原码，同一终端较长映射和交易条件优先', () async {
    final view = await _scan(
      _knowledge([
        _rule('4000B0', 'metro', '短前缀', '错误', prefix: true),
        _rule('4000B0200', 'metro', '长前缀', '正确', prefix: true),
        _rule(_exit, 'bus', '门槛不满足', null, requiredType: 1),
        _rule(_bus, 'bus', '门槛满足', null, requiredType: 1),
      ]),
      [_out, _sale],
    );
    expect(view.cityUnionTransactions.first.location.value?.station, '正确');
    expect(view.cityUnionTransactions.last.location.value?.line, '门槛满足');
    expect(view.cityUnionTransactions.first.record.terminalHex, _exit);
  });

  test('只含发卡城市的前缀无法命中线路，明确收录的终端前缀可与城市字段不同', () async {
    final kb = _knowledge([
      _rule('4000', 'metro', '全城误匹配', '错误', prefix: true),
      _rule('A00B56', 'bus', '321', null, prefix: true),
    ]);
    final rows = (await _scan(kb, [
      _out,
      _in,
      _row(29, 'A00B56000012', '20261229194500', 155, type: 6),
    ])).cityUnionTransactions;
    expect(rows.first.location.status, ReferenceMatchStatus.unknown);
    expect(rows.first.location.issue, contains('未匹配'));
    expect(rows.first.carrier, isNull);
    expect(describeCuTrip(rows.last).info.line, '321路');
    final missing = await _scan(KnowledgeBase.empty(), [_out]);
    expect(
      missing.cityUnionTransactions.single.location.status,
      ReferenceMatchStatus.unavailable,
    );
    expect(
      missing.cityUnionTransactions.single.location.issue,
      contains('未加载'),
    );
  });

  group('真实查询路径使用临时构造的 CU 资料', () {
    late KnowledgeBase dbKnowledge;
    setUpAll(() async {
      final ref = await openTestReference(
        'ta-cq-cu-journey-',
        () => StationFixtureBundle(
          tu: stationScenario((data) {
            data.add(
              '7351',
              '735100030005',
              'M0.e0.a',
              '资料线',
              '换乘样例甲',
              prefix: '73510003',
            );
            data.add(
              '7351',
              '735100060008',
              'M0.e0.a',
              '另一线',
              '换乘样例乙',
              prefix: '73510006',
            );
            data.add('7351', '735100090010', 'M0.e0.a', '未授权线', '不可借用');
          }).tu,
          cu: cuFixture(
            addRows: (db) {
              db.execute("INSERT INTO region_codes VALUES ('4000','测试地区')");
              db.execute('''
                INSERT INTO station_lookup(region_code,match_key,match_mode,
                    required_transaction_type,priority,station_id,transport_type,
                    line_code,station_name,source_field,source_key,raw_value_json)
                  VALUES('4000','4000CAFEAB01','exact',-1,1,10,'metro',
                    '009C','测试终点','fixture','4000CAFEAB01','[]');
                INSERT INTO routes VALUES
                  ('4000','fixture',4,'4000009C','009C',NULL,'同城快线','CU','[]'),
                  ('0009','fixture',6,'0009009C','009C',NULL,'错误的异地名','CU','[]');
                INSERT INTO station_lookup(region_code,match_key,match_mode,
                    required_transaction_type,priority,station_id,transport_type,
                    line_name,station_name,source_field,source_key,raw_value_json)
                  VALUES('4000','4000CAFEAB02','exact',-1,1,11,'metro',
                    '确认轨道线','','fixture','4000CAFEAB02','[]'),
                  ('4000','4000','prefix',-1,1,12,'metro',
                    '错误城市前缀','错误站','fixture','4000','[]');
                INSERT INTO bus_routes VALUES
                  ('4000','CAFEAB02','错误公交','fixture',3,1,1814400000000,1,1,'[]');
              ''');
              for (final (key, station, line, kind) in [
                (_entry, '甲站', '演示甲线', 'metro'),
                (_exit, '乙站', '演示乙线', 'metro'),
                ('4000F001', '公交站', '测试公交', 'bus'),
              ]) {
                db.execute(
                  '''INSERT INTO station_lookup(region_code,match_key,match_mode,
            required_transaction_type,priority,station_id,transport_type,line_name,station_name,
            system_name,source_field,source_key,source_region_code,raw_value_json)
            VALUES('4000',?,?,-1,1,123,?,?,?,'测试系统','fixture',?,'4000','[]')''',
                  [
                    key,
                    key.length == 12 ? 'exact' : 'prefix',
                    kind,
                    line,
                    station,
                    key,
                  ],
                );
              }
              db.execute(
                "INSERT INTO bus_routes VALUES('4000','CCDD00FF','851','fixture',2,1,1814400000000,1,1,'[]')",
              );
              db.execute('''
          CREATE TABLE cu_terminal_rules(cu_region_code TEXT,tu_lookup_prefix TEXT,
            field_id TEXT,lookup_priority INTEGER);
          CREATE TABLE cu_terminal_mappings(field_id TEXT,key_text TEXT,text_0 TEXT,effective INTEGER);
          INSERT INTO cu_terminal_rules VALUES('4000','7351','verified',1),('4000','7351','later',2);
          INSERT INTO cu_terminal_mappings VALUES
            ('verified','4131000000AF','00030005',1),
            ('verified','A100000001CD','00060008',1),
            ('later','4131000000AF','00090010',1),
            ('verified','400012312344','00090010',0),
            ('verified','400011112222','00030005',1),
            ('verified','400011112222','00060008',1);
        ''');
            },
          ),
        ),
      );
      dbKnowledge = ref.knowledge!;
      expect(dbKnowledge.loadIssues, isEmpty);
    });
    test('终端查询、前缀匹配、公交有效期及卡内地铁配对', () async {
      final view = await _scan(dbKnowledge, [
        _out,
        _in,
        _sale,
        _row(28, '4000F001FFFF', '20261229173500', 60, type: 6),
      ]);
      final entries = describeCuTrips(view.cityUnionTransactions);
      expect(entries.map((t) => t.info.line), ['演示乙线', '演示甲线', '851路', '测试公交']);
      expect(
        _journeys(view.cityUnionTransactions).first.state,
        JourneyState.completed,
      );
      final expired = await _scan(dbKnowledge, [
        _row(1, _bus, '20300512090500', 150, type: 6),
      ]);
      expect(
        describeCuTrips(expired.cityUnionTransactions).single.info.line,
        isNull,
      );
    });
    test('精确轨道线路缺少站名时不被公交候选覆盖', () async {
      final view = await _scan(dbKnowledge, [
        _row(205, '4000CAFEAB02', '20261230182100', 290, type: 6),
      ]);
      final row = view.cityUnionTransactions.single;
      expect(row.carrier, 2);
      expect(row.location.value?.line, '确认轨道线');
      expect(row.location.value?.station ?? '', isEmpty);
    });
    test('站点只有线路编码时通过匹配地区的线路表补全', () async {
      final view = await _scan(dbKnowledge, [
        _row(204, '4000CAFEAB01', '20261230181900', 190),
      ]);
      final row = view.cityUnionTransactions.single.location.value!;
      expect(row.line, '同城快线');
      expect(row.station, '测试终点');
      expect(row.lineCode, '009C');
    });
    test('只有资料明确映射完整 CU 终端时才按指定 TU 城市和站码取名', () async {
      final view = await _scan(dbKnowledge, [
        _row(12, 'A100000001CD', '20261230223501', 255),
        _row(11, '4131000000AF', '20261230221500', 0),
      ]);
      expect(
        view.cityUnionTransactions.map((r) => r.location.status),
        everyElement(ReferenceMatchStatus.matched),
        reason: view.cityUnionTransactions
            .map(
              (r) => (
                r.regionCode,
                r.carrier,
                r.location.issue,
                r.location.value?.sourceKey,
              ),
            )
            .toString(),
      );
      final trip = _journeys(view.cityUnionTransactions).single;
      expect(trip.state, JourneyState.completed);
      expect(trip.start?.station, '换乘样例甲');
      expect(trip.end?.station, '换乘样例乙');
      expect(trip.start?.line, '资料线');
      expect(trip.end?.line, '另一线');
      expect(view.cityUnionTransactions.first.regionCode, '4000');
      expect(
        view.cityUnionTransactions.first.record.terminalHex,
        'A100000001CD',
      );
      expect(
        view.cityUnionTransactions.first.location.value?.sourceKey,
        '735100060008',
      );
      final unknown = await _scan(dbKnowledge, [
        _row(16, '400011112222', '20261230230500', 150),
        _row(15, '400012312344', '20261230225900', 0),
        _row(14, '735100090010', '20261230224800', 100),
      ]);
      expect(
        unknown.cityUnionTransactions.first.location.status,
        ReferenceMatchStatus.ambiguous,
      );
      expect(
        unknown.cityUnionTransactions.every((t) => t.location.value == null),
        isTrue,
      );
    });
  });
}
