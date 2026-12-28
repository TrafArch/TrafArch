import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/scan/application/card_read_coordinator.dart';
import 'package:transit_card_analyzer/features/scan/application/scan_controller.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/platform/nfc/felica_channel.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/published_reference_fixture.dart';
import 'support/online_reference_fixture.dart';
import 'support/test_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('前台重连单独标记静音，正常等卡的通道参数保持不变', () async {
    const channel = MethodChannel('transit_card_analyzer/nfc_foreground');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'waitForTag');
      requests.add(call.arguments);
      return {
        'sessionId': call.arguments['sessionId'],
        'uid': '01020304',
        'technologies': ['IsoDep'],
        'isoDepConnected': true,
        'timestamp': '2026-12-27T05:00:00Z',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const nfc = MethodChannelNfcChannel();
    await nfc.waitForTag('manual');
    await nfc.waitForTag('retry', silentRetry: true);
    await nfc.waitForTag('next');
    expect(requests, [
      {'sessionId': 'manual'},
      {'sessionId': 'retry', 'silentRetry': true},
      {'sessionId': 'next'},
    ]);
  });

  late Directory directory;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  setUp(() {
    directory = Directory.systemTemp.createTempSync('trafarch-contract-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => directory.path);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, null);
    directory.deleteSync(recursive: true);
  });

  test('资料和日志仍在加载时，现场与设置就绪即可等卡，完整初始化仍等待两项', () async {
    final assets = _SlowAssets();
    final logs = _SlowLogStore();
    final channel = _ForegroundSessions()..closeGate.complete();
    final app = AppDependencies(
      channel: channel,
      bundle: assets,
      database: testDatabase(),
      logger: AppLogger(store: logs),
      settingsStore: MemorySettingsStore(),
    );
    addTearDown(app.dispose);
    var complete = false;
    final init = app.init();
    expect(app.init(), same(init));
    final done = init.then((_) => complete = true);
    try {
      await Future.wait([
        assets.started.future,
        logs.started.future,
        app.settings.initialize(),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(complete, isFalse);
      expect(app.recoveryReady, isTrue);
      expect(app.canListen, isTrue);
      final waiting = app.waitForTag();
      final id = channel.pending.keys.single;
      channel.pending[id]!.complete(_tag(id));
      expect((await waiting)?.sessionId, id);
      await app.stopListening();
      expect(channel.closed, [id]);
      assets.ready.complete();
      await app.references.initialize();
      expect(complete, isFalse);
    } finally {
      if (!assets.ready.isCompleted) assets.ready.complete();
      logs.ready.complete();
      await done;
    }
    expect(complete, isTrue);
  });

  test(
    'CU tables can be read without a TU payload and are read-only',
    () async {
      final bundle = StationPackageBundle(rootBundle, {
        'CU': StationFixtureBundle().packages['CU']!,
      });
      final cu = await ReferencePackage.open('CU', bundle: bundle);
      try {
        expect(cu.protocol, 'CU');
        expect(cu.document('card_catalog'), isA<Map>());
        expect(
          () => cu.db.execute('CREATE TABLE forbidden(id INTEGER)'),
          throwsA(anything),
        );
      } finally {
        cu.close();
      }
    },
  );

  test(
    'CU historical bus fallback requires every documented context condition',
    () async {
      final kb = await KnowledgeBase.load(StationFixtureBundle());
      try {
        final repository = kb.cuRepository!;
        final before = DateTime.fromMillisecondsSinceEpoch(1735675199999);
        ReferenceMatchStatus query({
          String region = '5180',
          int? carrier = 1,
          DateTime? at,
          bool enabled = true,
        }) => repository
            .resolveTerminal(
              'FFFFFFFF20ABCDEF',
              CuLookupContext(
                regionCode: region,
                decodedCarrierType: carrier,
                transactionTime: at,
                busLookupEnabled: enabled,
              ),
            )
            .status;
        final hit = repository.resolveTerminal(
          'FFFFFFFF20ABCDEF',
          CuLookupContext(
            regionCode: '5180',
            decodedCarrierType: 1,
            transactionTime: before,
            busLookupEnabled: true,
          ),
        );
        expect(hit.status, ReferenceMatchStatus.matched);
        expect(hit.value!.line, '测试快线');
        expect(hit.value!.sourceKey, '20ABCDEF');
        expect(query(carrier: null, at: before), ReferenceMatchStatus.unknown);
        expect(query(carrier: 6, at: before), ReferenceMatchStatus.unknown);
        expect(query(carrier: 9, at: before), ReferenceMatchStatus.unknown);
        expect(query(region: '1000', at: before), ReferenceMatchStatus.unknown);
        expect(query(at: before, enabled: false), ReferenceMatchStatus.unknown);
        expect(query(), ReferenceMatchStatus.unknown);
        expect(
          query(at: DateTime.fromMillisecondsSinceEpoch(1735675200000)),
          ReferenceMatchStatus.unknown,
        );
      } finally {
        kb.close();
      }
    },
  );

  test(
    'updated TU installs independently of an existing stale cache',
    () async {
      final cache = Directory('${directory.path}/trafarch_reference');
      cache.createSync();
      final stale = File('${cache.path}/tu-${'0' * 64}.sqlite');
      stale.writeAsStringSync('old package');
      final source = StationFixtureBundle();
      final package = await ReferencePackage.open('TU', bundle: source);
      try {
        expect(package.hash, sha256.convert(source.tu).toString());
        expect(
          File('${cache.path}/tu-${package.hash}.sqlite').existsSync(),
          isTrue,
        );
        expect(stale.readAsStringSync(), 'old package');
      } finally {
        package.close();
      }
    },
  );

  test('corrupted asset digest is rejected before installation', () async {
    final source = StationFixtureBundle();
    source.tu[0] ^= 1;
    await expectLater(
      ReferencePackage.open('TU', bundle: source),
      throwsFormatException,
    );
    expect(
      Directory('${directory.path}/trafarch_reference').existsSync(),
      isFalse,
    );
  });

  test('TU table count mismatch rejects a correctly hashed asset', () async {
    final fixture = publishTuFixture(null, {});
    (fixture.spec['tables'] as Map)['regions'] = 1;
    expect(sha256.convert(fixture.bytes).toString(), fixture.spec['sha256']);
    await expectLater(
      ReferencePackage.open(
        'TU',
        bundle: StationPackageBundle(rootBundle, {'TU': fixture}),
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('table count mismatch: regions'),
        ),
      ),
    );
  });

  test(
    'settings serialize concurrent updates and preserve unrelated keys',
    () async {
      final store = FileSettingsStore();
      final file = File('${directory.path}/${FileSettingsStore.fileName}');
      file.writeAsStringSync('custom=keep\n');
      await Future.wait([
        store.write('first', '1'),
        store.write('second', '2'),
      ]);
      expect(await store.read('custom'), 'keep');
      expect(await store.read('first'), '1');
      expect(await store.read('second'), '2');
      expect(directory.listSync().whereType<Directory>(), isEmpty);
    },
  );

  test(
    'unreadable settings are retained and a failed write does not reset them',
    () async {
      final store = FileSettingsStore();
      final file = File('${directory.path}/${FileSettingsStore.fileName}');
      final original = [0xFF, 0xFE, 0xFF];
      file.writeAsBytesSync(original);
      await expectLater(
        store.read('first'),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        store.write('first', '1'),
        throwsA(isA<FileSystemException>()),
      );
      expect(file.readAsBytesSync(), original);
      file.writeAsStringSync('custom=recovered\n');
      await store.write('first', '1');
      expect(await store.read('custom'), 'recovered');
    },
  );

  test(
    'cancelled discovery cannot publish or close its successor session',
    () async {
      final channel = _Sessions();
      final coordinator = _Coordinator();
      final scan = _scan(channel, coordinator);
      addTearDown(scan.dispose);
      final completed = <String>[];
      scan.onCompleted = (_, id, _, _) async => completed.add(id);
      final first = scan.scanOnce();
      final oldId = channel.pending.keys.single;
      await scan.stop();
      final second = scan.scanOnce();
      final newId = channel.pending.keys.last;
      expect(newId.substring(0, 24), oldId.substring(0, 24));
      expect(
        int.parse(newId.substring(24), radix: 16),
        int.parse(oldId.substring(24), radix: 16) + 1,
      );
      channel.pending[oldId]!.complete(_tag(oldId));
      await first;
      expect(channel.closed, everyElement(oldId));
      expect(completed, isEmpty);
      expect(scan.phase, ScanPhase.waiting);
      channel.pending[newId]!.complete(_tag(newId));
      await second;
      expect(completed, [newId]);
      expect(scan.tag!.sessionId, newId);
      expect(scan.phase, ScanPhase.complete);
      expect(coordinator.reads, 1);
    },
  );

  test(
    'physical release precedes the completion and archive callback',
    () async {
      final channel = _Sessions();
      final scan = _scan(channel, _Coordinator());
      addTearDown(scan.dispose);
      final releasedAtPublication = <String>[];
      scan.onCompleted = (_, id, _, isCurrent) async {
        expect(isCurrent(), isTrue);
        releasedAtPublication.addAll(channel.closed);
      };
      final pending = scan.scanOnce();
      final id = channel.pending.keys.single;
      channel.pending[id]!.complete(_tag(id));
      await pending;
      expect(releasedAtPublication, [id]);
      await scan.stop();
      expect(channel.closed, [id]);
    },
  );

  test('mismatched echoed session is rejected before parsing', () async {
    final channel = _Sessions();
    final coordinator = _Coordinator();
    final scan = _scan(channel, coordinator);
    addTearDown(scan.dispose);
    final pending = scan.scanOnce();
    channel.pending.values.single.complete(_tag('wrong-session'));
    await pending;
    expect(scan.phase, ScanPhase.failed);
    expect(scan.error, contains('STALE_SESSION'));
    scan.adapterEnabled();
    expect(scan.phase, ScanPhase.failed);
    expect(scan.error, contains('STALE_SESSION'));
    expect(coordinator.reads, 0);
  });

  for (final code in ['NFC_DISABLED', 'NFC_UNAVAILABLE']) {
    test(
      '$code before native registration leaves no connection to close',
      () async {
        final channel = _Sessions()
          ..closeFailure = PlatformException(code: 'STALE_SESSION');
        final scan = _scan(channel, _Coordinator());
        addTearDown(scan.dispose);
        final pending = scan.scanOnce();
        channel.pending.values.single.completeError(
          PlatformException(code: code),
        );
        await pending;
        expect(scan.error, code);
        expect(scan.releaseError, isNull);
        scan.adapterEnabled();
        expect(scan.phase, ScanPhase.idle);
        expect(scan.error, isNull);
        await scan.stop();
        expect(scan.releaseError, isNull);
        expect(channel.closed, isEmpty);
      },
    );
  }

  for (final foreground in [true, false]) {
    test('会话 ID 登记失败不留下阻止下一次发现的关闭错误，前台=$foreground', () async {
      final channel = _ForegroundSessions()
        ..closeFailure = PlatformException(code: 'STALE_SESSION')
        ..closeGate.complete();
      final scan = _scan(channel, const CardReadCoordinator());
      addTearDown(scan.dispose);
      final attempt = foreground
          ? expectLater(scan.waitForTag(), throwsA(isA<PlatformException>()))
          : scan.scanOnce();
      channel.pending.values.single.completeError(
        PlatformException(code: 'NFC_SCAN_FAILED', message: '无法登记 NFC 会话，请重试'),
      );
      await attempt;
      expect(scan.releaseError, isNull);
      expect(channel.closed, isEmpty);
      channel.closeFailure = null;
      final next = scan.waitForTag();
      expect(channel.pending, hasLength(2));
      final id = channel.pending.keys.last;
      channel.pending[id]!.complete(_tag(id));
      await scan.scanOnce(discovered: await next);
      expect(scan.phase, ScanPhase.complete);
      expect(channel.closed, [id]);
    });
  }

  for (final closeFirst in [true, false]) {
    test('前台等卡被拒绝登记后可重新等卡 closeFirst=$closeFirst', () async {
      final channel = _ForegroundSessions()
        ..closeFailure = PlatformException(code: 'STALE_SESSION');
      final scan = _scan(channel, _Coordinator());
      addTearDown(scan.dispose);
      final waiting = scan.waitForTag();
      final id = channel.pending.keys.single;
      final stopping = scan.stop();
      if (closeFirst) {
        channel.closeGate.complete();
        await stopping;
      }
      channel.pending[id]!.completeError(
        PlatformException(code: 'NFC_DISABLED'),
      );
      expect(await waiting, isNull);
      if (!closeFirst) channel.closeGate.complete();
      await stopping;
      expect(scan.releaseError, isNull);
      expect(scan.listening, isFalse);
      channel.closeFailure = null;
      final next = scan.waitForTag();
      expect(channel.pending, hasLength(2));
      final freshId = channel.pending.keys.last;
      channel.pending[freshId]!.complete(_tag(freshId));
      expect((await next)?.sessionId, freshId);
      await scan.stopListening();
      expect(channel.closed, [id, freshId]);
    });
  }

  for (final failClose in [false, true]) {
    test('前台等卡异常后并发停止等待同一次释放，关闭失败=$failClose', () async {
      final channel = _ForegroundSessions();
      if (failClose) {
        channel.closeFailure = PlatformException(code: 'NFC_CLOSE_FAILED');
      }
      final scan = _scan(channel, _Coordinator());
      addTearDown(scan.dispose);
      final waiting = scan.waitForTag();
      final id = channel.pending.keys.single;
      final failed = expectLater(waiting, throwsA(isA<PlatformException>()));
      channel.pending[id]!.completeError(
        PlatformException(code: 'NFC_SCAN_FAILED', details: {'sessionId': id}),
      );
      await Future<void>.delayed(Duration.zero);
      expect(scan.listening, isFalse);
      var returned = false;
      final stopping = scan.stop().then((_) => returned = true);
      try {
        await Future<void>.delayed(Duration.zero);
        expect(returned, isFalse);
      } finally {
        channel.closeGate.complete();
        await stopping;
        await failed;
      }
      expect(channel.closed, [id]);
      if (failClose) {
        expect(scan.releaseError, contains('NFC_CLOSE_FAILED'));
        expect(await scan.waitForTag(), isNull);
        channel.closeFailure = null;
        await scan.stop();
        expect(channel.closed, [id, id]);
      }
      expect(scan.releaseError, isNull);
    });
  }

  test('前台等卡异常的关闭回执到达前不能启动手动扫描', () async {
    final channel = _ForegroundSessions()
      ..closeFailure = PlatformException(code: 'NFC_CLOSE_FAILED');
    final scan = _scan(channel, _Coordinator());
    addTearDown(scan.dispose);
    final waiting = scan.waitForTag();
    final id = channel.pending.keys.single;
    final failed = expectLater(waiting, throwsA(isA<PlatformException>()));
    channel.pending[id]!.completeError(
      PlatformException(code: 'NFC_SCAN_FAILED', details: {'sessionId': id}),
    );
    await Future<void>.delayed(Duration.zero);
    final retry = scan.scanOnce();
    final launches = channel.pending.length;
    if (launches > 1) channel.pending.values.last.complete(null);
    channel.closeGate.complete();
    await failed;
    await retry;
    expect(launches, 1);
    expect(channel.pending, hasLength(1));
    expect(channel.closed, [id]);
    expect(scan.releaseError, contains('NFC_CLOSE_FAILED'));
  });

  test('前台等卡已登记后断电仍须等待该会话释放成功', () async {
    final channel = _ForegroundSessions()
      ..closeFailure = PlatformException(code: 'NFC_CLOSE_FAILED');
    final scan = _scan(channel, _Coordinator());
    addTearDown(scan.dispose);
    final waiting = scan.waitForTag();
    final id = channel.pending.keys.single;
    channel.closeGate.complete();
    await scan.stopListening();
    channel.pending[id]!.completeError(
      PlatformException(code: 'NFC_DISABLED', details: {'sessionId': id}),
    );
    expect(await waiting, isNull);
    expect(scan.releaseError, contains('NFC_CLOSE_FAILED'));
    expect(await scan.waitForTag(), isNull);
    expect(channel.pending, hasLength(1));
    channel.closeFailure = null;
    await scan.stop();
    expect(channel.closed, [id, id]);
    expect(scan.releaseError, isNull);
  });

  test(
    'late start rejection clears a concurrent stop of the unknown ID',
    () async {
      final channel = _Sessions()
        ..closeFailure = PlatformException(code: 'STALE_SESSION');
      final scan = _scan(channel, _Coordinator());
      addTearDown(scan.dispose);
      final pending = scan.scanOnce();
      final stopping = scan.stop();
      channel.pending.values.single.completeError(
        PlatformException(code: 'NFC_DISABLED'),
      );
      await Future.wait([pending, stopping]);
      expect(scan.releaseError, isNull);
      expect(scan.scanning, isFalse);
    },
  );

  test(
    'adapter disabled after session registration still requires physical close',
    () async {
      final channel = _Sessions()
        ..closeFailure = PlatformException(code: 'NFC_CLOSE_FAILED');
      final scan = _scan(channel, _Coordinator());
      addTearDown(scan.dispose);
      final pending = scan.scanOnce();
      final id = channel.pending.keys.single;
      channel.pending[id]!.completeError(
        PlatformException(code: 'NFC_DISABLED', details: {'sessionId': id}),
      );
      await pending;
      expect(channel.closed, [id]);
      expect(scan.releaseError, contains('NFC_CLOSE_FAILED'));
      scan.adapterEnabled();
      expect(scan.error, isNull);
      expect(scan.releaseError, contains('NFC_CLOSE_FAILED'));
      channel.closeFailure = null;
      await scan.stop();
      expect(channel.closed, [id, id]);
      expect(scan.releaseError, isNull);
    },
  );

  test(
    'release failure remains visible after otherwise successful parsing',
    () async {
      final channel = _Sessions()..closeFailure = StateError('release failed');
      final scan = _scan(channel, _Coordinator());
      addTearDown(scan.dispose);
      final pending = scan.scanOnce();
      channel.pending.values.single.complete(_tag(channel.pending.keys.single));
      await pending;
      expect(scan.outcome, isA<UnsupportedReadOutcome>());
      expect(scan.releaseError, contains('release failed'));
    },
  );
}

ScanController _scan(_Sessions channel, CardReadCoordinator coordinator) =>
    ScanController(
      channel: channel,
      felicaChannel: const MethodChannelFelicaChannel(),
      coordinator: coordinator,
      logEvent: (_) {},
    );

NfcScanResult _tag(String id) => NfcScanResult(
  isoDepConnected: false,
  sessionId: id,
  uid: '01020304',
  technologies: const [],
  timestamp: DateTime.utc(2026),
);

class _SlowAssets extends MissingTestAssets {
  final started = Completer<void>();
  final ready = Completer<void>();

  @override
  Future<ByteData> load(String key) async {
    if (!started.isCompleted) started.complete();
    await ready.future;
    return super.load(key);
  }
}

class _SlowLogStore extends MemoryLogStore {
  final started = Completer<void>();
  final ready = Completer<void>();

  @override
  Future<List<LogStoreEntry>> entries() async {
    started.complete();
    await ready.future;
    return super.entries();
  }
}

class _Sessions implements SessionNfcChannel {
  final pending = <String, Completer<NfcScanResult?>>{};
  final closed = <String>[];
  Object? closeFailure;
  @override
  Future<NfcScanResult?> scanSession(String sessionId) =>
      (pending[sessionId] = Completer<NfcScanResult?>()).future;
  @override
  Future<void> closeSession(String sessionId) async {
    closed.add(sessionId);
    if (closeFailure case final failure?) throw failure;
  }

  @override
  Future<List<int>> exchangeSession(String sessionId, List<int> apdu) async =>
      throw StateError('unexpected I/O');
  @override
  Future<NfcScanResult?> scanOnce() => throw StateError('legacy discovery');
  @override
  Future<void> stopScan() => throw StateError('legacy close');
  @override
  Future<List<int>> transceive(List<int> apdu) =>
      throw StateError('legacy exchange');
}

class _ForegroundSessions extends _Sessions implements ForegroundNfcChannel {
  final closeGate = Completer<void>();

  @override
  Future<NfcScanResult> waitForTag(
    String sessionId, {
    bool silentRetry = false,
  }) async => (await scanSession(sessionId))!;

  @override
  Future<void> closeSession(String sessionId) async {
    await closeGate.future;
    await super.closeSession(sessionId);
  }
}

class _Coordinator extends CardReadCoordinator {
  int reads = 0;
  @override
  Future<CardReadOutcome> read(
    NfcScanResult tag, {
    required Future<List<int>> Function(List<int>) apdu,
    required Future<List<int>> Function(List<int>) felica,
    required void Function(String) onStage,
    required void Function(int) onProgress,
    Future<NfcScanResult?> Function(NfcProbeRadio)? selectRadio,
  }) async {
    reads++;
    return const UnsupportedReadOutcome();
  }
}
