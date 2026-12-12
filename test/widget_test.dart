// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/legal_consent_gate.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_capture.dart';
import 'support/gallery_scroll.dart';
import 'support/test_database.dart';

void main() {
  testWidgets('App 启动冒烟测试', (WidgetTester tester) async {
    final database = testDatabase();
    final app = AppDependencies(
      database: database,
      settingsStore: MemorySettingsStore(),
      bundle: MissingTestAssets(),
      channel: _NoopNfcChannel(),
    );
    await tester.runAsync(app.init);
    await tester.pumpWidget(
      TransitCardAnalyzerApp(createDependencies: () => app),
    );
    await tester.pumpAndSettle();

    expect(find.text('TrafArch'), findsOneWidget);
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('开始读取'), findsOneWidget);

    // 卸载组件树并清空挂起定时器：卡片档案数据流（Drift）取消订阅时
    // 会留出一次事件循环的收尾定时器，避免测试结束报 Timer 未清理。
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('同意记录超时只展示协议，迟到回执不能放行', (tester) async {
    _mockAnalytics(tester);
    final store = _Store()..receipt = Completer<String?>();
    const protected = Key('protected');
    tester.binding.resetFirstFrameSent();
    await tester.pumpWidget(
      LegalConsentGate(
        settingsStore: store,
        child: const SizedBox(key: protected),
      ),
    );
    expect(tester.binding.sendFramesToEngine, isFalse);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(tester.binding.sendFramesToEngine, isTrue);
    expect(find.text(LegalConsentPrompt.title), findsOneWidget);
    store.receipt!.complete('v2:analytics-off');
    await tester.pumpAndSettle();
    expect(find.byKey(protected), findsNothing);
    expect(find.text(LegalConsentPrompt.title), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  for (final (system, mode, target) in [
    (Brightness.dark, ThemeMode.light, Brightness.light),
    (Brightness.light, ThemeMode.dark, Brightness.dark),
    (Brightness.dark, ThemeMode.system, Brightness.dark),
  ]) {
    testWidgets('启动：系统 $system，延迟读取 $mode，首帧和后续帧一致', (tester) async {
      final directory = Platform.environment['TRAFARCH_STARTUP_CAPTURE'];
      if (directory != null) {
        await prepareGalleryCapture(tester, outputDirectory: directory);
      }
      final store = _Store();
      final boundary = GlobalKey();
      await _start(tester, store, system, boundary);
      store.mode.complete(mode.name);
      await tester.pump();
      if (!tester.binding.sendFramesToEngine) await tester.pump();
      for (var i = 0; i <= 20; i++) {
        _expectHome(tester, target);
        if (directory != null && const {0, 8, 20}.contains(i)) {
          await captureGalleryFrame(
            tester,
            boundary: boundary,
            name: 'us003-${mode.name}-$i',
            outputDirectory: directory,
          );
        }
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Even unrelated settings have not finished yet.
      expect(store.other.isCompleted, isFalse);
      if (mode == ThemeMode.system) {
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        final mid = Theme.of(tester.element(find.text('首页')))
            .extension<GalleryTokens>()!
            .canvas;
        for (final dark in [true, false]) {
          expect(
            mid,
            isNot(GalleryTokens.forPalette('blue', dark: dark).canvas),
          );
        }
        await tester.pumpAndSettle();
        _expectHome(tester, Brightness.light);
      }
      await _stop(tester, store);
    });
  }

  for (final fail in [false, true]) {
    testWidgets('偏好${fail ? '读取失败' : '缺失'}时回退系统亮度', (tester) async {
      final store = _Store();
      await _start(tester, store, Brightness.dark, GlobalKey());
      if (fail) {
        store.mode.completeError(StateError('read failed'));
      } else {
        store.mode.complete(null);
      }
      await tester.pumpAndSettle();
      _expectHome(tester, Brightness.dark);
      await _stop(tester, store);
    });
  }

  testWidgets('读取超时可进入设置；返回首页后旧响应不能覆盖新选择', (tester) async {
    final store = _Store();
    await _start(tester, store, Brightness.light, GlobalKey());
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    final dark = find.text('深色');
    await tester.scrollUntilVisible(
      dark,
      250,
      scrollable: galleryVerticalScroll(),
    );
    await tester.ensureVisible(dark);
    await tester.pumpAndSettle();
    await tester.tap(dark);
    await tester.pumpAndSettle();
    expect(store.values[SettingsKeys.themeMode], 'dark');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.dark);
    store.mode.complete('light');
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.dark);
    await _stop(tester, store);
  });
}

class _Store extends MemorySettingsStore {
  _Store()
    : super({
        SettingsKeys.legalConsent: 'v2:analytics-off',
        SettingsKeys.monetEnabled: 'false',
      });

  Completer<String?>? receipt;
  final mode = Completer<String?>();
  final other = Completer<void>();
  int reads = 0;

  @override
  Future<String?> read(String key) async {
    if (key == SettingsKeys.legalConsent && receipt != null) {
      return receipt!.future;
    }
    if (key == SettingsKeys.themeMode) {
      reads++;
      return mode.future;
    }
    if (key == SettingsKeys.loggingEnabled) await other.future;
    return super.read(key);
  }
}

Future<void> _start(
  WidgetTester tester,
  _Store store,
  Brightness system,
  GlobalKey boundary,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  tester.platformDispatcher.platformBrightnessTestValue = system;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  _mockAnalytics(tester);
  final database = testDatabase();
  tester.binding.resetFirstFrameSent();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: LegalConsentGate(
        settingsStore: store,
        child: TransitCardAnalyzerApp(
          enableUpdateChecks: false,
          createDependencies: () => AppDependencies(
            database: database,
            channel: _NoopNfcChannel(),
            settingsStore: store,
            bundle: MissingTestAssets(),
            nfcAdapterStates: const Stream.empty(),
            felicaReaderSupport: () async => false,
            logger: AppLogger(store: MemoryLogStore()),
          ),
        ),
      ),
    ),
  );
  expect(tester.binding.sendFramesToEngine, isFalse);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  expect(store.reads, 1);
  expect(tester.binding.sendFramesToEngine, isFalse);
  expect(find.byType(MaterialApp), findsNothing);
}

void _expectHome(WidgetTester tester, Brightness target) {
  expect(tester.binding.sendFramesToEngine, isTrue);
  final home = find.byKey(const ValueKey('nav-bar'));
  final expected = GalleryTokens.forPalette(
    'blue',
    dark: target == Brightness.dark,
  );
  final actual = Theme.of(tester.element(home)).extension<GalleryTokens>()!;
  expect(actual.scheme.brightness, target);
  expect(actual.canvas, expected.canvas);
  expect(
    tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
    expected.canvas,
  );
  final bar = tester.widget<Container>(home).decoration! as ShapeDecoration;
  expect(bar.color, expected.surface.withValues(alpha: .78));
}

Future<void> _stop(WidgetTester tester, _Store store) async {
  store.other.complete();
  await tester.pumpAndSettle();
  expect(store.reads, 1);
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void _mockAnalytics(WidgetTester tester) {
  const analytics = MethodChannel('transit_card_analyzer/analytics');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(analytics, (_) async => false);
  addTearDown(() => messenger.setMockMethodCallHandler(analytics, null));
}

class _NoopNfcChannel implements NfcChannel {
  @override
  Future<NfcScanResult?> scanOnce() async => null;
  @override
  Future<void> stopScan() async {}
  @override
  Future<List<int>> transceive(List<int> apdu) async => const [0x6A, 0x82];
}
