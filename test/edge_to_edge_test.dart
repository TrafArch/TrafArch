import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/legal_consent_gate.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/main.dart' as production;
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/test_database.dart';

void _window(WidgetTester tester, Size size, FakeViewPadding insets) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.viewPadding = insets;
  tester.view.padding = insets;
}

AppDependencies _app() => AppDependencies(
  database: testDatabase(),
  settingsStore: MemorySettingsStore(),
  bundle: MissingTestAssets(),
  channel: _NoopNfc(),
  logger: AppLogger(store: MemoryLogStore()),
);

void main() {
  testWidgets('系统栏回执迟到时已开始核对本地协议，仍不提前展示主页', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final mode = Completer<void>();
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final directory = Completer<String?>();
    var readingConsent = false;
    messenger.setMockMethodCallHandler(paths, (call) async {
      readingConsent = true;
      return directory.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    var requested = false;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
        requested = true;
        await mode.future;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final boot = production.main();
    try {
      await tester.pump(Duration.zero);
      await tester.pump();
      expect(requested, isTrue);
      expect(readingConsent, isTrue);
      expect(find.byType(LegalConsentGate), findsOneWidget);
      expect(find.byType(TransitCardAnalyzerApp), findsNothing);
    } finally {
      mode.complete();
      await boot;
      await tester.pump(Duration.zero);
      await tester.pumpWidget(const SizedBox());
      directory.complete(null);
      await tester.pump(const Duration(seconds: 4));
    }
  });

  testWidgets('首屏仅创建当前使用的主题，切换亮暗与高对比仍保留页面及已用配色', (tester) async {
    final dispatcher = tester.platformDispatcher;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      highContrast: true,
    );
    final app = _app();
    await tester.runAsync(app.init);
    await tester.pumpWidget(
      TransitCardAnalyzerApp(
        createDependencies: () => app,
        enableUpdateChecks: false,
      ),
    );
    await tester.pumpAndSettle();
    final page = find.text('开始读取');
    final element = tester.element(page);
    GalleryTokens check({required bool dark, required bool contrast}) {
      final root = tester.widget<MaterialApp>(find.byType(MaterialApp));
      final themes = [
        ?root.theme,
        ?root.darkTheme,
        ?root.highContrastTheme,
        ?root.highContrastDarkTheme,
      ];
      final tokens = Theme.of(tester.element(page)).extension<GalleryTokens>()!;
      expect(tester.element(page), same(element));
      expect(tokens.dark, dark);
      expect(tokens.highContrast, contrast);
      expect(themes, hasLength(1), reason: '冷启动无需生成其他亮度或对比度的主题');
      expect(themes.single.extension<GalleryTokens>(), same(tokens));
      return tokens;
    }

    final initial = check(dark: true, contrast: true);
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      highContrast: false,
    );
    await tester.pumpAndSettle();
    check(dark: true, contrast: false);
    dispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    check(dark: false, contrast: false);
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      highContrast: true,
    );
    await tester.pumpAndSettle();
    check(dark: false, contrast: true);
    await app.settings.setThemeMode(ThemeMode.dark);
    await tester.pumpAndSettle();
    expect(check(dark: true, contrast: true), same(initial));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('系统栏图标跟随明暗主题，进入设置及返回后仍保持可读', (tester) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    _window(
      tester,
      const Size(390, 844),
      const FakeViewPadding(top: 32, bottom: 24),
    );
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final app = _app();
    await tester.runAsync(app.init);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpWidget(
      TransitCardAnalyzerApp(createDependencies: () => app),
    );
    await tester.pumpAndSettle();
    MaterialApp appWidget() => tester.widget(find.byType(MaterialApp));
    expect(appWidget().themeAnimationDuration, Duration.zero);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pump();
    expect(appWidget().themeAnimationDuration, Duration.zero);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: false);
    await tester.pump();
    expect(appWidget().themeAnimationDuration, Duration.zero);

    Map<dynamic, dynamic> style() =>
        calls
                .lastWhere(
                  (call) =>
                      call.method == 'SystemChrome.setSystemUIOverlayStyle',
                )
                .arguments
            as Map<dynamic, dynamic>;

    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.dark');
    expect(style()['statusBarIconBrightness'], 'Brightness.dark');
    final tokens = appWidget().theme!.extension<GalleryTokens>()!;
    expect(style()['systemNavigationBarColor'], tokens.canvas.toARGB32());

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.light');
    expect(style()['statusBarIconBrightness'], 'Brightness.light');
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.text('读卡与数据'), findsOneWidget);
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.light');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.dark');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}

class _NoopNfc implements NfcChannel {
  @override
  Future<NfcScanResult?> scanOnce() async => null;
  @override
  Future<void> stopScan() async {}
  @override
  Future<List<int>> transceive(List<int> apdu) async => const [0x6A, 0x82];
}
