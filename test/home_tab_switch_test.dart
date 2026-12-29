import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/test_app.dart';
import 'support/gallery_async.dart';
import 'support/platform_channels.dart';
import 'support/test_database.dart';

void main() {
  testWidgets('仍在开屏时不检查更新，主界面首帧提交后两类检查互不等待', (tester) async {
    final requests = <String>[];
    final release = Completer<Uint8List>();
    final app = AppDependencies(
      database: testDatabase(),
      settingsStore: MemorySettingsStore(),
      bundle: MissingTestAssets(),
      channel: _CountingNfcChannel(),
      updateService: UpdateService(
        currentBuild: 1,
        manifestUrl: 'https://example.invalid/update.json',
        fetch: (_, _) {
          requests.add('app');
          return release.future;
        },
      ),
      updateReferenceStream: (stream) async {
        requests.add(stream.name);
        return VisualUpdateResult.upToDate;
      },
    );
    await tester.runAsync(app.init);
    tester.binding.resetFirstFrameSent();
    tester.binding.deferFirstFrame();
    try {
      await tester.pumpWidget(
        TransitCardAnalyzerApp(createDependencies: () => app),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('开始读取'), findsOneWidget);
      expect(tester.binding.sendFramesToEngine, isFalse);
      expect(requests, isEmpty);
    } finally {
      tester.binding.allowFirstFrame();
    }
    // The test binding intentionally omits the warm-up frame that Android's
    // RendererBinding schedules from allowFirstFrame.
    tester.binding.scheduleFrame();
    await tester.waitUntil(
      () => requests.contains('app') && requests.contains('tu'),
      '等待软件清单时，资料检查应已启动',
    );
    expect(tester.binding.sendFramesToEngine, isTrue);
    release.complete(Uint8List(0));
    await tester.pumpAndSettle();
    expect(requests.where((request) => request == 'app'), hasLength(1));
    expect(requests.where((request) => request == 'tu'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
    'startup reference update does not delay home or rerun on resume',
    (tester) async {
      final calls = <ReferenceUpdateStream>[];
      const order = [
        ReferenceUpdateStream.tu,
        ReferenceUpdateStream.cu,
        ReferenceUpdateStream.visuals,
        ReferenceUpdateStream.busTu,
      ];
      final pending = Completer<VisualUpdateResult>();
      final app = AppDependencies(
        database: testDatabase(),
        settingsStore: MemorySettingsStore(),
        bundle: MissingTestAssets(),
        channel: _CountingNfcChannel(),
        updateReferenceStream: (stream) {
          calls.add(stream);
          return pending.future;
        },
      );
      await tester.runAsync(app.init);
      expect(calls, isEmpty);
      await tester.mountAndSettle(
        TransitCardAnalyzerApp(createDependencies: () => app),
      );
      expect(find.text('开始读取'), findsOneWidget);
      // The platform directory can be unavailable in the test host. Drive
      // the actual startup retry without issuing another initialization.
      await tester.waitUntil(() => calls.isNotEmpty, '首页应发起首次检查');
      expect(calls, [ReferenceUpdateStream.tu]);

      pending.complete(VisualUpdateResult.upToDate);
      await tester.pumpAndSettle();
      expect(calls, order);
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.lifecycle.name,
        SystemChannels.lifecycle.codec.encodeMessage(
          'AppLifecycleState.paused',
        ),
        (_) {},
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.lifecycle.name,
        SystemChannels.lifecycle.codec.encodeMessage(
          'AppLifecycleState.resumed',
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
      expect(calls, order);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets('home enables manual reading after NFC is turned on', (
    tester,
  ) async {
    final states = StreamController<NfcAdapterState>.broadcast(sync: true);
    addTearDown(states.close);
    final channel = _CountingNfcChannel();
    final app = AppDependencies(
      database: testDatabase(),
      settingsStore: MemorySettingsStore(),
      bundle: MissingTestAssets(),
      channel: channel,
      nfcAdapterStates: states.stream,
    );
    await tester.runAsync(app.init);
    states.add(NfcAdapterState.disabled);
    await tester.mountAndSettle(appWithoutUpdates(app));
    expect(find.textContaining('请先打开系统 NFC'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '开始读取'))
          .onPressed,
      isNull,
    );
    expect(channel.discoveries, 0);

    states.add(NfcAdapterState.enabled);
    await tester.pumpAndSettle();
    expect(channel.discoveries, 0);
    expect(find.textContaining('请先打开系统 NFC'), findsNothing);
    await tester.tapAndSettle(find.text('开始读取'));
    expect(channel.discoveries, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  for (final width in [390.0, 800.0]) {
    testWidgets('switching tabs at ${width}dp does not setState during build', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final app = AppDependencies(
        database: testDatabase(),
        settingsStore: MemorySettingsStore(),
        bundle: MissingTestAssets(),
        channel: _CountingNfcChannel(),
      );
      await tester.runAsync(app.init);
      await tester.mountAndSettle(
        TransitCardAnalyzerApp(createDependencies: () => app),
      );

      final root = tester.widget<MaterialApp>(find.byType(MaterialApp));
      await tester.tapAndSettle(find.byValueKey('nav-trips'));

      expect(tester.takeException(), isNull);
      expect(find.text('尚未读取卡片'), findsOneWidget);
      expect(find.text('前往首页'), findsOneWidget);
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)),
        same(root),
        reason: '主页面之间切换无需重建应用和更换更新监听',
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }
}

class _CountingNfcChannel extends IdleNfcChannel {
  int discoveries = 0;
  @override
  Future<NfcScanResult?> scanOnce() async {
    discoveries++;
    return null;
  }
}
