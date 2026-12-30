import 'dart:async';
import 'dart:typed_data';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/legal_consent_gate.dart';
import 'package:transit_card_analyzer/gallery/gallery_design.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/shared/app_support.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_wallpaper.dart';
import 'support/platform_channels.dart';

const _home = Key('protected-home');

Widget _gate(SettingsStore store) => LegalConsentGate(
  settingsStore: store,
  child: const SizedBox(key: _home),
);

void main() {
  const analytics = MethodChannel('transit_card_analyzer/analytics');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  setUp(() {
    mockUnavailableGalleryWallpaper();
    messenger.setMockMethodCallHandler(
      analytics,
      (call) async => call.method == 'isAvailable' ? true : null,
    );
  });
  tearDown(() => messenger.setMockMethodCallHandler(analytics, null));
  testWidgets('浅色协议页按遮罩合成后的背景选择亮图标，退出后恢复深色', (tester) async {
    final style = interceptSystemStyle(tester);
    await tester.mountAndSettle(_gate(MemorySettingsStore()));
    expect(style()['statusBarIconBrightness'], 'Brightness.light');
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.light');
    expect(style()['systemNavigationBarColor'], Colors.transparent.toARGB32());
    expect(style()['systemNavigationBarContrastEnforced'], isFalse);
    await tester.tapAndSettle(find.text('同意并继续'));
    expect(style()['statusBarIconBrightness'], 'Brightness.dark');
    expect(style()['systemNavigationBarIconBrightness'], 'Brightness.dark');
  });

  testWidgets('首次启动时协议入场动画从第一帧沿用系统莫奈', (tester) async {
    const seed = Color(0xff438157);
    mockGalleryWallpaper(tester, () => seed);
    await tester.pumpWidget(_gate(MemorySettingsStore()));
    await tester.pump();
    final title = find.text(LegalConsentPrompt.title);
    final transitions = tester.widgetList<FadeTransition>(
      title.ancestor(find.byType(FadeTransition)),
    );
    expect(transitions, isNotEmpty);
    for (final transition in transitions) {
      expect(
        transition.opacity.value,
        greaterThan(0),
        reason: '首个可交互帧已有可见的协议内容',
      );
    }
    final expected = GalleryTokens.forPalette(
      'blue',
      dark: false,
      monetSeed: seed,
    );
    for (var i = 0; i < 3; i++) {
      final tokens = Theme.of(tester.element(title))
          .extension<GalleryTokens>()!;
      expect(tokens.dynamic, isTrue);
      expect(tokens.action, expected.action);
      expect(tokens.canvas, expected.canvas);
      expect(find.byKey(_home), findsNothing);
      await tester.pump(const Duration(milliseconds: 120));
    }
  });

  testWidgets('已关闭莫奈时协议动画跳过系统取色', (tester) async {
    var calls = 0;
    mockGalleryWallpaper(tester, () {
      calls++;
      return const Color(0xff438157);
    });
    final store = MemorySettingsStore({SettingsKeys.monetEnabled: 'false'});
    await tester.pumpWidget(_gate(store));
    await tester.pump();
    final title = find.text(LegalConsentPrompt.title);
    expect(
      Theme.of(tester.element(title)).extension<GalleryTokens>()!.dynamic,
      isFalse,
    );
    expect(calls, 0);
    expect(find.byKey(_home), findsNothing);
  });

  testWidgets('协议页取色超时后可继续使用，迟到的结果不重播动画', (tester) async {
    final pending = Completer<Object?>();
    messenger.setMockMethodCallHandler(
      DynamicColorPlugin.channel,
      (_) => pending.future,
    );
    await tester.pumpWidget(_gate(MemorySettingsStore()));
    await tester.pump();
    final title = find.text(LegalConsentPrompt.title);
    expect(title, findsNothing);
    await tester.pump(galleryStartupColorTimeout);
    await tester.pumpAndSettle();
    final element = tester.element(title);
    expect(Theme.of(element).extension<GalleryTokens>()!.dynamic, isFalse);
    pending.complete(Int32List(65)..[4] = 0xff438157);
    await tester.pumpAndSettle();
    expect(tester.element(title), same(element));
    expect(Theme.of(element).extension<GalleryTokens>()!.dynamic, isFalse);
    expect(find.byKey(_home), findsNothing);
    await tester.tapAndSettle(find.text('同意并继续'));
    expect(find.byKey(_home), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    testWidgets('2.x $brightness：窄窗大字下使用主题模态表面、可滚动按钮和减少动画', (tester) async {
      final dispatcher = tester.platformDispatcher;
      dispatcher.platformBrightnessTestValue = brightness;
      dispatcher.textScaleFactorTestValue = 2;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      addTearDown(dispatcher.clearTextScaleFactorTestValue);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 420);
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 28);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_gate(MemorySettingsStore()));
      await tester.pump();
      final title = find.text(LegalConsentPrompt.title);
      final tokens = Theme.of(tester.element(title))
          .extension<GalleryTokens>()!;
      expect(tokens.scheme.brightness, brightness);
      expect(
        tester.widget<Text>(title).style?.fontSize,
        GalleryTypography.section.fontSize,
      );
      final surface = tester
          .widgetList<Material>(title.ancestor(find.byType(Material)))
          .first;
      expect(surface.color, tokens.surface);
      expect(
        (surface.shape! as RoundedRectangleBorder).side.color,
        tokens.line,
      );
      final frame = find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).boxShadow?.last.blurRadius ==
                48,
      );
      expect(frame, findsOneWidget);
      final rect = tester.getRect(frame);
      expect(rect.top, greaterThanOrEqualTo(24));
      expect(rect.bottom, lessThanOrEqualTo(420 - 28));
      expect(
        tester
            .widgetList<ScaleTransition>(
              title.ancestor(find.byType(ScaleTransition)),
            )
            .first
            .scale
            .value,
        1,
      );
      for (final label in [AppSupport.eulaLabel, '隐私政策', '不同意并退出', '同意并继续']) {
        final button = find.text(label);
        await tester.ensureVisible(button);
        expect(button.hitTestable(), findsOneWidget);
      }
      await tester.tapAndPump(find.text('同意并继续'));
      expect(find.byKey(_home), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('2.x 两份全文复用浏览器、失败时显示悬浮提示，拒绝和返回均不写入', (tester) async {
    final store = MemorySettingsStore();
    const channel = MethodChannel('transit_card_analyzer/browser');
    final messenger = tester.binding.defaultBinaryMessenger;
    final urls = <String>[];
    String? copied;
    var exits = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'openCustomTab');
      urls.add((call.arguments as Map)['url'] as String);
      return urls.length == 1 ? 'default_browser' : null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits++;
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await tester.mountAndSettle(_gate(store));
    await tester.tapAndSettle(find.text(AppSupport.eulaLabel));
    await tester.tapAndPump(find.text('隐私政策'), advanceMs: 400);
    expect(urls, [AppSupport.eula, AppSupport.privacy]);
    expect(copied, AppSupport.privacy);
    expect(find.text('链接已复制到剪贴板，请前往浏览器打开'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.popAndSettle();
    final beforeDecline = exits;
    await tester.tap(find.text('不同意并退出'));
    expect(exits, beforeDecline + 1);
    expect(store.values, isEmpty);
    expect(find.byKey(_home), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首次协议在短窗可用键盘翻页，焦点按顺序到达全部操作', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 295);
    addTearDown(tester.view.reset);
    final store = MemorySettingsStore();
    await tester.mountAndSettle(_gate(store));

    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, 0);

    for (final label in [
      AppSupport.eulaLabel,
      '隐私政策',
      'Firebase 分析',
      '不同意并退出',
      '同意并继续',
    ]) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final button = find.text(label);
      expect(Focus.of(tester.element(button)).hasFocus, isTrue, reason: label);
      expect(button.hitTestable(), findsOneWidget);
    }
    expect(store.values, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(_home), findsOneWidget);
  });

  testWidgets('保存成功后退出弹窗，重启沿用同意记录', (tester) async {
    final store = _PendingConsentStore();
    await tester.mountAndSettle(_gate(store));
    await tester.tapAndPump(find.text('同意并继续'));
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(find.byKey(_home), findsNothing);
    store.pending.complete();
    await tester.pumpFromStart(70);
    expect(find.byKey(_home), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byKey(_home), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.mountAndSettle(_gate(store));
    expect(find.byKey(_home), findsOneWidget);
    expect(find.text(LegalConsentPrompt.title), findsNothing);
  });
}

class _PendingConsentStore extends MemorySettingsStore {
  final pending = Completer<void>();
  @override
  Future<void> write(String key, String value) async {
    await pending.future;
    await super.write(key, value);
  }
}
