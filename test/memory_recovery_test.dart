import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/legal_consent_gate.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/pending_card_save.dart';
import 'package:transit_card_analyzer/features/recovery/recovery_state.dart';
import 'package:transit_card_analyzer/features/reference_data/data/card_provider_registry_asset.dart';
import 'package:transit_card_analyzer/features/settings/presentation/firebase_analytics_tile.dart';
import 'package:transit_card_analyzer/platform/memory/memory_platform.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';

import 'package:transit_card_analyzer/shared/diagnostics/diagnostic_event.dart';

import 'support/gallery_actions.dart';
import 'support/test_app.dart';
import 'support/gallery_async.dart';
import 'support/jt_t1179_sample.dart';
import 'support/test_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  AppDependencies appFor(
    _Memory memory, {
    NfcChannel? nfc,
    SettingsStore? settings,
    AppDatabase? database,
  }) {
    final app = AppDependencies(
      database: database ?? testDatabase(),
      memoryPlatform: memory,
      channel: nfc ?? _Nfc(),
      bundle: MissingTestAssets(),
      settingsStore: settings ?? MemorySettingsStore(),
      logger: AppLogger(store: MemoryLogStore()),
    );
    addTearDown(() {
      if (!app.disposed) app.dispose();
    });
    return app;
  }

  for (final saved in ['true', 'false', 'unreadable']) {
    test('冷启动日志偏好已读取后扫码不等待其他设置，未确认时不补记 $saved', () async {
      final settings = _DelayedLogSettings();
      final app = appFor(_Memory(), settings: settings);
      final init = app.init();
      await settings.readingLog.future;
      Future<void> scan() async {
        final accepted = await app.runQrAcquisition((isCurrent) async {
          expect(isCurrent(), isTrue);
          expect(app.parseQrBytes(sampleQr()), isTrue);
        });
        expect(accepted, isTrue);
      }

      await scan();
      expect(await app.diagnostics.sessions(), isEmpty);
      if (saved == 'unreadable') {
        settings.logValue.completeError(StateError('read failed'));
      } else {
        settings.logValue.complete(saved);
      }
      await settings.readingAutoSave.future;
      expect(app.loggingEnabled, saved == 'true');
      await scan();
      final duringStartup = await app.diagnostics.sessions();
      settings.resume.complete();
      await init;
      expect(duringStartup, hasLength(saved == 'true' ? 1 : 0));
      if (saved == 'true') expect(duringStartup.single.isQr, isTrue);
      expect(await app.diagnostics.sessions(), hasLength(duringStartup.length));
    });
  }

  test('冷启动被原生 NFC 拒绝后仍可保存旧卡', () async {
    final previous = _state();
    final memory = _blockedRecovery(previous);
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    final init = app.init();
    await app.settings.initialize();
    final attempt = app.scanOnceForGallery();
    expect(nfc.scans, 1);
    nfc.discovery.completeError(PlatformException(code: 'NFC_DISABLED'));
    await attempt;
    expect(app.scan.failedForNfcAdapter, isTrue);
    memory.blockRead!.complete();
    await init;
    expect(app.recoveredCapture?.canSave, isTrue);
    expect(
      app.recoveredCapture?.pending?.pendingSaveId,
      previous.capture!.pending!.pendingSaveId,
    );
    expect(await app.handleMemoryPressure(true), isTrue);
    expect(
      RecoveryState.decode(memory.text!).capture?.toJson(),
      previous.capture!.toJson(),
    );
  });

  test('冷启动等待读取设置时取消，不丢失旧卡的待保存操作', () async {
    final saved = _state();
    final memory = _blockedRecovery(saved);
    final settings = _DelayedSettings();
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc, settings: settings);
    final init = app.init();
    final attempt = app.scanOnceForGallery();
    await app.stop();
    memory.blockRead!.complete();
    settings.ready.complete();
    await Future.wait([init, attempt]);
    expect(nfc.scans, 0);
    expect(app.pendingRecoveryNavigation, isFalse);
    expect(app.recoveredCapture?.canSave, isTrue);
    expect(
      app.recoveredCapture?.pending?.pendingSaveId,
      saved.capture!.pending!.pendingSaveId,
    );
    expect(await app.handleMemoryPressure(true), isTrue);
    expect(
      RecoveryState.decode(memory.text!).capture?.toJson(),
      saved.capture!.toJson(),
    );
  });

  test('KILL 等待已接受的设置写入，未保存的开关不报告成功', () async {
    final store = _PendingSettings();
    final memory = _Memory();
    final app = appFor(memory, settings: store);
    await app.init();
    final saving = app.setAutoSaveEnabled(true);
    await store.started.future;
    var finished = false;
    final preparation = app.handleMemoryPressure(true).whenComplete(() {
      finished = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(memory.writes, 1);
    expect(finished, isFalse);
    store.release.complete();
    expect(await preparation, isTrue);
    await saving;
    expect(store.values[SettingsKeys.autoSaveEnabled], 'true');
    store.fail = true;
    await app.setAutoSaveEnabled(false);
    expect(await app.handleMemoryPressure(true), isFalse);
    store.fail = false;
    await app.settings.retryUnsavedSettings();
    expect(await app.handleMemoryPressure(true), isTrue);
    expect(store.values[SettingsKeys.autoSaveEnabled], 'false');
  });

  for (final (fail, timing) in [
    (false, '提前'),
    (true, '提前'),
    (false, '稍后'),
    (true, '稍后'),
    (true, '写现场期间完成'),
    (false, '补写二维码'),
    (true, '补写二维码'),
    (true, '清码期间完成'),
  ]) {
    final lateChoice = timing != '提前';
    final settlesFirst = timing.endsWith('完成');
    final clearing = timing == '清码期间完成';
    testWidgets('KILL 等待关闭分析的本地回执和宿主确认，存储失败=$fail，时序=$timing', (tester) async {
      const channel = MethodChannel('transit_card_analyzer/analytics');
      final sdk = Completer<void>();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'isAvailable') return true;
        if (call.arguments == false) await sdk.future;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final store = _PendingSettings()..fail = fail;
      store.values[SettingsKeys.legalConsent] = 'v3:analytics-on';
      final memory = _Memory();
      final app = appFor(memory);
      await tester.runAsync(app.init);
      await tester.pumpWidget(
        LegalConsentGate(settingsStore: store, child: appWithoutUpdates(app)),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(TransitCardAnalyzerApp));
      final scope = AnalyticsPreferenceScope.maybeOf(context)!;
      expect(scope.enabled, isTrue);
      if (clearing) {
        memory.blockRead = Completer<void>();
        unawaited(app.clearQr());
      } else if (lateChoice) {
        memory.blockWrite = Completer<void>();
      } else {
        scope.onChanged!(false);
      }
      bool? result;
      final preparing = app.handleMemoryPressure(true).then((v) => result = v);
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
      }
      expect(memory.writes, clearing ? 0 : 1);
      if (timing == '补写二维码') {
        expect(app.parseQrBytes(sampleQr()), isTrue);
        final first = memory.blockWrite!;
        memory.blockWrite = Completer<void>();
        first.complete();
        await tester.pumpAndSettle();
        expect(memory.writes, 2);
        expect(result, isNull);
      }
      if (lateChoice) {
        scope.onChanged!(false);
        if (!settlesFirst) memory.blockWrite!.complete();
        await tester.pump();
      }
      expect(store.started.isCompleted, isTrue);
      final beforeReceipt = result;
      store.release.complete();
      await tester.pump();
      final beforeHost = result;
      sdk.complete();
      await tester.pumpAndSettle();
      if (settlesFirst) {
        expect(AnalyticsPreferenceScope.maybeOf(context)!.error, isNotNull);
        expect(result, isNull);
        if (clearing) {
          memory.blockRead!.complete();
        } else {
          memory.blockWrite!.complete();
        }
        await tester.pumpAndSettle();
      }
      if (clearing) {
        await tester.waitUntil(() => result != null, '等待清码后的现场写入');
      }
      expect(beforeReceipt, isNull);
      if (!fail) expect(beforeHost, isNull);
      expect(await preparing, !fail);
      expect(
        store.values[SettingsKeys.legalConsent],
        fail ? 'v3:analytics-on' : 'v3:analytics-off',
      );
      if (settlesFirst) {
        // A finished failure belongs only to the affected checkpoint.
        bool? retried;
        final retry = app.handleMemoryPressure(true).then((v) => retried = v);
        await tester.waitUntil(() => retried != null, '等待重新保存现场');
        expect(await retry, isTrue);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test('KILL 区分本次冲刷失败与已经结束的日志错误', () async {
    final store = _TransientLogStore();
    final logger = AppLogger(store: store);
    final memory = _Memory();
    final app = AppDependencies(
      database: testDatabase(),
      memoryPlatform: memory,
      channel: _Nfc(),
      bundle: MissingTestAssets(),
      settingsStore: MemorySettingsStore({SettingsKeys.loggingEnabled: 'true'}),
      logger: logger,
    );
    addTearDown(app.dispose);
    await app.init();
    final first = logger.startSession('failed');
    expect(await app.handleMemoryPressure(true), isFalse);
    expect(memory.text, isNotNull);
    store.fail = false;
    first.end(DiagnosticOutcome.partial);
    await logger.flush();
    expect((await logger.readSessions()).single.incomplete, isTrue);
    await logger.deleteSessions({'failed'});
    logger.startSession('healthy').end(DiagnosticOutcome.success);
    await logger.flush();
    expect(await app.handleMemoryPressure(true), isTrue);
    store.fail = true;
    logger.startSession('failed-again');
    expect(await app.handleMemoryPressure(true), isFalse);
    store.fail = false;
  });

  (RecoveryState, _Memory, _Nfc, AppDependencies) autoSaveScenario() {
    final state = _state();
    final memory = _Memory()..text = state.encode();
    final nfc = _Nfc();
    final app = appFor(
      memory,
      nfc: nfc,
      settings: MemorySettingsStore({SettingsKeys.autoSaveEnabled: 'true'}),
    );
    return (state, memory, nfc, app);
  }

  Future<void> expectEmptyArchive(AppDependencies app) async {
    expect(
      await app.cardRepository.db
          .select(app.cardRepository.db.savedCards)
          .get(),
      isEmpty,
    );
  }

  test('recovery preserves snapshot text and observation time without archive writes', () async {
    final (state, memory, nfc, app) = autoSaveScenario();
    await app.init();
    expect(memory.text, isNull);
    expect(app.recoveredCapture!.snapshotJson, state.capture!.snapshotJson);
    expect(app.recoveredCapture!.pending!.readAt, state.capture!.readAt);
    expect(app.recoveredCapture!.canSave, isTrue);
    expect(app.pendingCardSave, isNull); // No automatic-save dialog or write.
    await expectEmptyArchive(app);
    expect(app.scan.autoScanConsumed, isTrue);
    expect(nfc.scans, 0);
    app.declineRecoveredCapture();
    expect(app.recoveredCapture!.canSave, isFalse);
    expect(await app.handleMemoryPressure(true), isTrue);
    expect(RecoveryState.decode(memory.text!).capture!.canSave, isFalse);
  });

  for (final stamp in [null, 'bad-time', 123, '2026-11-31T09:10:00Z']) {
    test('旧现场缺少有效待保存时间时按本次读取时间入库，不覆盖更新的余额 $stamp', () async {
      final state = _state();
      final data = jsonDecode(state.encode());
      final pending = data['capture']['pending'] as Map;
      pending['readAt'] = stamp;
      pending['balanceFen'] = 350;
      pending['currencyCode'] = 'CNY';
      final app = appFor(_Memory()..text = jsonEncode(data));
      final item = state.capture!.pending!;
      final newer = state.capture!.readAt.add(const Duration(days: 1));
      await app.cardRepository.saveIdentity(
        fingerprint: item.fingerprint,
        identity: item.identity,
        balanceFen: 1250,
        currencyCode: 'CNY',
        readAt: newer,
      );
      await app.init();
      expect(await app.saveRecoveredCapture(), ArchiveSaveResult.updated);
      final saved = (await app.cardRepository.exportDocuments()).single;
      expect(saved.card.balanceFen, 1250);
      expect(saved.card.lastReadAt, newer.millisecondsSinceEpoch);
      final original = state.capture!.readAt.millisecondsSinceEpoch;
      expect(
        saved.batches.map((batch) => batch.readAt),
        unorderedEquals([original, newer.millisecondsSinceEpoch]),
      );
      final older = saved.batches.singleWhere(
        (batch) => batch.readAt == original,
      );
      expect(older.parseVersion, 7);
      final payload = jsonDecode(older.payloadJson);
      expect(payload['futureField'], 17);
      expect(payload['observations']['balanceFen'], 350);
    });
  }

  for (final conflict in ['读取时间', '采集标识']) {
    test('恢复时待保存记录与现场的$conflict冲突，不能覆盖卡包中更新的余额', () async {
      final state = _state();
      final wire = jsonDecode(state.encode()) as Map;
      final capture = wire['capture'] as Map;
      final pending = capture['pending'] as Map;
      final item = state.capture!.pending!;
      final newer = state.capture!.readAt.add(const Duration(days: 1));
      final snapshot = jsonDecode(capture['snapshotJson'] as String) as Map;
      snapshot['captureAttemptId'] = item.pendingSaveId;
      capture['snapshotJson'] = jsonEncode(snapshot);
      pending['balanceFen'] = 350;
      pending['currencyCode'] = 'CNY';
      if (conflict == '读取时间') {
        pending['readAt'] = newer
            .add(const Duration(days: 1))
            .toUtc()
            .toIso8601String();
      } else {
        pending['id'] = 'another-read';
      }
      wire['qrBytes'] = sampleQr();
      final app = appFor(_Memory()..text = jsonEncode(wire));
      await app.cardRepository.saveIdentity(
        fingerprint: item.fingerprint,
        identity: item.identity,
        balanceFen: 1250,
        currencyCode: 'CNY',
        readAt: newer,
      );
      await app.init();
      final result = await app.saveRecoveredCapture();
      final saved = (await app.cardRepository.exportDocuments()).single;
      expect(saved.card.balanceFen, 1250);
      expect(saved.card.lastReadAt, newer.millisecondsSinceEpoch);
      expect(saved.batches, hasLength(1));
      expect(result, ArchiveSaveResult.stale);
      expect(app.recoveredCapture?.canSave, isFalse);
      expect(app.recoveredCapture?.pending, isNull);
      expect(app.recoveredCapture?.snapshotJson, capture['snapshotJson']);
      expect(app.recoveredCapture?.frames, state.capture!.frames);
      expect(app.qrRaw, sampleQr());
    });
  }

  test('现场摘要时间失效时复用同一次待保存时间，两者都不可用时拒绝猜测', () {
    final capture = _state().capture!;
    final wire = capture.toJson()..['readAt'] = '2026-11-31T09:10:00Z';
    expect(RecoveryCapture.fromJson(wire).readAt, capture.readAt);
    wire.remove('readAt');
    expect(RecoveryCapture.fromJson(wire).readAt, capture.readAt);
    (wire['pending'] as Map)['readAt'] = '2026-02-30T00:00:00';
    expect(() => RecoveryCapture.fromJson(wire), throwsFormatException);
  });

  test('checkpoint timestamps unambiguously identify the read instant', () {
    final capture = _state().capture!;
    final wire = capture.toJson();
    final pending = wire['pending'] as Map<String, Object?>;
    final instant = capture.readAt.toUtc();
    expect(wire['readAt'], instant.toIso8601String());
    expect(pending['readAt'], instant.toIso8601String());

    // An older checkpoint without an offset still has local-time semantics.
    wire['readAt'] = pending['readAt'] = capture.readAt.toIso8601String();
    final legacy = RecoveryCapture.fromJson(wire);
    expect(legacy.readAt, capture.readAt);
    expect(legacy.pending!.readAt, capture.readAt);
    wire['readAt'] = pending['readAt'] = '2026-12-07T10:00:00+08:00';
    final restored = RecoveryCapture.fromJson(wire);
    expect(restored.readAt.toUtc(), DateTime.utc(2026, 12, 7, 2));
    expect(restored.pending!.readAt!.toUtc(), restored.readAt.toUtc());
    pending['readAt'] = '2026-12-07T02:00:00Z';
    expect(RecoveryCapture.fromJson(wire).canSave, isTrue);
  });

  test('KILL does not wait for ten-second NFC close and stale discovery cannot publish', () async {
    final memory = _Memory();
    final nfc = _Nfc()..blockClose = true;
    final app = appFor(memory, nfc: nfc);
    await app.init();
    final reading = app.scanOnce();
    expect(app.scanning, isTrue);
    final clock = Stopwatch()..start();
    expect(await app.handleMemoryPressure(true), isTrue);
    expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
    final capture = RecoveryState.decode(memory.text!).capture!;
    expect(capture.interrupted, isTrue);
    expect(capture.canSave, isFalse);
    expect(app.scanning, isFalse);
    nfc.discover('original');
    expect(app.lastResult, isNull);
    nfc.closed.complete();
    await reading;
    expect(app.lastResult, isNull);
  });

  Future<void> restoreGallery(WidgetTester tester, AppDependencies app) async {
    await tester.runAsync(app.init);
    await tester.mountAndSettle(GalleryApp(liveApp: app));
  }

  testWidgets(
    '2.x restores frozen read on all three surfaces without NFC or auto-save',
    (tester) async {
      tester.view.physicalSize = const Size(412, 892);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final (state, _, nfc, app) = autoSaveScenario();
      await restoreGallery(tester, app);
      expect(app.recoveryTab, 1);
      expect(find.text('测试交通卡'), findsWidgets);
      expect(find.text('保存卡片'), findsNothing);
      await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
      expect(app.recoveryTab, 3);
      expect(find.text('测试交通卡'), findsWidgets);
      await tester.tapAndSettle(find.byKey(const ValueKey('nav-home')));
      expect(find.text('保存卡片'), findsOneWidget);
      expect(app.recoveredCapture!.snapshotJson, state.capture!.snapshotJson);
      expect(app.pendingCardSave, isNull);
      expect(await tester.runAsync(app.cardRepository.getAllCards), isEmpty);
      expect(nfc.scans, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'interrupted discovery returns to a retry prompt after recovery',
    (tester) async {
      final now = DateTime.now();
      final memory = _Memory()
        ..text = RecoveryState(
          savedAt: now,
          tab: 0,
          capture: RecoveryCapture(
            readAt: now,
            summary: const {},
            frames: const [],
            interrupted: true,
          ),
        ).encode();
      final restored = appFor(memory);
      await tester.runAsync(restored.init);
      expect(restored.recoveredCapture!.interrupted, isTrue);
      await tester.mountAndSettle(GalleryApp(liveApp: restored));
      expect(find.text('重新读取'), findsOneWidget);
      expect(find.textContaining('上次读取已中断'), findsOneWidget);
      expect(find.textContaining('读取完成'), findsNothing);
      expect(find.text('上次读取的交通卡'), findsNothing);
      expect(find.text('保存卡片'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('TRIM keeps current evidence and unsaved capture', () async {
    final memory = _Memory()..text = _state().encode();
    final app = appFor(memory);
    await app.init();
    final capture = app.recoveredCapture;
    expect(await app.handleMemoryPressure(false), isTrue);
    expect(identical(app.recoveredCapture, capture), isTrue);
    expect(app.recoveredCapture!.canSave, isTrue);
    expect(memory.writes, 0);
  });

  test('completed live read becomes a frozen recovery capture without auto-archiving', () async {
    final memory = _Memory();
    final app = appFor(memory);
    await app.init();
    const outcome = TransitReadOutcome(
      ParsedCard(
        parserId: CardParserIds.tunion,
        parserName: '交通联合',
        transactions: [],
        selectedAidHex: 'A000000632010105',
        info: TUnionCardInfo(
          applicationSerial: '03100000000000000001',
          balanceFen: 1234,
        ),
      ),
    );
    final readAt = DateTime(2026, 11, 4, 10);
    app.scan.outcome = outcome;
    await app.scan.onCompleted!(
      outcome,
      'original-attempt',
      readAt,
      () => true,
    );
    final original = app.pendingCardSave!;
    expect(await app.handleMemoryPressure(true), isTrue);
    final restored = RecoveryState.decode(memory.text!).capture!;
    expect(restored.canSave, isTrue);
    expect(restored.snapshotJson, original.sessionDataJson);
    expect(restored.pending!.pendingSaveId, 'original-attempt');
    expect(restored.pending!.readAt, readAt);
    expect(restored.readAt, readAt);
    await expectEmptyArchive(app);
  });

  test('内存回收时同一份大快照只占一份空间，恢复后仍可保存完整原文', () async {
    final original = _state();
    final capture = original.capture!;
    final item = capture.pending!;
    final snapshot = jsonEncode({
      ...jsonDecode(capture.snapshotJson!) as Map,
      'futureEvidence': 'A' * (4 * 1024 * 1024),
    });
    final memory = _Memory();
    final app = appFor(memory);
    await app.init();
    app.recoveredCapture = RecoveryCapture(
      readAt: capture.readAt,
      summary: capture.summary,
      frames: capture.frames,
      snapshotJson: snapshot,
      canSave: true,
      pending: PendingCardSave(
        pendingSaveId: item.pendingSaveId,
        readAt: item.readAt,
        fingerprint: item.fingerprint,
        identity: item.identity,
        sessionDataJson: snapshot,
      ),
    );
    expect(await app.handleMemoryPressure(true), isTrue);
    final restored = RecoveryState.decode(memory.text!).capture!;
    expect(restored.canSave, isTrue);
    expect(restored.snapshotJson == snapshot, isTrue);
    expect(restored.pending!.sessionDataJson == snapshot, isTrue);
    expect(restored.frames, capture.frames);
  });

  String largeCheckpoint() {
    final checkpoint = jsonDecode(_state().encode()) as Map;
    final wire = checkpoint['capture'] as Map;
    final original = jsonDecode(wire['snapshotJson'] as String) as Map;
    wire['snapshotJson'] = jsonEncode({
      ...original,
      'futureEvidence': '读' * 128000,
    });
    checkpoint['route'] = '/settings';
    return jsonEncode(checkpoint);
  }

  test('启动恢复大快照时允许先处理用户导航，保留完整待保存证据', () async {
    final text = largeCheckpoint();
    final snapshot = jsonDecode(text)['capture']['snapshotJson'];
    final memory = _Memory()..text = text;
    final app = appFor(memory);
    await app.settings.initialize();
    final initializing = app.init();
    // Simulate a navigation event in the first turn after storage responded.
    await Future<void>.delayed(Duration.zero);
    expect(memory.text == text, isTrue);
    expect(app.recoveredCapture, isNull);
    app.claimStartupNavigation();
    await initializing;
    expect(memory.text, isNull);
    expect(app.pendingRecoveryNavigation, isFalse);
    final restored = app.recoveredCapture!;
    expect(restored.canSave, isTrue);
    expect(restored.snapshotJson == snapshot, isTrue);
    expect(restored.pending!.sessionDataJson == snapshot, isTrue);
    expect(restored.frames, _state().capture!.frames);
  });

  test('后台还在解码时退出，下一实例仍可恢复原来的大快照', () async {
    final text = largeCheckpoint();
    final memory = _Memory()..text = text;
    final archive = testDatabase();
    final first = appFor(memory, database: archive);
    await first.settings.initialize();
    final loading = first.init();
    await Future<void>.delayed(Duration.zero);
    expect(await first.handleMemoryPressure(true), isFalse);
    first.dispose();
    await loading;
    expect(first.recoveryReady, isFalse);
    expect(memory.writes, 0);
    expect(memory.text == text, isTrue);
    final next = appFor(memory, database: archive);
    await next.init();
    expect(next.recoveredCapture?.canSave, isTrue);
    expect(next.recoveredCapture?.snapshotJson?.contains('读' * 128000), isTrue);
    expect(memory.text, isNull);
  });

  test('冷启动等待设置时退出，下一实例仍能恢复待保存的现场', () async {
    final previous = _state();
    final memory = _Memory()..text = previous.encode();
    final settings = _DelayedSettings();
    final archive = testDatabase();
    final first = appFor(memory, settings: settings, database: archive);
    final loading = first.init();
    await Future<void>.delayed(Duration.zero);
    expect(first.pendingRecoveryNavigation, isTrue);
    expect(first.recoveryReady, isFalse);
    expect(await first.handleMemoryPressure(true), isFalse);
    first.dispose();
    settings.ready.complete();
    await loading;
    final next = appFor(memory, database: archive);
    await next.init();
    expect(next.recoveredCapture?.toJson(), previous.capture!.toJson());
    expect(next.recoveryTab, previous.tab);
    expect(memory.text, isNull);
  });

  for (final clear in [true, false]) {
    test('冷启动等待设置不阻塞${clear ? '清除' : '更换'}乘车码，退出后保留待保存的卡片', () async {
      final previous = _state();
      final original = sampleQr();
      final next = clear ? null : (sampleQr()..[131] = 0x42);
      final memory = _Memory()
        ..text = jsonEncode({
          ...jsonDecode(previous.encode()) as Map,
          'qrBytes': original,
          'qrCapturedAt': DateTime.utc(2026, 11, 4).toIso8601String(),
          'futureField': 17,
        });
      final settings = _DelayedSettings();
      final first = appFor(memory, settings: settings);
      final loading = first.init();
      try {
        await Future<void>.delayed(Duration.zero);
        expect(first.recoveryReady, isFalse);
        expect(first.qrRaw, original);
        if (next == null) {
          unawaited(first.clearQr());
        } else {
          expect(first.parseQrBytes(next), isTrue);
        }
        await Future<void>.delayed(Duration.zero);
        expect(first.qrRaw, next);
        expect(first.recoveryReady, isFalse);
        final checkpoint = RecoveryState.decode(memory.text!);
        expect(checkpoint.qrBytes, next);
        expect(checkpoint.qrCapturedAt, first.qr.capturedAt);
        expect(jsonDecode(memory.text!)['futureField'], 17);
        expect(await first.qrCheckpointSaved, isTrue);
        first.dispose();
        final reopened = appFor(memory, database: first.cardRepository.db);
        await reopened.init();
        expect(reopened.qrRaw, next);
        expect(reopened.recoveredCapture?.toJson(), previous.capture!.toJson());
      } finally {
        if (!first.disposed) first.dispose();
        settings.ready.complete();
        await loading;
      }
    });
  }

  test('等待设置时清码尚未写完，就绪回调触发的 KILL 最后写入完整现场', () async {
    final previous = _state();
    final memory = _Memory()
      ..text = jsonEncode({
        ...jsonDecode(previous.encode()) as Map,
        'qrBytes': sampleQr(),
      })
      ..blockWrite = Completer<void>();
    final settings = _DelayedSettings();
    final app = appFor(memory, settings: settings, nfc: _ForegroundNfc());
    Future<bool>? checkpoint;
    app.addListener(() {
      if (!app.recoveryReady || checkpoint != null) return;
      app.recoveryRoute = '/qr';
      checkpoint = app.handleMemoryPressure(true);
    });
    final loading = app.init();
    try {
      await Future<void>.delayed(Duration.zero);
      unawaited(app.clearQr());
      await Future<void>.delayed(Duration.zero);
      expect(memory.writes, 1);
      settings.ready.complete();
      await Future<void>.delayed(Duration.zero);
      expect(app.recoveryReady, isTrue);
      expect(checkpoint, isNotNull);
      expect(memory.writes, 1);
    } finally {
      if (!settings.ready.isCompleted) settings.ready.complete();
      memory.blockWrite!.complete();
      await loading;
    }
    expect(await checkpoint, isTrue);
    expect(memory.writes, 2);
    final saved = RecoveryState.decode(memory.text!);
    expect(saved.route, '/qr');
    expect(saved.qrBytes, isNull);
    expect(saved.capture?.toJson(), previous.capture!.toJson());
  });

  test('冷启动清理旧现场不阻塞等卡，就绪时的回收写入不会被清除', () async {
    final previous = _state();
    final memory = _SlowClear()..text = previous.encode();
    final app = appFor(memory, nfc: _ForegroundNfc());
    bool? canListen;
    Future<bool>? checkpoint;
    app.addListener(() {
      if (!app.recoveryReady || canListen != null) return;
      canListen = app.canListen;
      app.recoveryRoute = '/settings';
      checkpoint = app.handleMemoryPressure(true);
    });
    final loading = app.init();
    try {
      await memory.clearing.future;
      await Future<void>.delayed(Duration.zero);
      expect(canListen, isTrue);
      expect(memory.writes, 0);
    } finally {
      memory.release.complete();
      await loading;
    }
    expect(await checkpoint, isTrue);
    final saved = RecoveryState.decode(memory.text!);
    expect(saved.route, '/settings');
    expect(saved.capture?.toJson(), previous.capture!.toJson());
  });

  test('去重后的唯一快照缺失时不把不完整读取当作旧现场保存', () async {
    final wire = jsonDecode(_state().encode()) as Map;
    (wire['capture'] as Map).remove('snapshotJson');
    final reopened = appFor(_Memory()..text = jsonEncode(wire));
    await reopened.init();
    expect(await reopened.saveRecoveredCapture(), ArchiveSaveResult.stale);
    expect(await reopened.cardRepository.getAllCards(), isEmpty);
    expect(reopened.recoveryNotice, contains('无法恢复'));
  });

  test('旧版无快照的完整摘要和帧仍可恢复', () {
    final original = _state().capture!;
    final wire = original.toJson();
    wire.remove('snapshotJson');
    wire['pending'] = {
      'id': 'legacy',
      'fingerprint': 'TU::001234',
      'snapshot': null,
      'identity': {'cardType': 'tunion', 'source': 'legacy'},
    };
    final restored = RecoveryCapture.fromJson(wire);
    expect(restored.summary, original.summary);
    expect(restored.frames, original.frames);
    expect(restored.canSave, isTrue);
  });

  test('去重后仍超过 8 MiB 的现场不截断原文，按 UTF-8 字节拒绝写入', () {
    final state = RecoveryState(
      savedAt: DateTime.now(),
      tab: 0,
      capture: RecoveryCapture(
        readAt: DateTime.now(),
        summary: {'cardName': '卡' * (3 * 1024 * 1024)},
        frames: const [],
      ),
    );
    expect(state.encode, throwsFormatException);
  });

  for (final missing in ['snapshot', 'snapshotJson']) {
    test('现场缺少 $missing 时用另一份原始快照恢复和保存', () async {
      final original = _state();
      final text = original.capture!.snapshotJson!;
      final wire = jsonDecode(original.encode()) as Map;
      final capture = wire['capture'] as Map;
      final pending = capture['pending'] as Map;
      // Legacy checkpoints put the same text on both sides.
      pending.remove('usesSharedSnapshot');
      pending['snapshot'] = text;
      (missing == 'snapshot' ? pending : capture).remove(missing);
      final memory = _Memory()..text = jsonEncode(wire);
      final app = appFor(memory);
      await app.init();
      expect(app.recoveredCapture?.snapshotJson, text);
      expect(app.recoveredCapture?.canSave, isTrue);
      expect(await app.cardRepository.getAllCards(), isEmpty);
      await app.saveRecoveredCapture();
      final doc = (await app.cardRepository.exportDocuments()).single;
      final batch = doc.batches.single;
      expect(batch.parseVersion, 7);
      final saved = jsonDecode(batch.payloadJson) as Map;
      expect(saved['rawEvidence'], jsonDecode(text)['rawEvidence']);
      expect(saved['futureField'], 17);
      expect(app.recoveredCapture?.pending?.sessionDataJson, text);
    });
  }

  test('现场的两份快照冲突或仅存的快照损坏时不拼接证据', () {
    final wire = jsonDecode(_state().encode()) as Map;
    final capture = wire['capture'] as Map<String, dynamic>;
    final pending = capture['pending'] as Map;
    pending['snapshot'] = CardSessionSnapshot(parseVersion: 3).encode();
    expect(() => RecoveryCapture.fromJson(capture), throwsFormatException);
    capture.remove('snapshotJson');
    pending['snapshot'] = 'invalid';
    expect(() => RecoveryCapture.fromJson(capture), throwsFormatException);
  });

  test(
    'explicit save keeps captured parser version and original observation time',
    () async {
      final state = _state();
      final memory = _Memory()..text = state.encode();
      final app = appFor(memory);
      await app.init();
      await app.saveRecoveredCapture();
      expect(app.recoveredCapture!.canSave, isFalse);
      final saved = await app.cardRepository.db
          .select(app.cardRepository.db.savedCards)
          .getSingle();
      expect(saved.lastReadAt, state.capture!.readAt.millisecondsSinceEpoch);
      final batch = await app.cardRepository.db
          .select(app.cardRepository.db.cardReadBatches)
          .getSingle();
      expect(batch.parseVersion, 7);
      // Existing archive save policy adds observation metadata on explicit
      // confirmation. Original recovery text and evidence stay unchanged.
      expect(app.recoveredCapture!.snapshotJson, state.capture!.snapshotJson);
      final payload = jsonDecode(batch.payloadJson) as Map;
      final original = jsonDecode(state.capture!.snapshotJson!) as Map;
      expect(payload['rawEvidence'], original['rawEvidence']);
      expect(payload['futureField'], 17);
    },
  );

  test('failed or stalled persistence reports failure and does not accept a new scan during preparation', () async {
    final memory = _Memory();
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    await app.init();
    memory.blockWrite = Completer<void>();
    final result = app.handleMemoryPressure(true);
    await app.scanOnce();
    expect(nfc.scans, 0);
    expect(await result, isFalse);
    memory.blockWrite!.complete();
  });

  for (final read in [true, false]) {
    test('恢复文件${read ? '读取' : '清理'}短暂失败不丢失已取得的待保存现场', () async {
      final previous = _state();
      final memory = _Memory()
        ..text = previous.encode()
        ..failedReads = read ? 1 : 0
        ..failedClears = read ? 0 : 1;
      final app = appFor(memory);
      await app.init();
      expect(app.recoveredCapture?.canSave, isTrue);
      expect(app.recoveredCapture?.toJson(), previous.capture!.toJson());
      expect(memory.text, isNull);
      expect(await app.cardRepository.getAllCards(), isEmpty);
    });
  }

  test('无法读取现场时保留原文件，下一次内存回收和等待取消都不能覆盖它', () async {
    final previous = _state().encode();
    final memory = _Memory()
      ..text = previous
      ..failedReads = 10;
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    await app.init();
    expect(app.recoveryReady, isTrue);
    expect(app.recoveredCapture, isNull);
    expect(memory.text, previous);
    expect(await app.handleMemoryPressure(true), isFalse);
    expect(memory.writes, 0);
    final scan = app.scanOnce();
    nfc.discovery.complete(null);
    await scan;
    expect(memory.text, previous);
    expect(await app.handleMemoryPressure(true), isFalse);
    final database = app.cardRepository.db;
    app.dispose();
    memory.failedReads = 0;
    final reopened = appFor(memory, database: database);
    await reopened.init();
    expect(reopened.recoveredCapture?.canSave, isTrue);
    expect(memory.text, isNull);
  });

  testWidgets('首页说明待保存身份冲突的结果只能查看，读到新卡后撤下提示', (tester) async {
    final wire = jsonDecode(_state().encode()) as Map;
    wire['tab'] = 0;
    wire['capture']['pending']['readAt'] = '2026-11-05T09:10:00Z';
    final nfc = _Nfc();
    final app = appFor(_Memory()..text = jsonEncode(wire), nfc: nfc);
    await restoreGallery(tester, app);
    expect(app.recoveredCapture?.canSave, isFalse);
    expect(app.recoveredCapture?.frames, isNotEmpty);
    expect(find.text('保存到卡包'), findsNothing);
    expect(find.textContaining('只能查看'), findsOneWidget);
    expect(find.textContaining('重新贴卡'), findsOneWidget);
    await tester.runAsync(() async {
      final scan = app.scanOnce();
      nfc.discover('new-tag');
      await scan;
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('只能查看'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首页在贴卡替换未读现场前提示重试，读到实卡后撤下提示', (tester) async {
    final previous = _state().encode();
    final memory = _Memory()
      ..text = previous
      ..failedReads = 10;
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    await restoreGallery(tester, app);
    expect(find.textContaining('暂时无法读取上次现场'), findsOneWidget);
    expect(find.textContaining('重启应用'), findsOneWidget);
    expect(find.textContaining('贴卡会替换'), findsOneWidget);
    expect(find.text('开始读取'), findsOneWidget);
    expect(memory.text, previous);
    expect(nfc.scans, 0);
    await tester.runAsync(() async {
      final scan = app.scanOnce();
      nfc.discover('new-tag');
      await scan;
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('暂时无法读取上次现场'), findsNothing);
    expect(memory.text, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('读到新的实体卡后允许替换无法恢复的旧现场', () async {
    final memory = _Memory()
      ..text = _state().encode()
      ..failedReads = 10;
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    await app.init();
    final scan = app.scanOnce();
    nfc.discover('new-tag');
    await scan;
    expect(await app.handleMemoryPressure(true), isTrue);
    expect(memory.writes, 1);
    expect(memory.text, isNot(contains('captured-attempt')));
  });

  for (final (outcome, rollback, hasCopy) in [
    ('提交后清除旧现场', false, true),
    ('回滚后保留原文件', true, true),
    ('回滚后补存唯一副本', true, false),
    ('新实例接管', false, true),
  ]) {
    test('KILL 等待恢复卡写入期间退出，$outcome', () async {
      final gate = _BlockedCardInsert();
      final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
      addTearDown(db.close);
      final previous = _state();
      final memory = _Memory()..text = previous.encode();
      final first = appFor(memory, database: db);
      await first.init();
      await expectEmptyArchive(first);
      if (outcome == '新实例接管') {
        expect(first.parseQrBytes(sampleQr()..[131] = 0x42), isTrue);
        expect(await first.qrCheckpointSaved, isTrue);
      }
      if (hasCopy) {
        expect(await first.handleMemoryPressure(true), isTrue);
      }
      gate.armed = true;
      final saving = first.saveRecoveredCapture();
      await gate.entered.future;
      final kill = first.handleMemoryPressure(true);
      first.dispose();
      String? expected = rollback ? memory.text : null;
      try {
        if (outcome == '新实例接管') {
          final nfc = _Nfc();
          final next = appFor(memory, nfc: nfc, database: db);
          await next.init();
          final reading = next.scanOnce();
          nfc.discover('new-tag');
          await reading;
          expect(next.parseQrBytes(sampleQr()), isTrue);
          expect(await next.handleMemoryPressure(true), isTrue);
          expected = memory.text!;
        }
      } finally {
        if (rollback) {
          gate.release.completeError(StateError('archive insert failed'));
        } else {
          gate.release.complete();
        }
      }
      expect(
        await saving,
        rollback ? ArchiveSaveResult.failed : ArchiveSaveResult.created,
      );
      final acknowledged = await kill;
      await Future<void>.delayed(Duration.zero);
      if (hasCopy) expect(memory.text == expected, isTrue);
      expect(acknowledged, isFalse);
      final reopened = appFor(memory, database: db);
      await reopened.init();
      if (rollback) {
        expect(reopened.recoveredCapture?.canSave, isTrue);
        expect(reopened.recoveredCapture?.toJson(), previous.capture!.toJson());
        await expectEmptyArchive(reopened);
      } else {
        expect(await reopened.cardRepository.getAllCards(), hasLength(1));
        if (outcome == '新实例接管') {
          expect(reopened.qrRaw, sampleQr());
          expect(reopened.recoveredCapture?.pending, isNull);
        } else {
          expect(reopened.recoveredCapture, isNull);
        }
      }
    });
  }

  for (final scenario in [
    '已有副本',
    '启动已消费',
    '旧码无获取时间',
    '换码',
    '清码',
    '未再次回收',
    '其他卡片',
    '过期',
    '暂时写入失败',
    '持续写入失败',
  ]) {
    test('恢复卡提交期间退出，独立乘车码跟随本次回收请求和最后选择 $scenario', () async {
      final gate = _BlockedCardInsert();
      final db = AppDatabase(NativeDatabase.memory().interceptWith(gate));
      addTearDown(db.close);
      final original = sampleQr();
      final memory = _Memory()
        ..text = jsonEncode({
          ...jsonDecode(_state().encode()) as Map,
          if (scenario == '旧码无获取时间') 'qrBytes': original,
        });
      final app = appFor(memory, database: db);
      await app.init();
      final captured = DateTime.utc(2026, 12, 1, 10, 6, 50, 123, 456);
      if (scenario != '旧码无获取时间') {
        expect(app.parseQrBytes(original, capturedAt: captured), isTrue);
        expect(await app.qrCheckpointSaved, isTrue);
      }
      if (scenario != '启动已消费') {
        expect(await app.handleMemoryPressure(true), isTrue);
      }
      gate.armed = true;
      final save = app.saveRecoveredCapture();
      await gate.entered.future;
      final kill = scenario == '未再次回收' ? null : app.handleMemoryPressure(true);
      final next = sampleQr()..[131] = 0x42;
      final later = captured.add(const Duration(minutes: 1));
      String? unrelated;
      try {
        if (scenario == '已有副本') {
          memory.blockWrite = Completer<void>();
        } else if (scenario == '清码') {
          expect(await app.clearQr(), isTrue);
        } else if (scenario == '换码') {
          expect(app.parseQrBytes(next, capturedAt: later), isTrue);
          expect(await app.qrCheckpointSaved, isTrue);
        } else if (scenario == '暂时写入失败' || scenario == '持续写入失败') {
          memory.failedWrites = scenario == '暂时写入失败' ? 1 : 2;
        } else if (scenario == '其他卡片' || scenario == '过期') {
          final previous = jsonDecode(memory.text!) as Map;
          if (scenario == '其他卡片') {
            previous['capture']['pending']['fingerprint'] = 'TU::987654';
          } else {
            previous['savedAt'] = DateTime.now()
                .toUtc()
                .subtract(const Duration(days: 2))
                .toIso8601String();
          }
          memory.text = unrelated = jsonEncode(previous);
        }
        app.dispose();
      } finally {
        gate.release.complete();
      }
      expect(await save, ArchiveSaveResult.created);
      if (memory.blockWrite case final blocked?) {
        var returned = false;
        unawaited(kill!.then((_) => returned = true));
        try {
          await Future<void>.delayed(Duration.zero);
          expect(memory.writes, 2);
          expect(returned, isFalse);
        } finally {
          blocked.complete();
        }
      }
      if (kill != null) expect(await kill, isFalse);
      await Future<void>.delayed(Duration.zero);
      if (unrelated != null ||
          scenario == '清码' ||
          scenario == '未再次回收' ||
          scenario == '持续写入失败') {
        expect(memory.text, unrelated);
        return;
      }
      final reopened = appFor(memory, database: db);
      await reopened.init();
      expect(reopened.recoveredCapture, isNull);
      expect(reopened.pendingCardSave, isNull);
      expect(await reopened.cardRepository.getAllCards(), hasLength(1));
      expect(reopened.qrRaw, scenario == '换码' ? next : original);
      expect(reopened.qr.capturedAt, switch (scenario) {
        '换码' => later,
        '旧码无获取时间' => null,
        _ => captured,
      });
    });
  }

  test('新实例接管后，旧实例排队的 KILL 和换码都不能改写新现场', () async {
    final memory = _Memory();
    final first = appFor(memory);
    await first.init();
    final gate = memory.blockRead = Completer<void>();
    expect(first.parseQrBytes(sampleQr()), isTrue);
    await Future<void>.delayed(Duration.zero);
    final kill = first.handleMemoryPressure(true);
    memory.blockRead = null;
    final next = appFor(memory, database: first.cardRepository.db);
    final replacement = sampleQr()..[131] = 0x42;
    final String expected;
    try {
      await next.init();
      expect(next.parseQrBytes(replacement), isTrue);
      expect(await next.handleMemoryPressure(true), isTrue);
      expected = memory.text!;
    } finally {
      gate.complete();
    }
    final acknowledged = await kill;
    expect(memory.text == expected, isTrue);
    expect(await first.qrCheckpointSaved, isFalse);
    expect(acknowledged, isFalse);
    expect(await first.handleMemoryPressure(true), isFalse);
    expect(memory.writes, 1);
  });

  test('KILL 已交给存储后退出，保留待保存原文但不回报旧实例仍然就绪', () async {
    final previous = _state();
    final memory = _Memory()..text = previous.encode();
    final first = appFor(memory);
    await first.init();
    memory.blockWrite = Completer<void>();
    final kill = first.handleMemoryPressure(true);
    await Future<void>.delayed(Duration.zero);
    expect(memory.writes, 1);
    first.dispose();
    memory.blockWrite!.complete();
    expect(await kill, isFalse);
    final restored = RecoveryState.decode(memory.text!);
    expect(restored.capture?.toJson(), previous.capture!.toJson());
  });

  for (final save in [true, false]) {
    test('恢复后${save ? '保存' : '放弃'}卡片遇到短暂清理失败，重启不再提示待保存', () async {
      final memory = _Memory()..text = _state().encode();
      final app = appFor(memory);
      await app.init();
      expect(await app.handleMemoryPressure(true), isTrue);
      expect(RecoveryState.decode(memory.text!).capture!.canSave, isTrue);
      memory.failedClears = 1;
      if (save) {
        expect(await app.saveRecoveredCapture(), ArchiveSaveResult.created);
      } else {
        app.declineRecoveredCapture();
      }
      await Future<void>.delayed(Duration.zero);
      expect(app.recoveredCapture!.canSave, isFalse);
      expect(memory.text, isNull);
      final restarted = appFor(memory, database: app.cardRepository.db);
      await restarted.init();
      expect(restarted.recoveredCapture, isNull);
    });
  }

  test('连续清理失败仍展示有效现场，明确放弃后可以清除旧文件', () async {
    final previous = _state();
    final memory = _Memory()
      ..text = previous.encode()
      ..failedClears = 2;
    final app = appFor(memory);
    await app.init();
    expect(app.recoveredCapture?.toJson(), previous.capture?.toJson());
    app.declineRecoveredCapture();
    await Future<void>.delayed(Duration.zero);
    expect(memory.text, isNull);
    expect(app.recoveredCapture?.canSave, isFalse);
  });

  testWidgets('恢复筛选项含非文本值时略过整组，仍能启动查看并保存原卡', (tester) async {
    final state = _state();
    final memory = _Memory()
      ..text = jsonEncode({
        ...jsonDecode(state.encode()) as Map,
        'filters': {
          ...state.filters,
          'gallery:trips': ['全部来源', 3],
        },
      });
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    await tester.runAsync(app.init);
    expect(app.recoveryFilters.containsKey('gallery:trips'), isFalse);
    await tester.pumpWidget(appWithoutUpdates(app));
    await tester.waitUntil(
      () => !app.pendingRecoveryNavigation,
      '应使用默认筛选打开行程页',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(app.recoveryTab, 1);
    expect(app.recoveryFilters['live'], ['mode:metro']);
    expect(app.recoveryFilters['gallery:trips'], ['全部来源', '全部方式']);
    expect(app.recoveredCapture?.toJson(), state.capture!.toJson());
    expect(nfc.scans, 0);
    await tester.runAsync(() => app.saveRecoveredCapture());
    final cards = await tester.runAsync(app.cardRepository.getAllCards);
    final saved = jsonDecode(cards!.single.sessionDataJson!);
    final source = jsonDecode(state.capture!.snapshotJson!);
    expect(saved['rawEvidence'], source['rawEvidence']);
    expect(saved['futureField'], source['futureField']);
    expect(saved['parseVersion'], source['parseVersion']);
    expect(
      cards.single.lastReadAt,
      state.capture!.readAt.millisecondsSinceEpoch,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (name, overrides, tab) in [
    ('旧版缺少筛选', {'filters': null}, 1),
    ('损坏的卡片地址', {'route': '/card/bad%XX'}, 1),
    ('损坏的标签索引', {'tab': 99}, 0),
    ('非文本地址', {'route': 123}, 1),
    (
      '非列表筛选',
      {
        'filters': {'gallery:trips': 3},
      },
      1,
    ),
  ]) {
    test('页面状态异常仍可找回待保存结果和原始数据 $name', () async {
      final state = _state();
      final memory = _Memory()
        ..text = jsonEncode({
          ...jsonDecode(state.encode()) as Map,
          ...overrides,
        });
      final app = appFor(memory);
      await app.init();
      expect(app.recoveredCapture?.toJson(), state.capture!.toJson());
      expect(app.recoveryTab, tab);
      expect(app.pendingRecoveryRoute, isNull);
      expect(app.recoveryFilters, isNot(contains('gallery:trips')));
      expect(await app.handleMemoryPressure(true), isTrue);
      final restored = RecoveryState.decode(memory.text!);
      expect(restored.capture?.toJson(), state.capture!.toJson());
      expect(await app.cardRepository.getAllCards(), isEmpty);
    });
  }

  for (final brokenQr in [
    'not a byte list',
    [1, null, 2],
    [0, 256],
  ]) {
    test('恢复时丢弃异常二维码字段，保留独立的待保存读卡结果 $brokenQr', () async {
      final state = _state();
      final data = jsonDecode(state.encode());
      data['qrBytes'] = brokenQr;
      data['qrCapturedAt'] = '2026-11-04T00:05:00Z';
      final memory = _Memory()..text = jsonEncode(data);
      final app = appFor(memory);
      await app.init();
      expect(app.recoveredCapture?.toJson(), state.capture!.toJson());
      expect(app.qrRaw, isNull);
      expect(app.qr.capturedAt, isNull);
      expect(await app.cardRepository.getAllCards(), isEmpty);
      expect(await app.handleMemoryPressure(true), isTrue);
      final recovered = jsonDecode(memory.text!);
      expect(recovered['qrBytes'], isNull);
      expect(recovered.containsKey('qrCapturedAt'), isFalse);
      expect(await app.saveRecoveredCapture(), ArchiveSaveResult.created);
      final card = (await app.cardRepository.getAllCards()).single;
      expect(card.cardFingerprint, state.capture!.pending!.fingerprint);
    });
  }

  for (final badField in ['snapshotJson', 'pending', 'readAt']) {
    test('读卡现场损坏时仍可恢复独立乘车码和获取时间 $badField', () async {
      final original = sampleQr();
      final time = DateTime.utc(2026, 11, 4, 7, 50);
      final data = jsonDecode(_state().encode()) as Map;
      data['qrBytes'] = original;
      data['qrCapturedAt'] = time.toIso8601String();
      data['route'] = '/qr';
      final capture = data['capture'] as Map;
      switch (badField) {
        case 'snapshotJson':
          capture['snapshotJson'] = 'invalid';
        case 'pending':
          capture['pending'] = false;
        case 'readAt':
          capture['readAt'] = '2026-11-31T12:00:00Z';
          (capture['pending'] as Map).remove('readAt');
      }
      final memory = _Memory()..text = jsonEncode(data);
      final app = appFor(memory);
      await app.init();
      expect(app.qrRaw, original, reason: app.recoveryNotice);
      expect(app.qr.capturedAt, time);
      expect(app.pendingRecoveryRoute, '/qr');
      expect(app.recoveredCapture, isNull);
      expect(app.recoveryNotice, contains('读卡'));
      expect(await app.saveRecoveredCapture(), ArchiveSaveResult.stale);
      expect(await app.cardRepository.getAllCards(), isEmpty);
      expect(await app.handleMemoryPressure(true), isTrue);
      final rewritten = RecoveryState.decode(memory.text!);
      expect(rewritten.qrBytes, original);
      expect(rewritten.qrCapturedAt, time);
      expect(rewritten.capture, isNull);
    });
  }

  for (final time in [
    '2026-02-30T08:00:00Z',
    '2026-11-04T25:00:00+08:00',
    '2026-11-04T12:30:00+08:99',
  ]) {
    test('乘车码获取时间越界时不推断有效期，保留原码和同一现场的待保存卡片 $time', () async {
      final data = jsonDecode(_state().encode());
      data['qrBytes'] = sampleQr();
      data['qrCapturedAt'] = time;
      final memory = _Memory()..text = jsonEncode(data);
      final app = appFor(memory);
      await app.init();
      expect(app.qr.capturedAt, isNull, reason: time);
      expect(app.qrRaw, sampleQr());
      expect(app.hasQrData, isTrue);
      expect(app.recoveredCapture?.canSave, isTrue);
      expect(await app.handleMemoryPressure(true), isTrue);
      expect(jsonDecode(memory.text!).containsKey('qrCapturedAt'), isFalse);
    });
  }

  test('现场的保存日期越界时不自动进位绕过有效期，正确的时区偏移仍可还原', () {
    final now = DateTime.utc(2026, 3, 2, 9);
    final data = jsonDecode(_state(savedAt: now).encode());
    data['savedAt'] = '2026-02-30T09:00:00Z';
    data['qrBytes'] = sampleQr();
    expect(
      () => RecoveryState.decode(jsonEncode(data), now: now),
      throwsFormatException,
    );
    data['savedAt'] = '2026-03-02T17:00:00+08:00';
    data['qrCapturedAt'] = '2026-03-02T16:59:00+08:00';
    final valid = RecoveryState.decode(jsonEncode(data), now: now);
    expect(valid.savedAt.toUtc(), now);
    expect(valid.qrCapturedAt, DateTime.utc(2026, 3, 2, 8, 59));
  });

  test('字节范围内但无法解析的二维码仍能与卡片一起恢复供查看原始数据', () async {
    final data = jsonDecode(_state().encode());
    data['qrBytes'] = [0, 255, 1];
    data['qrCapturedAt'] = '2026-11-04T00:05:00Z';
    final app = appFor(_Memory()..text = jsonEncode(data));
    await app.init();
    expect(app.recoveredCapture?.canSave, isTrue);
    expect(app.qrRaw, [0, 255, 1]);
    expect(app.qrError, isNotNull);
    expect(app.qr.capturedAt, DateTime.utc(2026, 11, 4, 0, 5));
  });

  for (final withQr in [false, true]) {
    testWidgets('首页说明上次读卡未能恢复，贴上新卡后撤下提示 保留乘车码=$withQr', (tester) async {
      tester.view.physicalSize = const Size(412, 892);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final data = jsonDecode(_state().encode()) as Map;
      data['tab'] = 0;
      if (withQr) {
        data['qrBytes'] = sampleQr();
        (data['capture'] as Map)['snapshotJson'] = 'invalid';
      } else {
        data['savedAt'] = DateTime.now()
            .subtract(const Duration(days: 2))
            .toUtc()
            .toIso8601String();
      }
      final memory = _Memory()..text = jsonEncode(data);
      final nfc = _Nfc();
      final app = appFor(memory, nfc: nfc);
      await restoreGallery(tester, app);
      expect(app.recoveredCapture, isNull);
      expect(app.qrRaw, withQr ? sampleQr() : null);
      expect(memory.text, isNull);
      final warning = find.textContaining('无法恢复');
      expect(warning, findsOneWidget);
      expect(find.text('保存卡片'), findsNothing);
      await tester.tapAndPump(find.text('开始读取'));
      expect(nfc.scans, 1);
      nfc.discover('new-tag');
      await tester.waitUntil(() => !app.scanning, '首次贴卡已进入逐应用读取并结束');
      await tester.pumpAndSettle();
      expect(warning, findsNothing);
      expect(app.qrRaw, withQr ? sampleQr() : null);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final invalid in ['corrupt', 'expired', 'version']) {
    test('$invalid recovery is discarded without partial state', () async {
      final text = switch (invalid) {
        'corrupt' => 'broken json',
        'expired' => _state(
          savedAt: DateTime.now().subtract(const Duration(days: 2)),
        ).encode(),
        _ => jsonEncode({
          ...jsonDecode(_state().encode()) as Map,
          'version': 99,
        }),
      };
      final memory = _Memory()..text = text;
      final app = appFor(memory);
      await app.init();
      expect(app.recoveredCapture, isNull);
      expect(memory.text, isNull);
      expect(app.recoveryNotice, contains('无法恢复'));
    });
  }

  test('new scan invalidates the previous KILL recovery file', () async {
    final memory = _Memory()..text = _state().encode();
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    await app.init();
    expect(await app.handleMemoryPressure(true), isTrue);
    expect(memory.text, isNotNull);
    final reading = app.scanOnce();
    await Future<void>.delayed(Duration.zero);
    expect(memory.text, isNull);
    nfc.discovery.complete(null);
    await reading;
  });

  test(
    'cold-start KILL cannot overwrite an unread recovery checkpoint',
    () async {
      final memory = _Memory()..text = _state().encode();
      final app = appFor(memory);
      expect(await app.handleMemoryPressure(true), isFalse);
      expect(memory.writes, 0);
      expect(memory.text, isNotNull);
    },
  );

  testWidgets('冷启动主动进入设置后保留当前页面和恢复卡片', (tester) async {
    final memory = _blockedRecovery(_state());
    final app = appFor(memory);
    await tester.mountAndSettle(appWithoutUpdates(app));
    await tester.tapAndSettle(find.byTooltip('设置'));
    expect(app.recoveryRoute, '/settings');
    memory.blockRead!.complete();
    for (var i = 0; !app.recoveryReady && i < 100; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    expect(app.recoveryReady, isTrue);
    expect(app.recoveryRoute, '/settings');
    expect(find.text('自动保存'), findsOneWidget);
    await tester.scrollGalleryTo(find.text('导出卡片记录'), 200);
    expect(find.text('导出卡片记录'), findsOneWidget);
    expect(app.recoveredCapture?.canSave, isTrue);
    expect(app.pendingRecoveryNavigation, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'cold start preserves the checkpoint tab until settings are ready',
    (tester) async {
      final state = _state();
      final memory = _Memory()
        ..text = RecoveryState(
          savedAt: state.savedAt,
          tab: 3,
          capture: state.capture,
        ).encode();
      final settings = _DelayedSettings();
      final app = appFor(memory, settings: settings);
      await tester.mountAndSettle(appWithoutUpdates(app));
      expect(app.pendingRecoveryNavigation, isTrue);
      expect(app.recoveryReady, isFalse);
      settings.ready.complete();
      // Initialization crosses both the asset I/O loop and the widget test clock.
      for (var attempt = 0; !app.recoveryReady && attempt < 100; attempt++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
      expect(app.recoveryReady, isTrue);
      expect(app.pendingRecoveryNavigation, isFalse);
      expect(app.recoveryTab, 3);
      expect(find.text('交通数据解析'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('settings route survives the initial root route notification', (
    tester,
  ) async {
    final state = _state();
    final memory = _Memory()
      ..text = RecoveryState(
        savedAt: state.savedAt,
        tab: 2,
        route: '/settings',
        capture: state.capture,
      ).encode();
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    await tester.runAsync(app.init);
    await tester.mountAndSettle(appWithoutUpdates(app));
    expect(find.text('读卡与数据'), findsOneWidget);
    expect(app.recoveryRoute, '/settings');
    expect(nfc.scans, 0);
    await tester.pumpWidget(const SizedBox());
  });

  test('Android bridge rejects stale and malformed notices before business handling', () async {
    final bridge = AndroidMemoryPlatform();
    var calls = 0;
    bridge.listen((kill) async {
      calls++;
      return kill;
    });
    addTearDown(bridge.dispose);
    const codec = StandardMethodCodec();
    Future<Object?> send(Object? args) async {
      final reply = Completer<ByteData?>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            AndroidMemoryPlatform.channel.name,
            codec.encodeMethodCall(MethodCall('onMemoryPressure', args)),
            reply.complete,
          );
      return codec.decodeEnvelope((await reply.future)!);
    }

    expect(await send({'kill': true, 'expiresAtMillis': 0}), isFalse);
    expect(await send({'kill': 'true'}), isFalse);
    expect(calls, 0);
    expect(
      await send({
        'kill': true,
        'expiresAtMillis': DateTime.now()
            .add(const Duration(seconds: 2))
            .millisecondsSinceEpoch,
      }),
      isTrue,
    );
    expect(calls, 1);
  });

  test(
    'recovered pending save is explicit even with auto-save enabled',
    () async {
      final memory = _Memory()..text = _state().encode();
      final app = appFor(
        memory,
        settings: MemorySettingsStore({SettingsKeys.autoSaveEnabled: 'true'}),
      );
      await app.init();
      expect(app.autoSaveEnabled, isTrue);
      expect(app.recoveredCapture!.canSave, isTrue);
      app.declineRecoveredCapture();
      expect(app.recoveredCapture!.canSave, isFalse);
      await expectEmptyArchive(app);
    },
  );

  for (final (heading, fields) in const [
    (
      '逐应用探测',
      {
        'applications': [
          {
            'appId': 'cu',
            'displayName': '城市一卡通',
            'state': 'readSucceeded',
            'probed': true,
            'confirmed': true,
            'readSucceeded': true,
          },
        ],
      },
    ),
    (
      'FeliCa 8008 · 八达通',
      {
        'decoded': {
          'systemResults': {
            '8008': {'displayName': '八达通', 'idm': '0808080808080808'},
          },
        },
      },
    ),
  ]) {
    testWidgets('恢复现场的 $heading 只在专家页面展示', (tester) async {
      final app = appFor(_Memory());
      app.recoveredCapture = RecoveryCapture(
        readAt: DateTime(2026, 11, 24),
        summary: {'cardName': '恢复的交通卡', ...fields},
        frames: const [],
      );
      await tester.mountAndSettle(GalleryApp(liveApp: app));
      for (final page in ['home', 'trips', 'expert']) {
        await tester.tapAndSettle(find.byKey(ValueKey('nav-$page')));
        expect(find.text('恢复的交通卡'), findsWidgets);
        expect(
          find.text(heading),
          page == 'expert' ? findsOneWidget : findsNothing,
        );
        expect(find.text('查看上次读取的原始数据'), findsNothing);
        expect(find.text('读取时的完整字段'), findsNothing);
        if (page == 'expert' && heading.startsWith('FeliCa')) {
          expect(find.text('0808080808080808'), findsNothing);
          await tester.ensureVisible(find.text(heading));
          await tester.pumpAndSettle();
          await tester.tapAndSettle(find.text(heading));
          expect(find.text('0808080808080808'), findsOneWidget);
          expect(find.text('上次读取的原始数据'), findsNothing);
          expect(find.text(heading), findsOneWidget);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  for (final damaged in ['summary', 'frames', 'one-frame']) {
    test('现场展示数据损坏时仍可显式保存完整快照和独立证据 $damaged', () async {
      final state = _state();
      final wire = jsonDecode(state.encode()) as Map;
      final capture = wire['capture'] as Map;
      switch (damaged) {
        case 'summary':
          capture['summary'] = 'unavailable';
        case 'frames':
          capture.remove('frames');
        case 'one-frame':
          (capture['frames'] as List).insert(0, null);
      }
      final app = appFor(_Memory()..text = jsonEncode(wire));
      await app.init();
      final restored = app.recoveredCapture;
      expect(restored?.canSave, isTrue, reason: app.recoveryNotice);
      expect(restored!.snapshotJson, state.capture!.snapshotJson);
      expect(
        restored.frames,
        damaged == 'frames' ? isEmpty : state.capture!.frames,
      );
      expect(
        restored.summary,
        damaged == 'summary' ? isEmpty : state.capture!.summary,
      );
      expect(await app.cardRepository.getAllCards(), isEmpty);
      expect(await app.saveRecoveredCapture(), ArchiveSaveResult.created);
      final saved = (await app.cardRepository.exportDocuments()).single;
      expect(saved.card.cardFingerprint, 'TU::001234');
      final batch = saved.batches.single;
      expect(batch.readAt, state.capture!.readAt.millisecondsSinceEpoch);
      expect(jsonDecode(batch.payloadJson)['futureField'], 17);
      expect(jsonDecode(batch.payloadJson)['rawEvidence'], [
        {'raw': '0010'},
      ]);
    });
  }

  test('没有独立快照时不接受已损坏的展示帧', () {
    final wire = jsonDecode(_state().encode()) as Map;
    final capture = wire['capture'] as Map;
    capture.remove('snapshotJson');
    (capture['pending'] as Map).remove('usesSharedSnapshot');
    (capture['pending'] as Map).remove('snapshot');
    capture['frames'] = [false];
    expect(() => RecoveryState.decode(jsonEncode(wire)), throwsFormatException);
  });

  for (final (currency, scale, observed, expected) in [
    ('CNY', 2, true, '12.34'),
    ('JPY', 0, true, '1,234'),
    ('CNY', 2, false, '余额未知'),
    ('CNY', null, true, '余额未知'),
    ('HKD', 2, true, '余额未知'),
    ('MOP', 2, true, '余额未知'),
  ]) {
    testWidgets('恢复摘要损坏时，仅展示同次读取已核实的信息 $currency/$scale/$observed', (
      tester,
    ) async {
      final wire = jsonDecode(_state().encode()) as Map;
      wire['tab'] = 0;
      final capture = wire['capture'] as Map;
      capture['summary'] = null;
      final pending = capture['pending'] as Map;
      pending['cardNumber'] = '00123456';
      pending['currencyCode'] = currency == 'HKD' ? 'CNY' : currency;
      pending['balanceFen'] = 1234;
      final snapshot = jsonDecode(capture['snapshotJson'] as String) as Map;
      snapshot['context'] = {
        'currencyCode': currency,
        'minorUnitDigits': scale,
        'observedFields': {'balanceFen': observed},
      };
      capture['snapshotJson'] = jsonEncode(snapshot);
      final app = appFor(_Memory()..text = jsonEncode(wire));
      await restoreGallery(tester, app);
      expect(find.text('测试交通卡'), findsWidgets);
      expect(find.text('0012 3456'), findsOneWidget);
      expect(find.text(expected), findsOneWidget);
      expect(find.text('保存卡片'), findsOneWidget);
      expect(app.recoveredCapture!.summary, isEmpty);
      expect(app.recoveredCapture!.snapshotJson, capture['snapshotJson']);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('恢复时异常的可选摘要不阻断首页或丢弃有效待保存快照', (tester) async {
    final wire = jsonDecode(_state().encode()) as Map;
    wire['tab'] = 0;
    final capture = wire['capture'] as Map;
    capture['summary'] = {
      'cardName': '独立的读卡结果',
      'cardNumber': 42,
      'balanceText': [42],
      'balanceFen': 'bad',
      'currencyCode': false,
    };
    final memory = _Memory()..text = jsonEncode(wire);
    final app = appFor(memory);
    await tester.runAsync(app.init);
    expect(app.recoveredCapture?.canSave, isTrue, reason: app.recoveryNotice);
    expect(app.recoveredCapture?.summary, capture['summary']);
    await tester.mountAndSettle(GalleryApp(liveApp: app));
    expect(tester.takeException(), isNull);
    expect(find.textContaining('界面加载失败'), findsNothing);
    expect(find.text('独立的读卡结果'), findsWidgets);
    expect(find.text('保存卡片'), findsOneWidget);
    expect(find.textContaining('bad'), findsNothing);
    expect(app.recoveredCapture!.snapshotJson, capture['snapshotJson']);
    expect(app.recoveredCapture!.summary, capture['summary']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (origin, currency, summary) in const [
    ('缺失', null, <String, Object?>{}),
    ('摘要', 'JPY', {'currencyCode': 'JPY'}),
    (
      'FeliCa 单钱包',
      'HKD',
      {
        'decoded': {
          'wallets': [
            {'currency': 'HKD'},
          ],
        },
      },
    ),
    (
      'FeliCa 多钱包',
      null,
      {
        'decoded': {
          'wallets': [
            {'currency': 'HKD'},
            {'currency': 'JPY'},
          ],
        },
      },
    ),
    (
      '地方卡钱包',
      'MOP',
      {
        'decoded': {
          'parserId': CardParserIds.localCard,
          'localCard': {'currencyCode': 'MOP'},
        },
      },
    ),
  ]) {
    testWidgets('恢复专家页只显示有依据的币种 $origin', (tester) async {
      final app = appFor(_Memory());
      app.recoveredCapture = RecoveryCapture(
        readAt: DateTime(2026, 11, 24),
        summary: {'cardName': '旧卡', ...summary},
        frames: const [],
      );
      await tester.mountAndSettle(GalleryApp(liveApp: app));
      await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
      void expectCurrency() {
        expect(find.text('CNY'), findsNothing);
        if (currency != null) {
          expect(find.text(currency), findsOneWidget);
        } else {
          expect(find.text('JPY'), findsNothing);
          expect(find.text('HKD'), findsNothing);
        }
      }

      expect(find.text('货币'), findsOneWidget);
      expectCurrency();
      await tester.tapAndSettle(find.text('交通数据解析'));
      expect(find.text('币种'), findsOneWidget);
      expectCurrency();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('恢复计次票时专家沿用次数，不补人民币', (tester) async {
    final now = DateTime.now();
    final capture = RecoveryCapture(
      readAt: now,
      summary: const {
        'cardName': '恢复计次票',
        'decoded': {
          'parserId': CardParserIds.localCard,
          'localCard': {'countWallet': true, 'remainingTrips': 5},
        },
      },
      frames: const [],
    );
    final memory = _Memory()
      ..text = RecoveryState(savedAt: now, tab: 3, capture: capture).encode();
    final app = appFor(memory);
    await restoreGallery(tester, app);
    expect(find.text('货币'), findsNothing);
    expect(find.text('CNY'), findsNothing);
    await tester.tapAndSettle(find.text('交通数据解析'));
    expect(find.text('剩余次数'), findsOneWidget);
    expect(find.text('剩余 5 次'), findsWidgets);
    expect(find.text('余额'), findsNothing);
    expect(find.text('币种'), findsNothing);
    expect(find.text('CNY'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> openRawData(WidgetTester tester) async {
    final raw = find.text('APDU / Raw Data');
    await tester.ensureVisible(raw);
    await tester.tapAndSettle(raw);
  }

  testWidgets('专家原始页恢复命令响应、失败帧和过程记录，不重新碰卡', (tester) async {
    final now = DateTime.now();
    final capture = RecoveryCapture(
      readAt: now,
      summary: const {
        'cardName': '恢复测试',
        'decoded': {
          'parserId': CardParserIds.tunion,
          'processRecords': [
            {
              'sfi': 30,
              'recordNumber': 1,
              'recordNumberIsReliable': true,
              'rawHex': '04 00 AB',
            },
            {'sfi': 26, 'recordNumber': 0, 'rawHex': 'AB 23'},
            {'sfi': 'bad', 'recordNumber': 7, 'rawHex': 'not hex'},
          ],
        },
      },
      frames: const [
        {
          'command': [0, 164],
          'response': [144, 0],
        },
        {
          'command': [0, 178, 1, 244],
          'response': null,
          'errorCode': 'TAG_LOST',
        },
        {
          'command': [6, 1],
          'transport': 'nfc-f',
          'response': [],
        },
        {
          'command': [256],
          'response': [1, 2],
        },
      ],
    );
    final memory = _Memory()
      ..text = RecoveryState(savedAt: now, tab: 3, capture: capture).encode();
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    await restoreGallery(tester, app);
    await openRawData(tester);
    expect(find.text('APDU 命令 / 响应（3 项）'), findsOneWidget);
    expect(find.textContaining('>> 00 A4\n<< 90 00'), findsOneWidget);
    expect(find.textContaining('00 B2 01 F4'), findsOneWidget);
    expect(find.textContaining('TAG_LOST'), findsOneWidget);
    expect(find.textContaining('>> FeliCa 06 01\n<< 空响应'), findsOneWidget);
    expect(find.textContaining('>> 100'), findsNothing);
    expect(find.text('0x1A / 0x1E 原始记录（2 条）'), findsOneWidget);
    expect(find.textContaining('SFI 0x1E · 记录 1\n04 00 AB'), findsOneWidget);
    expect(find.textContaining('SFI 0x1A · 整体数据'), findsOneWidget);
    expect(app.apduLog, isEmpty);
    expect(nfc.scans, 0);
    expect(app.recoveredCapture!.toJson(), capture.toJson());
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('专家原始页只剩本次快照时保留帧和过程证据', (tester) async {
    final app = appFor(_Memory());
    final snapshot = CardSessionSnapshot(
      rawEvidence: const [
        {
          'kind': 'physical_frame',
          'command': [0, 164],
          'response': [144, 0],
        },
        {
          'kind': 'tu_process_record',
          'sfi': 30,
          'recordNumber': 2,
          'recordNumberIsReliable': false,
          'rawHex': '55 AA',
        },
      ],
    ).encode();
    app.recoveredCapture = RecoveryCapture(
      readAt: DateTime(2026, 11, 24),
      summary: const {'cardName': '旧现场'},
      frames: const [],
      snapshotJson: snapshot,
    );
    await tester.mountAndSettle(GalleryApp(liveApp: app));
    await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
    await openRawData(tester);
    expect(find.textContaining('>> 00 A4\n<< 90 00'), findsOneWidget);
    expect(find.textContaining('展示序号 2（原记录号未核实）\n55 AA'), findsOneWidget);
    expect(app.recoveredCapture!.snapshotJson, snapshot);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('专家恢复信息与交通应用沿用已识别的解析器、AID、卡种和发行信息', (tester) async {
    final app = appFor(_Memory());
    app.recoveredCapture = RecoveryCapture(
      readAt: DateTime(2026, 11, 24),
      summary: const {
        'cardName': '恢复应用身份',
        'cardNumber': '99991',
        'decoded': {
          'parserId': CardParserIds.tunion,
          'parserName': '捕获的解析器',
          'selectedAidHex': 'A00001234567',
          'info': {
            'cardKind': '测试卡种',
            'applicationSerial': '000012340000',
            'issuerId': '12345678',
            'appTypeId': 'A1',
            'appVersion': '02',
            'effectiveDate': '2026-12-01T00:00:00.000',
            'expireDate': '2027-02-30T00:00:00.000',
          },
        },
      },
      frames: const [],
    );
    await tester.mountAndSettle(GalleryApp(liveApp: app));
    await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
    expect(find.text('捕获的解析器'), findsOneWidget);
    expect(find.text('A00001234567'), findsOneWidget);
    await tester.tapAndSettle(find.text('交通数据解析'));
    expect(find.text('测试卡种'), findsWidgets);
    expect(find.text('12340000'), findsOneWidget);
    expect(find.text('12345678'), findsOneWidget);
    expect(find.text('A1'), findsOneWidget);
    expect(find.text('02'), findsOneWidget);
    expect(find.text('2026-12-01'), findsOneWidget);
    expect(find.text('2027-03-02'), findsNothing);
    expect(app.parsedCard, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('legacy recovery retains captured bytes without a JSON viewer', (
    tester,
  ) async {
    const label = '旧版测试应用';
    const number = '0000000000000001';
    final now = DateTime.now();
    final capture = RecoveryCapture(
      readAt: now,
      summary: const {
        'cardType': 'mixed',
        'cardName': label,
        'cardNumber': number,
        'decoded': {
          'protocolFamily': 'mixed',
          'status': 'success',
          'discoveredApplications': [],
        },
      },
      frames: const [
        {
          'command': [0, 164],
          'response': [144, 0],
        },
      ],
    );
    final memory = _Memory()
      ..text = RecoveryState(savedAt: now, tab: 0, capture: capture).encode();
    final app = appFor(memory);
    await tester.runAsync(app.init);
    expect(app.recoveredCapture?.toJson(), capture.toJson());
    await tester.mountAndSettle(GalleryApp(liveApp: app));
    expect(find.text(label), findsWidgets);
    expect(find.text(number), findsNothing);
    expect(find.text('读取时的完整字段'), findsNothing);

    expect(find.text('查看上次读取的原始数据'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  Future<void> checkAdapterRejection(
    WidgetTester tester, {
    required bool recoverFirst,
  }) async {
    // The fallback registry is loaded by the real app in this fake clock.
    // Don't reuse the previous widget test's pending asset future.
    rootBundle.evict(CardProviderRegistryAsset.path);
    addTearDown(() => rootBundle.evict(CardProviderRegistryAsset.path));
    final memory = _blockedRecovery(_state());
    final nfc = _Nfc();
    final app = appFor(memory, nfc: nfc);
    await tester.mountAndSettle(appWithoutUpdates(app));
    await tester.tap(find.text('开始读取'));
    await tester.waitUntil(() => nfc.scans == 1, '原生读卡应已开始');
    Future<void> restore() async {
      memory.blockRead!.complete();
      await tester.waitUntil(() => app.recoveryReady, '应恢复旧卡');
      expect(app.recoveredCapture?.canSave, isTrue);
    }

    if (recoverFirst) await restore();
    nfc.discovery.completeError(PlatformException(code: 'NFC_DISABLED'));
    await tester.waitUntil(() => !app.scanning, '读卡应已结束');
    if (!recoverFirst) {
      expect(find.text('读取失败，保留上次结果'), findsNothing);
      await restore();
    }
    await tester.pumpAndSettle();
    expect(find.text('读取失败，保留上次结果'), findsOneWidget);
    expect(find.text('重新读取'), findsOneWidget);
    final save = find.text('保存卡片');
    expect(save, findsOneWidget);
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.waitForText('确认', '应能命名旧卡');
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.waitUntil(
      () => app.recoveredCapture?.canSave == false,
      '旧卡应写入卡包',
    );
    final saved = (await tester.runAsync(app.cardRepository.getAllCards))!
        .single;
    expect(saved.cardFingerprint, 'TU::001234');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  testWidgets('冷启动旧现场先恢复时，NFC 拒绝后可从首页保存旧卡', (tester) async {
    await checkAdapterRejection(tester, recoverFirst: true);
  });

  testWidgets('冷启动先收到 NFC 拒绝，旧现场稍后恢复也要说明本次失败并允许保存', (tester) async {
    await checkAdapterRejection(tester, recoverFirst: false);
  });
}

_Memory _blockedRecovery(RecoveryState state) => _Memory()
  ..text = state.encode()
  ..blockRead = Completer<void>();

RecoveryState _state({DateTime? savedAt}) {
  final at = DateTime(2026, 11, 4, 9, 10);
  const snapshot =
      '{ "v":3,"parseVersion":7,"trips":[],"rails":[],"buses":[],"cycle":[],"context":{},"rawEvidence":[{"raw":"0010"}],"futureField":17}';
  expect(CardSessionSnapshot.decode(snapshot), isNotNull);
  return RecoveryState(
    savedAt: savedAt ?? DateTime.now(),
    tab: 1,
    filters: const {
      'live': ['mode:metro'],
    },
    capture: RecoveryCapture(
      readAt: at,
      summary: const {'cardName': '测试交通卡', 'cardNumber': '001234'},
      frames: const [
        {
          'sessionId': 'old-session',
          'command': [0, 164],
          'response': [144, 0],
        },
      ],
      snapshotJson: snapshot,
      canSave: true,
      pending: PendingCardSave(
        pendingSaveId: 'captured-attempt',
        readAt: at,
        fingerprint: 'TU::001234',
        identity: const CardArchiveIdentity(
          cardType: 'tunion',
          officialName: '测试交通卡',
        ),
        sessionDataJson: snapshot,
      ),
    ),
  );
}

class _BlockedCardInsert extends QueryInterceptor {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool armed = false;

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (armed && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    return executor.runInsert(statement, args);
  }
}

class _PendingSettings extends MemorySettingsStore {
  final started = Completer<void>();
  final release = Completer<void>();
  bool fail = false;

  @override
  Future<void> write(String key, String value) async {
    if (!started.isCompleted) started.complete();
    await release.future;
    if (fail) throw StateError('test storage unavailable');
    return super.write(key, value);
  }
}

class _DelayedLogSettings extends MemorySettingsStore {
  final readingLog = Completer<void>();
  final logValue = Completer<String?>();
  final readingAutoSave = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<String?> read(String key) async {
    if (key == SettingsKeys.loggingEnabled) {
      readingLog.complete();
      return logValue.future;
    }
    if (key == SettingsKeys.autoSaveEnabled) {
      readingAutoSave.complete();
      await resume.future;
    }
    return super.read(key);
  }
}

class _DelayedSettings extends MemorySettingsStore {
  final ready = Completer<void>();

  @override
  Future<String?> read(String key) async {
    await ready.future;
    return super.read(key);
  }
}

class _Memory implements MemoryPlatform {
  String? text;
  int writes = 0;
  int failedReads = 0;
  int failedClears = 0;
  int failedWrites = 0;
  Completer<void>? blockRead;
  Completer<void>? blockWrite;
  @override
  void listen(Future<bool> Function(bool kill) handler) {}
  @override
  void dispose() {}
  @override
  Future<String?> readRecovery() async {
    await blockRead?.future;
    if (failedReads > 0) {
      failedReads--;
      throw PlatformException(code: 'RECOVERY_IO_FAILED');
    }
    return text;
  }

  @override
  Future<void> clearRecovery() async {
    if (failedClears > 0) {
      failedClears--;
      throw PlatformException(code: 'RECOVERY_IO_FAILED');
    }
    text = null;
  }

  @override
  Future<void> writeRecovery(String content) async {
    writes++;
    await blockWrite?.future;
    if (failedWrites > 0) {
      failedWrites--;
      throw PlatformException(code: 'RECOVERY_IO_FAILED');
    }
    text = content;
  }
}

class _SlowClear extends _Memory {
  final clearing = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> clearRecovery() async {
    if (!clearing.isCompleted) clearing.complete();
    await release.future;
    await super.clearRecovery();
  }
}

class _ForegroundNfc extends Fake implements ForegroundNfcChannel {}

class _Nfc implements NfcChannel {
  int scans = 0;
  bool blockClose = false;
  final discovery = Completer<NfcScanResult?>();
  final closed = Completer<void>();
  void discover(String uid) {
    discovery.complete(
      NfcScanResult(
        uid: uid,
        technologies: const [],
        isoDepConnected: false,
        timestamp: DateTime(2026),
      ),
    );
  }

  @override
  Future<NfcScanResult?> scanOnce() {
    scans++;
    return discovery.future;
  }

  @override
  Future<void> stopScan() async {
    if (blockClose) await closed.future;
  }

  @override
  Future<List<int>> transceive(List<int> apdu) async => [0x6A, 0x82];
}

class _TransientLogStore extends MemoryLogStore {
  bool fail = true;

  @override
  Future<void> append(String id, String jsonLines) async {
    if (fail) throw StateError('temporary failure');
    await super.append(id, jsonLines);
  }
}
