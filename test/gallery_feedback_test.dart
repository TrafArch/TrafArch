import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_design.dart';
import 'package:transit_card_analyzer/gallery/gallery_feedback.dart';
import 'package:transit_card_analyzer/gallery/gallery_layout.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

void main() {
  setUpAll(() => GalleryFeedbackHost.debugAnimateCountdown = true);
  final surface = find.byKey(const ValueKey('gallery-feedback'));
  late BuildContext pageContext;

  Future<void> mount(
    WidgetTester tester, {
    GalleryTokens? tokens,
    Size size = const Size(412, 892),
    bool reduced = false,
    bool accessible = false,
    bool mainPage = true,
    bool docked = false,
    double scale = 1,
    double keyboard = 0,
    bool cleanup = true,
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    if (cleanup) addTearDown(tester.view.reset);
    final theme =
        tokens ??
        GalleryTokens(scheme: GalleryPalette.values.first.scheme(false));
    await tester.pumpWidget(
      MaterialApp(
        theme: theme.theme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: const EdgeInsets.only(top: 24),
            viewPadding: const EdgeInsets.only(top: 24, bottom: 24),
            viewInsets: EdgeInsets.only(bottom: keyboard),
            textScaler: TextScaler.linear(scale),
            accessibleNavigation: accessible,
            disableAnimations: reduced,
          ),
          child: GalleryFeedbackHost(
            mainPage: mainPage,
            docked: docked,
            child: child!,
          ),
        ),
        home: Builder(
          builder: (context) {
            pageContext = context;
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  Future<void> show(
    WidgetTester tester,
    String message, {
    GalleryFeedbackType type = GalleryFeedbackType.success,
    String? title,
  }) async {
    GalleryFeedbackHost.show(pageContext, message, type: type, title: title);
    await tester.pumpAndSettle();
  }

  const current = '当前版本已是最新版本';
  final fill = find.byKey(const ValueKey('update-countdown-fill'));
  final close = find.byKey(const ValueKey('gallery-feedback-dismiss'));

  Future<void> showCurrent(WidgetTester tester) async {
    GalleryFeedbackHost.show(
      pageContext,
      current,
      type: GalleryFeedbackType.updateSuccess,
    );
    await tester.pump();
  }

  testWidgets('最新版本提示从顶部滑入，底色从右向左匀速退完五秒后向上离场', (tester) async {
    await mount(tester);
    await showCurrent(tester);
    final height = tester.getSize(surface).height;
    final start = tester.getTopLeft(surface);
    expect(start.dy, closeTo(36 - height, .01));
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.getTopLeft(surface).dy, inExclusiveRange(start.dy, 36));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    final banner = tester.getRect(surface);
    final label = tester.getRect(find.text(current));
    final button = tester.getRect(close);
    expect(banner.top, 36);
    expect(tester.getRect(fill), banner);
    expect(tester.getRect(fill).contains(button.center), isTrue);
    for (final remaining in [.8, .6, .4, .2]) {
      await tester.pump(const Duration(seconds: 1));
      final rect = tester.getRect(fill);
      expect(rect.left, banner.left);
      expect(rect.height, banner.height);
      expect(rect.width / banner.width, closeTo(remaining, .002));
      expect(tester.getRect(find.text(current)), label);
      expect(tester.getRect(close), button);
    }
    await tester.pump(const Duration(milliseconds: 1001));
    await tester.pump();
    expect(tester.getSize(fill).width, 0);
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getTopLeft(surface).dy, lessThan(banner.top));
    await tester.pump(const Duration(milliseconds: 100));
    expect(surface, findsNothing);
  });

  testWidgets('倒计时跟随亮暗莫奈和预设配色，换色不重置时间，关闭后轮到下一条', (tester) async {
    final violet = GalleryTokens.forPalette(
      'indigo',
      dark: false,
      monetSeed: const Color(0xff8634ab),
    );
    final green = GalleryTokens.forPalette(
      'indigo',
      dark: true,
      monetSeed: const Color(0xff328352),
    );
    final preset = GalleryTokens.forPalette('indigo', dark: false);
    await mount(tester, tokens: violet);
    await showCurrent(tester);
    await tester.pump(const Duration(milliseconds: 240));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final colors = <Color>{};
    for (final tokens in [violet, green, preset]) {
      if (tokens != violet) {
        await mount(tester, tokens: tokens, cleanup: false, settle: false);
        await tester.pump(const Duration(milliseconds: 300));
      }
      final color = tester.widget<ColoredBox>(fill).color;
      colors.add(color);
      expect(
        color,
        Color.alphaBlend(
          tokens.action.withValues(alpha: .12),
          tokens.feedbackSurface,
        ),
      );
      expect(_contrast(tokens.text, color), greaterThanOrEqualTo(4.5));
      expect(
        tester.getSize(fill).width / tester.getSize(surface).width,
        closeTo(
          tokens == violet
              ? .8
              : tokens == green
              ? .74
              : .68,
          .01,
        ),
      );
    }
    expect(colors, hasLength(3));
    GalleryFeedbackHost.show(pageContext, '已复制');
    await tester.tap(close);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getTopLeft(surface).dy, lessThan(36));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text(current), findsNothing);
    expect(find.text('已复制'), findsOneWidget);
    expect(fill, findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
  });

  testWidgets('减少动效时保留静态最新提示，读屏延长阅读时间且只播报一次', (tester) async {
    final semantics = tester.ensureSemantics();
    await mount(tester, accessible: true, reduced: true);
    await showCurrent(tester);
    expect(tester.getTopLeft(surface).dy, 36);
    expect(find.bySemanticsLabel(current), findsOneWidget);
    final original = tester.getRect(fill);
    await tester.pump(const Duration(seconds: 6));
    expect(tester.getRect(fill), original);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(surface, findsNothing);
    semantics.dispose();
  });

  for (final accessible in [false, true]) {
    testWidgets('短时读卡错误在读屏时延长阅读时间，普通模式按原计划收起 $accessible', (tester) async {
      await mount(tester, accessible: accessible, reduced: true);
      GalleryFeedbackHost.readStatus(
        pageContext,
        Object(),
        '读取中断，请重新贴卡',
        type: GalleryFeedbackType.error,
        lifetime: const Duration(seconds: 2),
      );
      await tester.pump();
      expect(surface, findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(surface, accessible ? findsOneWidget : findsNothing);
      if (accessible) {
        await tester.pump(const Duration(seconds: 7));
        await tester.pump();
        expect(surface, findsNothing);
      }
    });
  }

  testWidgets('读卡错误已显示时开启读屏，为当前提示重新留出阅读时间', (tester) async {
    await mount(tester, reduced: true);
    GalleryFeedbackHost.readStatus(
      pageContext,
      Object(),
      '读取中断，请重新贴卡',
      type: GalleryFeedbackType.error,
      lifetime: const Duration(seconds: 2),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1500));
    await mount(tester, reduced: true, accessible: true, cleanup: false);
    await tester.pump(const Duration(seconds: 9));
    expect(surface, findsOneWidget);
    expect(find.bySemanticsLabel('操作失败，读取中断，请重新贴卡'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(surface, findsNothing);
  });

  testWidgets('读卡确认等待期间开启读屏，原倒计时不再提前跳过确认', (tester) async {
    await mount(tester);
    var updates = 0;
    var skips = 0;
    GalleryFeedbackHost.readStatus(
      pageContext,
      Object(),
      '已有通勤卡',
      actionLabel: '更新',
      onAction: () => updates++,
      onClosed: () => skips++,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await mount(tester, accessible: true, cleanup: false, settle: false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 8));
    expect(skips, 0);
    await tester.tap(find.text('更新'));
    await tester.pumpAndSettle();
    expect((updates, skips), (1, 0));
    expect(surface, findsNothing);
  });

  testWidgets('新一轮检查成功时倒计时重新开始，读卡接管后不再被旧提示关闭', (tester) async {
    await mount(tester);
    await showCurrent(tester);
    await tester.pump(const Duration(milliseconds: 240));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await showCurrent(tester);
    expect(tester.getRect(fill), tester.getRect(surface));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text(current), findsOneWidget);
    final read = Object();
    GalleryFeedbackHost.readStatus(pageContext, read, '正在读卡', loading: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('正在读卡'), findsOneWidget);
    expect(fill, findsNothing);
    GalleryFeedbackHost.readStatus(pageContext, read, null);
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
  });

  testWidgets('上一条正在收起时再次检查完成，只显示一条新提示', (tester) async {
    await mount(tester);
    await showCurrent(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(close);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await showCurrent(tester);
    await showCurrent(tester);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect(find.text(current), findsOneWidget);
    expect(tester.getRect(fill), tester.getRect(surface));
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
  });

  testWidgets('读屏时进度延长到十秒，消息和关闭按钮各自保持一个语义节点', (tester) async {
    final semantics = tester.ensureSemantics();
    await mount(tester, accessible: true);
    await showCurrent(tester);
    await tester.pump(const Duration(milliseconds: 5240));
    expect(
      tester.getSize(fill).width,
      closeTo(tester.getSize(surface).width / 2, .1),
    );
    expect(find.bySemanticsLabel(current), findsOneWidget);
    expect(find.bySemanticsLabel('关闭提示'), findsOneWidget);
    semantics.dispose();
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
  });

  testWidgets(
    'save feedback survives dialogs and navigation, clears on reset',
    (tester) async {
      final controller = GalleryController(
        GalleryData(
          jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
              as GalleryRecord,
        ),
      );
      addTearDown(controller.dispose);
      tester.view.physicalSize = const Size(412, 892);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      controller.hasRead = true;
      await tester.pumpWidget(GalleryApp(controller: controller));
      await tester.pumpAndSettle();
      controller.showOverlay(GalleryOverlay.save);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '通勤卡');
      await tester.tap(find.text('确认'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(surface, findsOneWidget);
      expect(find.text('已保存到卡包'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(tester.getSize(surface).width, greaterThan(300));
      await tester.tap(find.byKey(const ValueKey('nav-trips')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.page, GalleryPage.trips);
      expect(surface, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('nav-cards')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.page, GalleryPage.cards);
      expect(surface, findsOneWidget);
      controller.reset();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(surface, findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'queue preserves current feedback, deduplicates, and prioritizes errors',
    (tester) async {
      await mount(tester, reduced: true);
      await show(tester, '已保存到卡包');
      for (var i = 0; i < 3; i++) {
        GalleryFeedbackHost.show(
          pageContext,
          '已保存到卡包',
          type: GalleryFeedbackType.success,
        );
        GalleryFeedbackHost.show(pageContext, '没有更多记录');
      }
      GalleryFeedbackHost.show(
        pageContext,
        '复制失败，请重试',
        type: GalleryFeedbackType.error,
        title: '操作失败',
      );
      await tester.pump();
      expect(find.text('已保存到卡包'), findsOneWidget);
      expect(surface, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 2501));
      await tester.pump();
      expect(find.text('操作失败'), findsOneWidget);
      expect(find.byIcon(Icons.error_rounded), findsOneWidget);
      expect(find.text('没有更多记录'), findsNothing);
      await tester.pump(const Duration(milliseconds: 3001));
      await tester.pump();
      expect(find.text('没有更多记录'), findsOneWidget);
      expect(find.byIcon(Icons.info_rounded), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 2501));
      await tester.pump();
      expect(surface, findsNothing);
    },
  );

  testWidgets('visible feedback follows every palette and light/dark theme', (
    tester,
  ) async {
    var first = true;
    for (final palette in GalleryPalette.values) {
      for (final dark in [false, true]) {
        final tokens = GalleryTokens(scheme: palette.scheme(dark));
        await mount(
          tester,
          tokens: tokens,
          reduced: true,
          accessible: true,
          cleanup: first,
        );
        if (first) await show(tester, '卡片已保存');
        first = false;
        final decoration =
            tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
        expect(decoration.color, tokens.feedbackSurface);
        final text = tester.widget<Text>(find.text('卡片已保存'));
        expect(text.style!.color, tokens.text);
        expect(text.style!.fontWeight, FontWeight.w500);
        expect(
          _contrast(tokens.text, tokens.feedbackSurface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrast(tokens.muted, tokens.feedbackSurface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrast(tokens.onSuccessContainer, tokens.successContainer),
          greaterThanOrEqualTo(4.5),
        );
      }
    }
    final dynamic = GalleryTokens(
      scheme: ColorScheme.fromSeed(
        seedColor: Colors.lime,
        brightness: Brightness.dark,
      ),
      dynamic: true,
    );
    await mount(
      tester,
      tokens: dynamic,
      reduced: true,
      accessible: true,
      cleanup: false,
    );
    expect(
      (tester.widget<DecoratedBox>(surface).decoration as BoxDecoration).color,
      dynamic.feedbackSurface,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'long feedback adapts to small windows, large text, navigation and keyboard',
    (tester) async {
      const message = '卡片名称已更新，返回卡包后可查看完整的卡片名称与最近读取日期。';
      for (final docked in [false, true]) {
        await mount(
          tester,
          size: const Size(240, 540),
          scale: 2,
          docked: docked,
          reduced: true,
          cleanup: !docked,
        );
        if (!docked) await show(tester, message, title: '操作成功');
        final media = MediaQuery.of(pageContext);
        final navigation = GalleryNavigationLayout(media, docked: docked);
        expect(tester.getTopRight(surface).dy, closeTo(36, .01));
        expect(
          tester.getBottomRight(surface).dy,
          lessThanOrEqualTo(540 - navigation.toastBottom),
        );
        expect(tester.getSize(surface).width, lessThanOrEqualTo(216));
        expect(find.text(message), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await mount(
        tester,
        mainPage: false,
        size: const Size(600, 800),
        keyboard: 300,
        reduced: true,
        cleanup: false,
      );
      final subMedia = MediaQuery.of(pageContext);
      final subNavigation = GalleryNavigationLayout(subMedia, docked: false);
      expect(tester.getTopRight(surface).dy, closeTo(36, .01));
      expect(
        tester.getBottomRight(surface).dy,
        lessThanOrEqualTo(800 - 300 - 16 - subNavigation.safeBottom),
      );
      expect(tester.getSize(surface).width, lessThanOrEqualTo(560));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'feedback announces status and extends its duration for accessibility',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await mount(tester, accessible: true, reduced: true);
      await show(
        tester,
        '复制失败，请重试',
        type: GalleryFeedbackType.error,
        title: '操作失败',
      );
      expect(find.bySemanticsLabel('操作失败，复制失败，请重试'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(surface, findsOneWidget);
      await tester.pump(const Duration(seconds: 7));
      await tester.pump();
      expect(surface, findsNothing);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  for (final createdInBackground in [false, true]) {
    testWidgets('可操作反馈返回前台后仍可处理，前台超时仍关闭 background=$createdInBackground', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await mount(tester);
      var skipped = 0;
      var updates = 0;
      void ask() => GalleryFeedbackHost.readStatus(
        pageContext,
        Object(),
        '已有通勤卡',
        actionLabel: '更新',
        onAction: () => updates++,
        onClosed: () => skipped++,
      );
      if (!createdInBackground) {
        ask();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        await tester.pump(const Duration(seconds: 4));
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      if (createdInBackground) ask();
      await tester.pump(const Duration(seconds: 12));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(skipped, 0);
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.text('更新'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(updates, 1);
      expect(skipped, 0);
      ask();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      await tester.pump(const Duration(seconds: 7));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(skipped, 1);
      expect(find.text('更新'), findsNothing);
    });
  }

  testWidgets('顶部提示右滑划走，未到阈值松手回到原位，左滑不关闭', (tester) async {
    await mount(tester, reduced: true);
    await show(tester, '已保存到卡包');
    final origin = tester.getTopLeft(surface);
    await tester.drag(surface, const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(surface), origin);
    expect(find.text('已保存到卡包'), findsOneWidget);
    final gesture = await tester.startGesture(origin + const Offset(40, 12));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(tester.getTopLeft(surface).dx, greaterThan(origin.dx));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(surface).dx, closeTo(origin.dx, .5));
    await tester.drag(surface, const Offset(160, 0));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final gesture in ['按住撤回', '按住关闭', '同帧关闭', '右滑']) {
    testWidgets('读卡确认接管横幅时，之前的「$gesture」不会更新或跳过新卡', (tester) async {
      await mount(tester, reduced: true);
      var undo = 0;
      var update = 0;
      var skip = 0;
      GalleryFeedbackHost.show(
        pageContext,
        '已删除旧卡',
        actionLabel: '撤回',
        onAction: () => undo++,
      );
      await tester.pump();
      final touch = await tester.startGesture(
        tester.getCenter(switch (gesture) {
          '按住撤回' => find.text('撤回'),
          '按住关闭' || '同帧关闭' => close,
          _ => surface,
        }),
      );
      if (gesture == '右滑') await touch.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 120));
      GalleryFeedbackHost.readStatus(
        pageContext,
        Object(),
        '通勤卡已在卡包中',
        actionLabel: '更新',
        onAction: () => update++,
        onClosed: () => skip++,
      );
      if (gesture != '同帧关闭') await tester.pump();
      if (gesture == '右滑') await touch.moveBy(const Offset(150, 0));
      await touch.up();
      await tester.pumpAndSettle();
      expect((undo, update, skip), (0, 0, 0));
      await tester.tap(find.text('更新'));
      await tester.pumpAndSettle();
      expect((undo, update, skip), (0, 1, 0));
      await tester.tap(find.text('撤回'));
      await tester.pumpAndSettle();
      expect((undo, update, skip), (1, 1, 0));
    });
  }

  testWidgets('系统取消已超过阈值的右滑时，不替用户跳过待确认的读卡结果', (tester) async {
    await mount(tester, reduced: true);
    var updates = 0;
    var skips = 0;
    GalleryFeedbackHost.readStatus(
      pageContext,
      Object(),
      '通勤卡已在卡包中',
      actionLabel: '更新',
      onAction: () => updates++,
      onClosed: () => skips++,
    );
    await tester.pump();
    final origin = tester.getTopLeft(surface);
    final gesture = await tester.startGesture(origin + const Offset(40, 12));
    await gesture.moveBy(const Offset(160, 0));
    await tester.pump();
    expect(tester.getTopLeft(surface).dx, greaterThan(origin.dx + 96));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(skips, 0);
    expect(tester.getTopLeft(surface), origin);
    await tester.tap(find.text('更新'));
    await tester.pumpAndSettle();
    expect((updates, skips), (1, 0));
  });

  testWidgets('读卡中的顶部提示不能右滑划走', (tester) async {
    await mount(tester, reduced: true);
    final read = Object();
    GalleryFeedbackHost.readStatus(pageContext, read, '正在读卡', loading: true);
    await tester.pump();
    final origin = tester.getTopLeft(surface);
    await tester.drag(surface, const Offset(180, 0));
    await tester.pump();
    expect(tester.getTopLeft(surface).dx, closeTo(origin.dx, .5));
    expect(find.text('正在读卡'), findsOneWidget);
    GalleryFeedbackHost.readStatus(pageContext, read, null);
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
  });

  testWidgets('warning slides in from the top and can be dismissed', (
    tester,
  ) async {
    await mount(tester);
    GalleryFeedbackHost.show(
      pageContext,
      '请检查数据来源',
      type: GalleryFeedbackType.warning,
    );
    await tester.pump();
    final height = tester.getSize(surface).height;
    final initial = tester.getTopLeft(surface);
    expect(initial.dy, closeTo(36 - height, .01));
    await tester.pump(const Duration(milliseconds: 240));
    final resting = tester.getTopLeft(surface);
    expect(initial.dx, resting.dx);
    expect(resting.dy, 36);
    expect(find.byIcon(Icons.warning_rounded), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('gallery-feedback-dismiss')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(surface, findsNothing);
  });

  testWidgets(
    'feedback action is readable at large text, announced and invoked once',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await mount(
        tester,
        size: const Size(240, 700),
        scale: 2,
        accessible: true,
      );
      var actions = 0;
      GalleryFeedbackHost.show(
        pageContext,
        '已删除通勤卡',
        actionLabel: '撤销',
        onAction: () => actions++,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      final action = find.byKey(const ValueKey('gallery-feedback-action'));
      final node = tester.getSemantics(action).getSemanticsData();
      expect(node.label, '撤销');
      expect(node.hasAction(SemanticsAction.tap), isTrue);
      expect(tester.getSize(surface).width, lessThanOrEqualTo(216));
      await tester.pump(const Duration(seconds: 4));
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.tap(action);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(actions, 1);
      expect(surface, findsNothing);
      await tester.pump(const Duration(seconds: 10));
      expect(actions, 1);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );
}

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
}
