import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/reference_data/data/card_provider_registry_asset.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/memory/memory_platform.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_async.dart';
import 'support/test_database.dart';

class _Logs extends MemoryLogStore {
  int scans = 0;
  @override
  Future<List<LogStoreEntry>> entries() {
    scans++;
    return super.entries();
  }
}

class _Assets extends MissingTestAssets {
  int reads = 0;
  @override
  Future<ByteData> load(String key) {
    reads++;
    // No fallback to a cached rootBundle future created by a different
    // fake clock. Each test owns its entire asynchronous initialization.
    if (key == CardProviderRegistryAsset.path) {
      return Future.value(
        ByteData.sublistView(
          utf8.encode(
            '{"format_version":1,"chip_providers":[],"ic_card_providers":[]}',
          ),
        ),
      );
    }
    return super.load(key);
  }
}

class _Faces extends FileGalleryFaceStore {
  int scans = 0;
  @override
  Future<Set<String>> savedFaceIds() async {
    scans++;
    return {};
  }
}

class _DelayedRecovery extends NoopMemoryPlatform {
  final read = Completer<String?>();
  @override
  Future<String?> readRecovery() => read.future;
}

class _Reader extends Fake implements ForegroundNfcChannel {
  final requested = <String>[];
  final closed = <String>[];
  final tag = Completer<NfcScanResult>();
  @override
  Future<NfcScanResult> waitForTag(
    String sessionId, {
    bool silentRetry = false,
  }) {
    requested.add(sessionId);
    return tag.future;
  }

  @override
  Future<void> closeSession(String sessionId) async {
    closed.add(sessionId);
    tag.completeError(PlatformException(code: 'NFC_STOPPED'));
  }

  @override
  Future<void> stopScan() async {}
}

class _Repository extends CardRepository {
  _Repository(super.db);
  int queries = 0;
  @override
  Future<List<String>> walletDetailCandidates({required int limit}) async {
    queries++;
    expect(limit, 3);
    return const [];
  }
}

class _App extends AppDependencies {
  _App(this.cardRepository, MemoryPlatform memory)
    : super(
        database: cardRepository.db,
        bundle: _Assets(),
        settingsStore: MemorySettingsStore(),
        memoryPlatform: memory,
        logger: AppLogger(store: MemoryLogStore()),
      );
  @override
  final _Repository cardRepository;
}

void main() {
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  setUp(() => messenger.setMockMethodCallHandler(paths, (_) async => null));
  tearDown(() => messenger.setMockMethodCallHandler(paths, null));

  for (final cancel in [true, false]) {
    testWidgets('启动过程中点按等卡，只执行仍有效的一次请求，提前取消=$cancel', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final memory = _DelayedRecovery();
      final reader = _Reader();
      final app = AppDependencies(
        database: testDatabase(),
        channel: reader,
        nfcAdapterStates: const Stream.empty(),
        bundle: _Assets(),
        memoryPlatform: memory,
        settingsStore: MemorySettingsStore(),
        logger: AppLogger(store: MemoryLogStore()),
      );
      await tester.runAsync(() async {
        unawaited(app.init());
        await app.settings.initialize();
      });
      await tester.pumpWidget(
        TransitCardAnalyzerApp(
          createDependencies: () => app,
          enableUpdateChecks: false,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始读取'));
      await tester.pump();
      final controller = await tester
          .widget<FutureBuilder<GalleryController>>(
            find.byType(FutureBuilder<GalleryController>),
          )
          .future!;
      if (cancel) {
        controller.cancelRead();
        await tester.pump();
      }
      expect(reader.requested, isEmpty);
      memory.read.complete(null);
      await pumpUntilGalleryReady(tester, () => app.recoveryReady, '现场恢复完成');
      expect(reader.requested, hasLength(cancel ? 0 : 1));
      if (!cancel) controller.cancelRead();
      await tester.pumpAndSettle();
      expect(reader.requested, hasLength(cancel ? 0 : 1));
      expect(reader.closed, reader.requested);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  for (final leave in [false, true]) {
    testWidgets('外层仍延迟首帧时先恢复会话，提交后才校验资料与清日志，提前离开=$leave', (tester) async {
      final assets = _Assets();
      final logs = _Logs();
      final app = AppDependencies(
        bundle: assets,
        database: testDatabase(),
        logger: AppLogger(store: logs),
        settingsStore: MemorySettingsStore(),
        memoryPlatform: NoopMemoryPlatform(),
      );
      final binding = tester.binding
        ..resetFirstFrameSent()
        ..deferFirstFrame();
      try {
        await tester.pumpWidget(
          TransitCardAnalyzerApp(
            createDependencies: () => app,
            enableUpdateChecks: false,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('开始读取'), findsOneWidget);
        expect(app.recoveryReady, isTrue);
        expect((logs.scans, assets.reads), (0, 0));
        if (leave) await tester.pumpWidget(const SizedBox());
      } finally {
        binding.allowFirstFrame();
      }
      binding.scheduleFrame();
      await tester.pumpAndSettle();
      if (!leave) {
        await pumpUntilGalleryReady(
          tester,
          () => assets.reads > 0,
          '提交后载入内置资料',
        );
      }
      expect(logs.scans, leave ? 0 : 1);
      expect(assets.reads, leave ? 0 : greaterThan(0));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  testWidgets('卡面扫描让出首帧，现场未恢复前不预读前三张详情', (tester) async {
    final memory = _DelayedRecovery();
    final repo = _Repository(testDatabase());
    final faces = _Faces();
    final preferences = GalleryPreferences(faceStore: faces);
    final app = _App(repo, memory);
    addTearDown(preferences.dispose);
    addTearDown(app.dispose);
    var initialized = false;
    unawaited(app.init().then((_) => initialized = true));
    final binding = tester.binding
      ..resetFirstFrameSent()
      ..deferFirstFrame();
    try {
      await tester.pumpWidget(
        GalleryApp(liveApp: app, preferences: preferences),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(faces.scans, 0);
      expect(repo.queries, 0);
    } finally {
      binding.allowFirstFrame();
    }
    binding.scheduleFrame();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(faces.scans, 1);
    expect(repo.queries, 0);
    memory.read.complete(null);
    await tester.pumpAndSettle();
    await pumpUntilGalleryReady(tester, () => initialized, '恢复后结束初始化');
    await tester.pump(const Duration(seconds: 1));
    expect(repo.queries, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
