// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/legal_consent_gate.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_color_engine.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_capture.dart';
import 'support/gallery_scroll.dart';
import 'support/test_database.dart';

void main() {
  const gold = Color(0xfffbc02d);
  const green = Color(0xff448860);
  for (final (mode, system, target) in [
    (ThemeMode.light, Brightness.dark, Brightness.light),
    (ThemeMode.dark, Brightness.light, Brightness.dark),
    (ThemeMode.system, Brightness.dark, Brightness.dark),
  ]) {
    testWidgets('莫奈首帧：$mode 解析后缓存，重启首帧直接使用壁纸色', (tester) async {
      final directory = Platform.environment['TRAFARCH_STARTUP_CAPTURE'];
      if (directory != null) {
        await prepareGalleryCapture(tester, outputDirectory: directory);
      }
      final boundary = GlobalKey();
      final store = _Store()..values.remove(SettingsKeys.monetEnabled);
      final wallpaper = Completer<Color?>();
      var calls = 0;
      _wallpaper(tester, () {
        calls++;
        return wallpaper.future;
      });
      await _start(tester, store, system, boundary);
      expect(calls, 1);
      store.mode.complete(mode.name);
      await tester.pump();
      wallpaper.complete(gold);
      await tester.pumpAndSettle();
      _expectHome(tester, target, seed: gold);
      expect(store.values[SettingsKeys.galleryMonetPalette], isNotEmpty);
      await _stop(tester, store);

      // 同一台设备再次冷启动：平台读取尚未返回，首帧已经是缓存的金色。
      // 重启用同一份持久化数据；不能带入 _Store 构造里的默认键。
      final restored = _Store()
        ..values.clear()
        ..values.addAll(store.values);
      final pending = Completer<Color?>();
      _wallpaper(tester, () => pending.future);
      await _start(tester, restored, system, boundary);
      restored.mode.complete(mode.name);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      _expectHome(tester, target, seed: gold);
      if (directory != null) {
        await captureGalleryFrame(
          tester,
          boundary: boundary,
          name: 'us006-${mode.name}-restart-16',
          outputDirectory: directory,
        );
      }
      pending.complete(gold);
      await tester.pumpAndSettle();
      _expectHome(tester, target, seed: gold);
      if (directory != null) {
        await captureGalleryFrame(
          tester,
          boundary: boundary,
          name: 'us006-${mode.name}-settled',
          outputDirectory: directory,
        );
      }
      await _stop(tester, restored);
    });
  }

  testWidgets('莫奈首帧：壁纸换色后按新色平滑更新，缓存随之刷新', (tester) async {
    final directory = Platform.environment['TRAFARCH_STARTUP_CAPTURE'];
    if (directory != null) {
      await prepareGalleryCapture(tester, outputDirectory: directory);
    }
    final boundary = GlobalKey();
    final store = _Store()
      ..values[SettingsKeys.monetEnabled] = 'true'
      ..values[SettingsKeys.galleryMonetPalette] = encodeGalleryMonetColors((
        primary: gold,
        secondary: null,
        tertiary: null,
      ));
    final pending = Completer<Color?>();
    _wallpaper(tester, () => pending.future);
    await _start(tester, store, Brightness.light, boundary);
    store.mode.complete('system');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    _expectHome(tester, Brightness.light, seed: gold);
    if (directory != null) {
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'us006-change-cached',
        outputDirectory: directory,
      );
    }
    pending.complete(green);
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, seed: green);
    if (directory != null) {
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'us006-change-new',
        outputDirectory: directory,
      );
    }
    await _stop(tester, store);
  });

  for (final failure in [false, true]) {
    testWidgets('莫奈首帧：系统色${failure ? '异常' : '缺失'}回退靛蓝', (tester) async {
      _wallpaper(tester, () async {
        if (failure) throw PlatformException(code: 'unavailable');
        return null;
      });
      final store = _Store()..values[SettingsKeys.monetEnabled] = 'true';
      await _start(tester, store, Brightness.dark, GlobalKey());
      store.mode.complete('light');
      await tester.pumpAndSettle();
      _expectHome(tester, Brightness.light);
      // 没有可用壁纸色时不写入任何缓存内容，也不留空值键。
      expect(store.values[SettingsKeys.galleryMonetPalette] ?? '', '');
      await _stop(tester, store);
    });
  }

  testWidgets('莫奈首帧：缓存损坏时回退靛蓝且不阻断启动', (tester) async {
    final store = _Store()
      ..values[SettingsKeys.monetEnabled] = 'true'
      ..values[SettingsKeys.galleryMonetPalette] = 'not-a-palette';
    _wallpaper(tester, () async => gold);
    await _start(tester, store, Brightness.dark, GlobalKey());
    store.mode.complete('light');
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, seed: gold);
    await _stop(tester, store);
  });

  testWidgets('莫奈首帧：关闭时仍不等壁纸，迟到响应不动手动配色', (tester) async {
    final pending = Completer<Color?>();
    _wallpaper(tester, () => pending.future);
    final store = _Store()
      ..values[SettingsKeys.manualPalette] = 'teal'
      ..values[SettingsKeys.galleryMonetPalette] = '';
    await _start(tester, store, Brightness.dark, GlobalKey());
    store.mode.complete('light');
    await tester.pump();
    if (!tester.binding.sendFramesToEngine) await tester.pump();
    _expectHome(tester, Brightness.light, palette: 'teal');
    pending.complete(gold);
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, palette: 'teal');
    await _stop(tester, store);
  });

  testWidgets('莫奈首帧：回到前台读取新壁纸色，迟到的首次响应不覆盖', (tester) async {
    final store = _Store()..values.remove(SettingsKeys.monetEnabled);
    final first = Completer<Color?>();
    var calls = 0;
    _wallpaper(tester, () {
      calls++;
      return calls == 1 ? first.future : Future<Color?>.value(green);
    });
    await _start(tester, store, Brightness.light, GlobalKey());
    store.mode.complete('system');
    await tester.pump();
    _resume(tester);
    await tester.pumpAndSettle();
    expect(calls, 2);
    _expectHome(tester, Brightness.light, seed: green);
    // 首次读取仍在途中；它不能覆盖回到前台后读到的新壁纸色。
    first.complete(gold);
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, seed: green);
    await _stop(tester, store);
  });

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

void _wallpaper(WidgetTester tester, Future<Color?> Function() seed) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(DynamicColorPlugin.channel, (call) async {
    expect(call.method, DynamicColorPlugin.methodName);
    final color = await seed();
    return color == null ? null : (Int32List(65)..[4] = color.toARGB32());
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(DynamicColorPlugin.channel, null),
  );
}

void _resume(WidgetTester tester) {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
}

GalleryTokens _tokens(WidgetTester tester) =>
    Theme.of(tester.element(find.byKey(const ValueKey('nav-bar'))))
        .extension<GalleryTokens>()!;

void _expectHome(
  WidgetTester tester,
  Brightness target, {
  Color? seed,
  String palette = 'blue',
}) {
  expect(tester.binding.sendFramesToEngine, isTrue);
  final home = find.byKey(const ValueKey('nav-bar'));
  final expected = GalleryTokens.forPalette(
    palette,
    monetSeed: seed,
    dark: target == Brightness.dark,
  );
  final actual = _tokens(tester);
  expect(actual.dynamic, seed != null);
  expect(actual.action, expected.action);
  final button = tester.widget<TextButton>(
    find.widgetWithText(TextButton, '开始读取'),
  );
  expect(button.style!.backgroundColor!.resolve({}), expected.action);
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
