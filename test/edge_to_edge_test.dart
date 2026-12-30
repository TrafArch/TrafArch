import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/app/legal_consent_gate.dart';
import 'package:transit_card_analyzer/app/trafarch_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_popup.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/main.dart' as production;
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_fixture.dart';
import 'support/platform_channels.dart';
import 'support/test_app.dart';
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
  channel: IdleNfcChannel(),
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
    await tester.mountAndSettle(appWithoutUpdates(app));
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

  testWidgets('内层确认框和根对话框按遮罩调整图标，关闭后恢复', (tester) async {
    addTearDown(tester.view.reset);
    _window(
      tester,
      const Size(412, 892),
      const FakeViewPadding(top: 40, bottom: 24),
    );
    final c = sampleGalleryController()
      ..hasRead = true
      ..navigate(GalleryPage.cards);
    addTearDown(c.dispose);
    await tester.mountAndSettle(GalleryApp(controller: c));
    void expectIcons(Brightness brightness) {
      final style = SystemChrome.latestStyle!;
      expect(style.statusBarIconBrightness, brightness);
      expect(style.systemNavigationBarIconBrightness, brightness);
      expect(style.systemNavigationBarContrastEnforced, isFalse);
    }

    c.showOverlay(GalleryOverlay.delete, card: c.current);
    await tester.pumpAndSettle();
    expectIcons(Brightness.light);
    c.back();
    await tester.pumpAndSettle();
    expectIcons(Brightness.dark);
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    final closed = showGalleryDialog<void>(
      context: navigator.overlay!.context,
      builder: (_) => const AlertDialog(title: Text('根对话框')),
    );
    await tester.pumpAndSettle();
    expectIcons(Brightness.light);
    navigator.pop();
    await tester.pumpAndSettle();
    await closed;
    expectIcons(Brightness.dark);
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
    final app = _app();
    await tester.runAsync(app.init);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.mountAndSettle(
      TransitCardAnalyzerApp(createDependencies: () => app),
    );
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

    final style = SystemChrome.latestStyle!;
    expect(style.systemNavigationBarIconBrightness, Brightness.dark);
    expect(style.statusBarIconBrightness, Brightness.dark);
    expect(style.systemNavigationBarColor, Colors.transparent);
    expect(style.statusBarColor, Colors.transparent);
    expect(style.systemNavigationBarContrastEnforced, isFalse);
    expect(style.systemStatusBarContrastEnforced, isFalse);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(
      SystemChrome.latestStyle!.systemNavigationBarIconBrightness,
      Brightness.light,
    );
    expect(SystemChrome.latestStyle!.statusBarIconBrightness, Brightness.light);
    await tester.tapAndSettle(find.byTooltip('设置'));
    expect(find.text('读卡与数据'), findsOneWidget);
    expect(
      SystemChrome.latestStyle!.systemNavigationBarIconBrightness,
      Brightness.light,
    );
    await tester.popAndSettle();
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(
      SystemChrome.latestStyle!.systemNavigationBarIconBrightness,
      Brightness.dark,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
