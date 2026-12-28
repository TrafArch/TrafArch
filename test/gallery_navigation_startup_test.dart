import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

void main() {
  final home = find.byKey(const ValueKey('nav-home'));
  final trips = find.byKey(const ValueKey('nav-trips'));

  Finder backgrounds(Finder item) => find.descendant(
    of: item,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).color != null,
    ),
  );

  Future<GalleryController> mount(
    WidgetTester tester, {
    required bool docked,
  }) async {
    final controller = GalleryController(GalleryData.live())..docked = docked;
    addTearDown(controller.dispose);
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets('悬浮底栏仅绘制共享胶囊，不为每个入口构建透明背景和尺寸动画', (tester) async {
    await mount(tester, docked: false);
    for (final page in GalleryController.visibleMainPages) {
      final item = find.byKey(ValueKey('nav-${page.name}'));
      expect(backgrounds(item), findsNothing);
      expect(
        find.descendant(of: item, matching: find.byType(AnimatedContainer)),
        findsNothing,
      );
      final icon = find.descendant(of: item, matching: find.byType(Icon));
      expect(tester.getSize(icon), const Size.square(20));
    }
    expect(find.byKey(const ValueKey('nav-capsule')), findsOneWidget);
  });

  testWidgets('振动偏好不触发底栏重建，点击仍按最新偏好反馈', (tester) async {
    final controller = await mount(tester, docked: false);
    final messenger = tester.binding.defaultBinaryMessenger;
    var haptics = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics++;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final elements = GalleryController.visibleMainPages
        .map((page) => tester.element(find.byKey(ValueKey('nav-${page.name}'))))
        .toSet();
    final previous = debugOnRebuildDirtyWidget;
    var rebuilds = 0;
    debugOnRebuildDirtyWidget = (element, builtBefore) {
      previous?.call(element, builtBefore);
      if (elements.contains(element)) rebuilds++;
    };
    try {
      for (var i = 0; i < 5; i++) {
        controller.update(
          () => controller.hapticEnabled = !controller.hapticEnabled,
        );
        await tester.pump();
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(rebuilds, 0);
    await tester.tap(trips);
    await tester.pumpAndSettle();
    expect(controller.mainPage, GalleryPage.trips);
    expect(haptics, 0);
    controller.update(() => controller.hapticEnabled = true);
    await tester.pump();
    await tester.tap(home);
    await tester.pumpAndSettle();
    expect(haptics, 1);
  });

  testWidgets('系统字体变化后重测底栏，超大字号隐藏文字时保留读屏标签', (tester) async {
    await mount(tester, docked: false);
    final original = tester.widget(home);
    await tester.binding.handleSystemMessage(<String, dynamic>{
      'type': 'fontsChange',
    });
    await tester.pump();
    expect(tester.widget(home), isNot(same(original)));
    final bar = find.byKey(const ValueKey('nav-bar'));
    final label = find.descendant(of: home, matching: find.text('首页'));
    expect(label, findsOneWidget);
    final initial = tester.getSize(bar);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(740, 1150);
    tester.platformDispatcher.textScaleFactorTestValue = 3.25;
    await tester.pumpAndSettle();
    expect(tester.getSize(bar).height, greaterThan(initial.height));
    expect(label, findsNothing);
    expect(tester.getSemantics(home).label, contains('首页'));
    tester.platformDispatcher.textScaleFactorTestValue = 1;
    await tester.pumpAndSettle();
    expect(label, findsOneWidget);
  });

  testWidgets('下沉底栏背景与文字使用相同的选中过渡进度，反向时保持连续', (tester) async {
    final controller = await mount(tester, docked: true);
    final t = Theme.of(tester.element(home)).extension<GalleryTokens>()!;
    double check(Finder item) {
      final background = backgrounds(item);
      final decoration =
          tester.widget<DecoratedBox>(background).decoration as BoxDecoration;
      final alpha = decoration.color!.a;
      final icon = tester.widget<Icon>(
        find.descendant(of: item, matching: find.byType(Icon)),
      );
      final text = tester.widget<Text>(
        find.descendant(of: item, matching: find.byType(Text)),
      );
      expect(tester.getSize(background), const Size(56, 28));
      expect(icon.color, Color.lerp(t.muted, t.onTone, alpha));
      expect(text.style!.color, icon.color);
      return alpha;
    }

    expect(check(home), 1);
    expect(check(trips), 0);
    controller.navigate(GalleryPage.trips);
    await tester.pump();
    await tester.pump(GalleryMotion.capsule ~/ 2);
    final mid = check(trips);
    expect(mid, inExclusiveRange(0, 1));
    expect(check(home), closeTo(1 - mid, .0001));
    controller.navigate(GalleryPage.home);
    await tester.pump();
    expect(check(trips), closeTo(mid, .0001));
    await tester.pumpAndSettle();
    expect(check(home), 1);
    expect(check(trips), 0);
  });
}
