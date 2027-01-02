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
import 'package:transit_card_analyzer/app/startup_placeholder.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/gallery/gallery_color_engine.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_capture.dart';
import 'support/platform_channels.dart';
import 'support/test_database.dart';

void main() {
  const gold = Color(0xfffbc02d);
  const green = Color(0xff448860);
  testWidgets('初次确认后外观仍在等待时，协议画布连续保留至真实首页', (tester) async {
    _mockAnalytics(tester);
    _wallpaper(tester, () async => gold);
    final store = _Store()..values.clear();
    final database = testDatabase();
    var created = 0;
    tester.binding.resetFirstFrameSent();
    await tester.mountAndSettle(
      LegalConsentGate(
        settingsStore: store,
        child: TransitCardAnalyzerApp(
          enableUpdateChecks: false,
          createDependencies: () {
            created++;
            return AppDependencies(
              database: database,
              channel: IdleNfcChannel(),
              settingsStore: store,
              bundle: MissingTestAssets(),
              nfcAdapterStates: const Stream.empty(),
              felicaReaderSupport: () async => false,
              logger: AppLogger(store: MemoryLogStore()),
            );
          },
        ),
      ),
    );
    final title = find.text(LegalConsentPrompt.title);
    final theme = Theme.of(tester.element(title));
    expect(created, 0);
    expect(tester.binding.sendFramesToEngine, isTrue);
    await tester.tapAndPump(find.text('同意并继续'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (find.byType(StartupPlaceholder).evaluate().isNotEmpty) {
        final background = tester.widget<ColoredBox>(
          find.byType(StartupPlaceholder).descendant(find.byType(ColoredBox)),
        );
        expect(background.color, theme.scaffoldBackgroundColor);
        expect(background.color.a, 1);
      } else {
        expect(title, findsOneWidget);
      }
      expect(find.byValueKey('nav-bar'), findsNothing);
    }
    expect(find.byType(StartupPlaceholder), findsOneWidget);
    expect(created, 1);
    store.mode.complete('light');
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, seed: gold);
    expect(created, 1);
    await _stop(tester, store);
  });

  testWidgets('手动配色恢复前台时不重复请求壁纸', (tester) async {
    final store = _Store()..values[SettingsKeys.manualPalette] = 'teal';
    var calls = 0;
    _wallpaper(tester, () async {
      calls++;
      return green;
    });
    await _start(tester, store, Brightness.light, GlobalKey());
    store.mode.complete('light');
    await tester.pumpAndSettle();
    expect(calls, 1);
    _resume(tester);
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, palette: 'teal');
    await _stop(tester, store);
    expect(calls, 1);
  });

  testWidgets('莫奈和外观均已就绪时，第一次绘制的首页立即提交', (tester) async {
    final store = _Store()..values[SettingsKeys.monetEnabled] = 'true';
    _wallpaper(tester, () async => gold);
    await _start(tester, store, Brightness.dark, GlobalKey());
    store.mode.complete('light');
    await tester.idle();
    bool? submitted;
    final binding = tester.binding;
    binding.addPostFrameCallback((_) => submitted = binding.sendFramesToEngine);
    await tester.pump();
    _expectHome(tester, Brightness.light, seed: gold);
    await _stop(tester, store);
    expect(submitted, isTrue);
  });
  for (final (mode, system, target) in [
    (ThemeMode.light, Brightness.dark, Brightness.light),
    (ThemeMode.dark, Brightness.light, Brightness.dark),
    (ThemeMode.system, Brightness.dark, Brightness.dark),
  ]) {
    testWidgets('莫奈首帧：$mode 首次及换壁纸重启等 120ms，首帧起逐帧稳定', (tester) async {
      final directory = Platform.environment['TRAFARCH_STARTUP_CAPTURE'];
      if (directory != null) {
        await prepareGalleryCapture(tester, outputDirectory: directory);
      }
      final boundary = GlobalKey();
      final database = testDatabase();
      var store = _Store()..values.remove(SettingsKeys.monetEnabled);
      for (final (stage, seed) in [('cold', gold), ('restart', green)]) {
        final wallpaper = Completer<Color?>();
        var calls = 0;
        _wallpaper(tester, () {
          calls++;
          return wallpaper.future;
        });
        await _start(tester, store, system, boundary, database: database);
        expect(calls, 1);
        store.mode.complete(mode.name);
        await tester.pump();
        // Appearance is ready, but even a valid old seed must stay hidden.
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.binding.sendFramesToEngine, isFalse);
        expect(find.byType(MaterialApp), findsNothing);
        wallpaper.complete(seed);
        await tester.pump();
        if (!tester.binding.sendFramesToEngine) await tester.pump();
        for (var frame = 0; frame <= 20; frame++) {
          if (frame > 0) await tester.pump(const Duration(milliseconds: 16));
          _expectHome(tester, target, seed: seed);
          if (directory != null && const {0, 8, 20}.contains(frame)) {
            await captureGalleryFrame(
              tester,
              boundary: boundary,
              name: 'us006-${mode.name}-$stage-$frame',
              outputDirectory: directory,
            );
          }
        }
        expect(calls, 1);
        expect(store.other.isCompleted, isFalse);
        expect(
          decodeGalleryMonetColors(
            store.values[SettingsKeys.galleryMonetPalette],
          )?.primary,
          seed,
        );
        await _stop(tester, store);
        store = _Store()
          ..values.clear()
          ..values.addAll(store.values);
      }
    });
  }

  final cachedGold = encodeGalleryMonetColors((
    primary: gold,
    secondary: null,
    tertiary: null,
  ));
  testWidgets('外观读取和系统取色同时超时，只等两者中更慢的一项', (tester) async {
    final store = _Store()
      ..values[SettingsKeys.monetEnabled] = 'true'
      ..values[SettingsKeys.galleryMonetPalette] = cachedGold;
    final pending = Completer<Color?>();
    _wallpaper(tester, () => pending.future);
    await _start(tester, store, Brightness.dark, GlobalKey());
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();
    _expectHome(tester, Brightness.dark, seed: gold);
    // Neither a stale platform response nor a timed-out setting repaints home.
    store.mode.complete('light');
    pending.complete(green);
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.dark, seed: gold);
    await _stop(tester, store);
  });

  testWidgets('取色等待结束但外观仍在读取时，首帧可用刚到的真实系统色', (tester) async {
    final store = _Store()
      ..values[SettingsKeys.monetEnabled] = 'true'
      ..values[SettingsKeys.galleryMonetPalette] = cachedGold;
    final pending = Completer<Color?>();
    _wallpaper(tester, () => pending.future);
    await _start(tester, store, Brightness.light, GlobalKey());
    await tester.pump(galleryStartupColorTimeout);
    expect(tester.binding.sendFramesToEngine, isFalse);
    pending.complete(green);
    await tester.pump();
    store.mode.complete('dark');
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.dark, seed: green);
    expect(store.paletteWrites, 1);
    await _stop(tester, store);
  });

  testWidgets('系统取色在慢外观读取期间已完成，首次展示不重复写未变化的缓存', (tester) async {
    final store = _Store()
      ..values[SettingsKeys.monetEnabled] = 'true'
      ..values[SettingsKeys.galleryMonetPalette] = cachedGold;
    _wallpaper(tester, () async => gold);
    await _start(tester, store, Brightness.light, GlobalKey());
    store.mode.complete('light');
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, seed: gold);
    expect(store.paletteWrites, 0);
    await _stop(tester, store);
  });

  testWidgets('壁纸缓存写入失败，回到前台重试同色并用于下次启动超时回退', (tester) async {
    final database = testDatabase();
    final first = Completer<void>();
    final store = _Store()
      ..values[SettingsKeys.monetEnabled] = 'true'
      ..values[SettingsKeys.galleryMonetPalette] = cachedGold
      ..firstPaletteWrite = first;
    _wallpaper(tester, () async => green);
    await _start(
      tester,
      store,
      Brightness.light,
      GlobalKey(),
      database: database,
    );
    store.mode.complete('light');
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, seed: green);
    first.completeError(FileSystemException('disk full'));
    await tester.pumpAndSettle();
    expect(store.values[SettingsKeys.galleryMonetPalette], cachedGold);
    expect(store.paletteWrites, 1);

    _resume(tester);
    await tester.pumpAndSettle();
    expect(
      decodeGalleryMonetColors(store.values[SettingsKeys.galleryMonetPalette])
          ?.primary,
      green,
    );
    _resume(tester);
    await tester.pumpAndSettle();
    expect(store.paletteWrites, 2);
    await _stop(tester, store);

    final restarted = _Store()..values.addAll(store.values);
    final pending = Completer<Color?>();
    _wallpaper(tester, () => pending.future);
    await _start(
      tester,
      restarted,
      Brightness.light,
      GlobalKey(),
      database: database,
    );
    restarted.mode.complete('light');
    await tester.pumpFromStart(500);
    await tester.pump();
    _expectHome(tester, Brightness.light, seed: green);
    pending.complete(green);
    await _stop(tester, restarted);
  });

  for (final revert in [false, true]) {
    testWidgets('旧写入延迟时立即显示最新壁纸，合并重复缓存请求，改回原色=$revert', (tester) async {
      final first = Completer<void>();
      final store = _Store()
        ..values[SettingsKeys.monetEnabled] = 'true'
        ..firstPaletteWrite = first;
      var color = gold;
      _wallpaper(tester, () async => color);
      await _start(tester, store, Brightness.light, GlobalKey());
      store.mode.complete('light');
      await tester.pumpAndSettle();
      expect(store.paletteWrites, 1);
      color = green;
      _resume(tester);
      await tester.pumpAndSettle();
      _expectHome(tester, Brightness.light, seed: green);
      if (revert) color = gold;
      _resume(tester);
      await tester.pumpAndSettle();
      expect(store.paletteWrites, 1);
      first.complete();
      await tester.pumpAndSettle();
      _expectHome(tester, Brightness.light, seed: color);
      expect(
        decodeGalleryMonetColors(store.values[SettingsKeys.galleryMonetPalette])
            ?.primary,
        color,
      );
      _resume(tester);
      await tester.pumpAndSettle();
      expect(store.paletteWrites, revert ? 1 : 2);
      await _stop(tester, store);
    });
  }

  testWidgets('莫奈首帧：缓存阻塞不挡系统色，迟到旧缓存不能覆盖', (tester) async {
    final cache = Completer<String?>();
    final store = _Store()
      ..values[SettingsKeys.monetEnabled] = 'true'
      ..cache = cache;
    final pending = Completer<Color?>();
    _wallpaper(tester, () => pending.future);
    await _start(tester, store, Brightness.light, GlobalKey());
    store.mode.complete('system');
    await tester.pump();
    pending.complete(green);
    await tester.pump();
    await tester.pump();
    _expectHome(tester, Brightness.light, seed: green);
    cache.complete(cachedGold);
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, seed: green);
    expect(
      decodeGalleryMonetColors(store.values[SettingsKeys.galleryMonetPalette])
          ?.primary,
      green,
    );
    await _stop(tester, store);
  });

  for (final cached in [false, true]) {
    testWidgets('莫奈首帧：平台超时有界回退，缓存可用=$cached', (tester) async {
      final store = _Store()..values[SettingsKeys.monetEnabled] = 'true';
      if (cached) {
        store.values[SettingsKeys.galleryMonetPalette] = cachedGold;
      } else {
        store.cache = Completer<String?>();
      }
      final pending = Completer<Color?>();
      _wallpaper(tester, () => pending.future);
      await _start(tester, store, Brightness.light, GlobalKey());
      store.mode.complete('system');
      await tester.pumpFromStart(500);
      await tester.pump();
      _expectHome(tester, Brightness.light, seed: cached ? gold : null);
      pending.complete(green);
      store.cache?.complete(cachedGold);
      await tester.pumpAndSettle();
      _expectHome(tester, Brightness.light, seed: cached ? gold : null);
      await _stop(tester, store);
    });
  }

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

  testWidgets('莫奈首帧：缓存损坏时仍使用有效系统色', (tester) async {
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

  testWidgets('莫奈首帧：手动开启使用新请求，启动响应晚到不覆盖', (tester) async {
    final store = _Store()..values[SettingsKeys.manualPalette] = 'teal';
    final first = Completer<Color?>();
    var calls = 0;
    _wallpaper(tester, () => ++calls == 1 ? first.future : Future.value(green));
    await _start(tester, store, Brightness.light, GlobalKey());
    store.mode.complete('light');
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, palette: 'teal');
    await tester.tapAndSettle(find.byTooltip('设置'));
    final toggle = find.widgetWithText(SwitchListTile, '莫奈取色');
    await tester.scrollGalleryTo(toggle, 250);
    await tester.ensureVisibleAndSettle(toggle);
    await tester.tapAndSettle(toggle);
    expect(calls, 2);
    await tester.popAndSettle();
    _expectHome(tester, Brightness.light, seed: green);
    first.complete(gold);
    await tester.pumpAndSettle();
    _expectHome(tester, Brightness.light, seed: green);
    expect(
      decodeGalleryMonetColors(store.values[SettingsKeys.galleryMonetPalette])
          ?.primary,
      green,
    );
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
      channel: IdleNfcChannel(),
    );
    await tester.runAsync(app.init);
    await tester.mountAndSettle(
      TransitCardAnalyzerApp(createDependencies: () => app),
    );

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
    store.receipt!.complete('v3:analytics-off');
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
        await tester.pumpFromStart(120);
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
    await tester.tapAndSettle(find.byTooltip('设置'));
    final dark = find.text('深色');
    await tester.scrollGalleryTo(dark, 250);
    await tester.ensureVisibleAndSettle(dark);
    await tester.tapAndSettle(dark);
    expect(store.values[SettingsKeys.themeMode], 'dark');
    await tester.popAndSettle();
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
        SettingsKeys.legalConsent: 'v3:analytics-off',
        SettingsKeys.monetEnabled: 'false',
      });

  Completer<String?>? receipt;
  Completer<String?>? cache;
  Completer<void>? firstPaletteWrite;
  final mode = Completer<String?>();
  final other = Completer<void>();
  int reads = 0;
  int paletteWrites = 0;

  @override
  Future<void> write(String key, String value) async {
    if (key == SettingsKeys.galleryMonetPalette) {
      paletteWrites++;
      if (paletteWrites == 1 && firstPaletteWrite != null) {
        await firstPaletteWrite!.future;
      }
    }
    return super.write(key, value);
  }

  @override
  Future<String?> read(String key) async {
    if (key == SettingsKeys.legalConsent && receipt != null) {
      return receipt!.future;
    }
    if (key == SettingsKeys.galleryMonetPalette && cache != null) {
      return cache!.future;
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
  GlobalKey boundary, {
  AppDatabase? database,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  tester.platformDispatcher.platformBrightnessTestValue = system;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  _mockAnalytics(tester);
  final archive = database ?? testDatabase();
  tester.binding.resetFirstFrameSent();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: LegalConsentGate(
        settingsStore: store,
        child: TransitCardAnalyzerApp(
          enableUpdateChecks: false,
          createDependencies: () => AppDependencies(
            database: archive,
            channel: IdleNfcChannel(),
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
  await tester.pumpFromStart(120);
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
    Theme.of(tester.element(find.byValueKey('nav-bar')))
        .extension<GalleryTokens>()!;

void _expectHome(
  WidgetTester tester,
  Brightness target, {
  Color? seed,
  String palette = 'blue',
}) {
  expect(tester.binding.sendFramesToEngine, isTrue);
  final home = find.byValueKey('nav-bar');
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
