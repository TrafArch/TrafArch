import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/scan/application/card_read_coordinator.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/settings/application/diagnostic_export.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/shared/diagnostics/diagnostic_event.dart';
import 'package:transit_card_analyzer/shared/diagnostics/raw_data_category.dart';

import 'support/app_log_fixture.dart';
import 'support/app_scan_fixture.dart';
import 'support/hex_fixture.dart';
import 'support/test_database.dart';
import 'support/trip_tu_replay.dart';

// Synthetic identities and process bytes; no real passenger information.
const _process = [
  TUnionProcessRecord(
    sfi: 0x1A,
    recordNumber: 1,
    recordName: 'rail',
    raw: [1, 2],
  ),
  TUnionProcessRecord(
    sfi: 0x1A,
    recordNumber: 2,
    recordName: 'bus',
    raw: [3, 4],
  ),
  TUnionProcessRecord(
    sfi: 0x1A,
    recordNumber: 0,
    recordName: 'whole',
    raw: [5],
  ),
  TUnionProcessRecord(
    sfi: 0x1E,
    recordNumber: 7,
    recordName: 'cycle',
    raw: [6, 7],
    recordNumberIsReliable: false,
  ),
  TUnionProcessRecord(
    sfi: 0x1E,
    recordNumber: 8,
    recordName: 'blank',
    raw: [0, 0],
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('逐应用识别后导出保留 TU 和 CU 证据，原始两次卡片信息分别保留', () async {
    final store = MemoryLogStore();
    final app = AppDependencies(
      database: testDatabase(),
      channel: _DualWalletChannel(),
      bundle: MissingTestAssets(),
      logger: AppLogger(store: store),
      settingsStore: MemorySettingsStore({SettingsKeys.loggingEnabled: 'true'}),
    );
    addTearDown(app.dispose);
    await app.init();
    await app.scanOnceForGallery();
    final session = (await app.diagnostics.sessions()).single;
    final raw = store.sessions[session.id]!;
    final json = buildFullDiagnostics([session], DateTime.utc(2027));
    final exported = jsonDecode(json)['sessions'].single as Map;
    final cards = (exported['events'] as List)
        .where((event) => event['type'] == 'card_info')
        .map((event) => event['data'] as Map)
        .toList();
    expect(cards, hasLength(2));
    expect(cards.first['dualApplication'], isTrue);
    expect(cards.last['identificationState'], 'resolved');
    expect(cards.last, isNot(contains('applications')));
    expect(exported['rawJsonl'], raw);
    expect(store.sessions[session.id], raw);

    final summary = exported['cardInfo'] as Map;
    expect(summary['cardName'], cards.last['cardName']);
    expect(summary['identificationState'], 'resolved');
    expect(summary['dualApplication'], isTrue);
    expect(summary['applications'], cards.first['applications']);
    final applications = (summary['applications'] as List).cast<Map>();
    Map wallet(String id) => applications.singleWhere((a) => a['appId'] == id);
    expect(wallet('tu')['balanceFen'], 10000);
    expect(wallet('cu')['balanceFen'], 500);
    expect(wallet('tuCash')['state'], 'selectRejected');
  });

  test('识别摘要不从其他解析器、身份冲突或多份解析结果中补入逐应用证据', () async {
    const source = {
      'identificationState': 'parser',
      'parserId': 'tunion',
      'applicationSerialRaw': '001',
      'dualApplication': true,
      'applications': [
        {'appId': 'cu'},
      ],
    };
    const resolved = {
      'identificationState': 'resolved',
      'parserId': 'tunion',
      'applicationSerialRaw': '001',
    };
    final logger = recordingLogger();
    void record(String id, List<Map<String, Object?>> records) {
      final sink = logger.startSession(id);
      for (final data in records) {
        sink.event('card_info', data: data);
      }
      sink.event('card_info', data: resolved);
      sink.end(DiagnosticOutcome.success);
    }

    record('different', [
      {...source, 'parserId': 'other'},
    ]);
    record('conflict', [
      {...source, 'applicationSerialRaw': '002'},
    ]);
    record('changedAid', [
      {...source, 'selectedAid': 'AABB'},
    ]);
    record('wrongStage', [
      {...source, 'identificationState': 'resolved'},
    ]);
    record('ambiguous', [
      source,
      {...source, 'dualApplication': false},
    ]);
    record('missing', []);
    for (final session in await logger.readSessions()) {
      expect(session.cardInfo, resolved, reason: session.id);
    }
  });

  test('只补充解析阶段的逐应用字段，识别结果的显式值和原始事件保持不变', () async {
    final logger = recordingLogger();
    const parser = {
      'identificationState': 'parser',
      'parserId': 'tunion',
      'dualApplication': false,
      'applications': [
        {'appId': 'tu'},
      ],
      'cardNumber': 'old',
    };
    const resolved = {
      'identificationState': 'resolved',
      'parserId': 'tunion',
      'applications': [],
    };
    final sink = logger.startSession('existing');
    sink.event('card_info', data: parser);
    sink.event('card_info', data: resolved);
    sink.end(DiagnosticOutcome.success);
    final session = (await logger.readSessions()).single;
    expect(session.cardInfo, {...resolved, 'dualApplication': false});
    expect(
      session.events.where((e) => e.type == 'card_info').map((e) => e.data),
      [parser, resolved],
    );
  });

  test('扫描日志和完整JSON保存卡号卡名卡种、分类原始APDU及全部过程记录', () async {
    final logger = recordingLogger();
    final channel = _Channel();
    final scan = testScan(channel, _Coordinator(), diagnostics: logger);
    await scan.scanOnce();
    final session = (await logger.readSessions()).single;
    expect(session.cardInfo?['cardNumber'], '123456');
    expect(session.cardInfo?['applicationSerialRaw'], '000000123456');
    expect(session.cardInfo?['cardName'], '合成交通联合卡');
    expect(session.cardInfo?['cardType'], CardParserIds.tunion);
    expect(session.cardInfo?['cardKindRaw'], '01');
    final exportedText = buildFullDiagnostics([session], DateTime.utc(2026));
    expect(RegExp(r'"raw":\s*\[\s*\n').hasMatch(exportedText), isFalse);
    final full = jsonDecode(exportedText) as Map;
    final exported = (full['sessions'] as List).single as Map;
    expect(exported['cardInfo'], session.cardInfo);
    final apduGroups = (exported['apduGroups'] as List).cast<Map>();
    final frames =
        apduGroups.expand((g) => g['frames'] as List).cast<Map>().toList()
          ..sort((a, b) => (a['index'] as int).compareTo(b['index'] as int));
    expect(frames, hasLength(channel.commands.length));
    for (var i = 0; i < frames.length; i++) {
      expect(frames[i]['command'], channel.commands[i]);
      expect(frames[i]['raw'], [i, 0x90, 0]);
      expect(frames[i]['response'], isA<Map>());
      expect(frames[i]['protocolStage'], '合成TU读取');
    }
    expect(exportedGroup(apduGroups, 'file1A')['frames'][0]['sfi'], 0x1A);
    expect(exportedGroup(apduGroups, 'file1E')['frames'][0]['recordNumber'], 7);
    final processes = (exported['processRecords'] as List).cast<Map>();
    expect(exportedGroup(processes, 'rail1A')['records'][0]['raw'], [1, 2]);
    expect(exportedGroup(processes, 'bus1A')['records'][0]['rawHex'], '03 04');
    expect(
      exportedGroup(processes, 'other1A')['records'][0]['recordNumber'],
      0,
    );
    final cycle = exportedGroup(processes, 'cycle1E')['records'] as List;
    expect(cycle, hasLength(2));
    expect(cycle[0]['recordNumberIsReliable'], isFalse);
    expect(cycle[0]['isDecoded'], isFalse);
    expect(cycle[1]['isBlank'], isTrue);
    expect(exported['rawJsonl'], session.raw);
  });

  test('文件分类保留协议差别：CU的0x1A不冒充TU轨道，FeliCa不按APDU解释', () {
    expect(
      classifyRawCommand([0, 0xB2, 1, 0xD4, 0]).category,
      RawDataCategory.file1A,
    );
    expect(
      classifyRawCommand([0, 0xB2, 1, 0xD4, 0], felica: true).category,
      RawDataCategory.felica,
    );
    expect(classifyRawCommand([0, 0xB0, 0x95, 0, 0]).sfi, 0x15);
    expect(classifyRawCommand([0, 0xB0, 0x15, 0, 0]).sfi, isNull);
    expect(classifyRawCommand([0, 0xB2, 1, 0, 0]).sfi, isNull);
    expect(classifyRawCommand([]).category, RawDataCategory.other);
  });
}

class _Coordinator extends CardReadCoordinator {
  @override
  Future<CardReadOutcome> read(
    NfcScanResult tag, {
    required Future<List<int>> Function(List<int>) apdu,
    required Future<List<int>> Function(List<int>) felica,
    required void Function(String) onStage,
    required void Function(int) onProgress,
    Future<NfcScanResult?> Function(NfcProbeRadio)? selectRadio,
  }) async {
    onStage('合成TU读取');
    for (final command in [
      [0, 0xA4, 4, 0, 1, 0xA0],
      [0x80, 0x5C, 0, 2, 4],
      [0, 0xB0, 0x95, 0, 0],
      [0, 0xB2, 1, 0xD4, 0],
      [0, 0xB2, 7, 0xF4, 0],
    ]) {
      await apdu(command);
    }
    return const TransitReadOutcome(
      ParsedCard(
        parserId: CardParserIds.tunion,
        parserName: '合成交通联合卡',
        info: TUnionCardInfo(applicationSerial: '000000123456', cardKind: '01'),
        transactions: [],
        transitProcessRecords: _process,
      ),
    );
  }
}

class _Channel implements NfcChannel {
  final commands = <List<int>>[];
  @override
  Future<NfcScanResult?> scanOnce() async => NfcScanResult(
    uid: 'UID-is-not-card-number',
    technologies: const ['IsoDep'],
    isoDepConnected: true,
    timestamp: DateTime.utc(2026),
  );
  @override
  Future<List<int>> transceive(List<int> apdu) async {
    final index = commands.length;
    commands.add(List.of(apdu));
    return [index, 0x90, 0];
  }

  @override
  Future<void> stopScan() async {}
}

class _DualWalletChannel extends _Channel {
  final _tu = tripTuFiles(
    '0200290012345678',
    management: tripTuManagement('2900'),
  );
  String? _selected;

  @override
  Future<List<int>> transceive(List<int> apdu) async {
    final key = toHex(apdu);
    if (apdu[1] == 0xA4) {
      _selected = switch (key) {
        '00A4040009A0000000038698070100' => 'cu',
        '00A4040008A00000063201010500' => 'tu',
        _ => null,
      };
      if (_selected != null) return okHex('');
      return _tu[key] ?? const [0x6A, 0x82];
    }
    if (_selected == 'cu') {
      if (apdu[1] == 0x5C) return okHex('000001F4');
      return key == '00B095001E' ? okHex('86223000${'00' * 26}') : [0x6A, 0x83];
    }
    if (_selected != 'tu') return const [0x6A, 0x82];
    if (apdu[1] == 0x5C) return okHex('00002710');
    return _tu[key] ?? const [0x6A, 0x82];
  }
}
