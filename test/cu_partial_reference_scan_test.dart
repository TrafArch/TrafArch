import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/cu_archive_projection.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/transit_analysis/cu_transaction_analysis.dart';
import 'package:transit_card_analyzer/features/trips/cu_trip_presenter.dart';
import 'package:transit_card_analyzer/platform/storage/log_exporter.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_hex.dart';

import 'support/online_reference_fixture.dart';
import 'support/test_database.dart';
import 'support/tu_scenario.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final temp = Directory.systemTemp.createTempSync('trafarch-cu-lookup-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => temp.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      temp.deleteSync(recursive: true);
    });
  });

  test('CU 缺包区别于真实未命中，不能套用已装 TU 库的同码站', () async {
    final fixture = stationScenario((data) {
      data.add('2000', '200011023400', 'M0.i0.a', 'TU 线路', 'TU 车站');
    });
    final tuOnly = await KnowledgeBase.load(
      StationPackageBundle(rootBundle, {'TU': fixture.packages['TU']!}),
    );
    addTearDown(tuOnly.close);
    expect(tuOnly.packageHashes, contains('TU'));
    expect(tuOnly.packageHashes, isNot(contains('CU')));
    for (final knowledge in [KnowledgeBase.empty(), tuOnly]) {
      for (final tx in await _scan(knowledge, '200011023400')) {
        expect(tx.location.status, ReferenceMatchStatus.unavailable);
        expect(tx.location.candidates, isEmpty);
        expect(tx.regionCode, '2000');
        expect(tx.carrier, 2);
        expect(describeCuTrip(tx).info.badges, ['参考数据不可用']);
      }
      for (final tx in await _scan(knowledge, '123456789012')) {
        expect(tx.location.status, ReferenceMatchStatus.unknown);
        expect(tx.regionCode, isNull);
      }
    }
    final cuOnly = await _cuOnly(cuFixture());
    for (final tx in await _scan(cuOnly, '200011012300')) {
      expect(tx.location.status, ReferenceMatchStatus.unknown);
    }
    for (final tx in await _scan(cuOnly, '200011023400')) {
      expect(tx.location.value?.station, '测试站');
    }
  });

  for (final secondRoute in ['测试快线', '测试慢线']) {
    test('CU 同一时段的深圳历史公交线路须一致才能显示 $secondRoute', () async {
      final bytes = cuFixture(
        addRows: (db) {
          db.execute('INSERT INTO bus_routes VALUES(?,?,?,?,?,?,?,?,?,?)', [
            '5180',
            '20ABCDEF',
            secondRoute,
            'M0.J.a',
            2,
            1,
            1735675200000,
            1,
            1,
            jsonEncode(secondRoute),
          ]);
        },
      );
      final knowledge = await _cuOnly(bytes);
      for (final tx in await _scan(knowledge, '518020ABCDEF')) {
        expect(tx.location.candidates, hasLength(2));
        expect(
          tx.location.candidates.map((e) => e.line),
          unorderedEquals(['测试快线', secondRoute]),
        );
        expect(tx.record.terminalHex, '518020ABCDEF');
        if (secondRoute == '测试快线') {
          expect(tx.location.status, ReferenceMatchStatus.matched);
          expect(tx.location.value?.line, '测试快线');
        } else {
          expect(tx.location.status, ReferenceMatchStatus.ambiguous);
          expect(tx.location.value, isNull);
          expect(describeCuTrip(tx).info.line, isNull);
        }
      }
      for (final tx in await _scan(
        knowledge,
        '518020ABCDEF',
        time: '20260501083000',
      )) {
        expect(tx.location.status, ReferenceMatchStatus.unknown);
        expect(tx.location.candidates, isEmpty);
      }
    });
  }

  for (final reverse in [false, true]) {
    test('CU 最长前缀同级站名冲突时保留候选，不取首项或退回较短前缀 $reverse', () async {
      final bytes = cuFixture(
        addRows: (db) {
          var index = 0;
          void add(String prefix, String station) {
            db.execute(
              'INSERT INTO cu_prefix_dictionary VALUES(?,?,?,?,?,?,?,?,?)',
              [
                '2000',
                prefix,
                'station',
                '',
                '示例线',
                station,
                'fixture',
                ++index,
                jsonEncode(['', '示例线', station]),
              ],
            );
          }

          add('2000110', '较短前缀');
          for (final name in reverse ? ['乙站', '甲站'] : ['甲站', '乙站']) {
            add('20001101', name);
            add('20001102', name);
          }
          add('200011013', '唯一长前缀');
        },
      );
      final knowledge = await _cuOnly(bytes);
      final observations = await _scan(knowledge, '200011012300');
      for (final tx in observations) {
        expect(tx.location.status, ReferenceMatchStatus.ambiguous);
        expect(tx.location.value, isNull);
        expect(
          tx.location.candidates.map((e) => e.station),
          unorderedEquals(['甲站', '乙站']),
        );
        expect(describeCuTrip(tx).info.badges, ['站名歧义']);
      }
      for (final tx in await _scan(knowledge, '200011023400')) {
        expect(tx.location.value?.station, '测试站');
      }
      for (final tx in await _scan(knowledge, '200011013300')) {
        expect(tx.location.value?.station, '唯一长前缀');
      }
    });
  }
}

Future<KnowledgeBase> _cuOnly(Uint8List cu) async {
  final fixture = StationFixtureBundle(cu: cu);
  final knowledge = await KnowledgeBase.load(
    StationPackageBundle(rootBundle, {'CU': fixture.packages['CU']!}),
  );
  addTearDown(knowledge.close);
  expect(knowledge.packageHashes, contains('CU'));
  expect(knowledge.packageHashes, isNot(contains('TU')));
  return knowledge;
}

Future<List<CuTransactionView>> _scan(
  KnowledgeBase knowledge,
  String terminal, {
  String time = '20240501083000',
}) async {
  final record = '0001000000000000C806$terminal$time';
  var selected = false;
  final result = (await LocalCardReader((apdu) async {
    final cmd = LocalHex.bytesToHex(apdu);
    if (apdu[1] == 0xA4) {
      selected = cmd == '00A4040009A0000000038698070100';
      return selected ? [0x90, 0] : [0x6A, 0x82];
    }
    if (!selected) return [0x6A, 0x82];
    return LocalHex.hexToBytes(switch (cmd) {
      '00B095001E' =>
        '8698200001260000010220001122334455667788202401012030123100009000',
      '805C000204' => '000027109000',
      '00B201C417' => '${record}9000',
      _ => '6A83',
    });
  }).read())!;
  final view = ScanPresentation(
    TransitReadOutcome(result.parsedCard, applications: result.applications),
    knowledge,
  );
  final database = testDatabase();
  final repository = CardRepository(database);
  final archive = ArchiveController(
    repository,
    const MethodChannelLogExporter(),
    (_) {},
  );
  addTearDown(archive.dispose);
  archive.stage(view, 'cu', DateTime.utc(2026, 12, 27), const []);
  expect(await archive.accept('cu'), isTrue);
  final saved = (await repository.getAllCards()).single;
  final history = await ArchiveHistory(repository).load(saved.id);
  await database.close();
  final rows = [
    view.cityUnionTransactions.single,
    projectCuArchive(history).transactions.single,
  ];
  for (final tx in rows) {
    expect(tx.record.rawHex.replaceAll(' ', ''), record);
    expect(tx.interpretedAmountFen, -200);
  }
  return rows;
}
