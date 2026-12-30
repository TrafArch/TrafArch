import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_fixture.dart';

/// 半模态沉浸式覆盖：表面必须延伸到屏幕物理底边（含系统导航栏手势区），
/// 而可交互内容继续避让 bottom inset。所有用例锁定 412×892 逻辑像素。
const _screen = Size(412, 892);
const _pickChannel = MethodChannel('transit_card_analyzer/qr_image');

void main() {
  late GalleryController c;
  late GalleryPreferences preferences;

  setUp(() {
    c = sampleGalleryController()..monet = false;
    preferences = GalleryPreferences();
  });

  tearDown(() {
    c.dispose();
    preferences.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pickChannel, null);
  });

  Future<void> mount(
    WidgetTester tester,
    double bottom, {
    GalleryPage page = GalleryPage.cards,
    double? paddingBottom,
    double top = 0,
    double keyboard = 0,
    double gestureBottom = 0,
  }) async {
    tester.view.physicalSize = _screen;
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = FakeViewPadding(top: top, bottom: bottom);
    tester.view.padding = FakeViewPadding(
      top: top,
      bottom: paddingBottom ?? bottom,
    );
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    tester.view.systemGestureInsets = FakeViewPadding(bottom: gestureBottom);
    addTearDown(tester.view.reset);
    c.hasRead = true;
    c.navigate(page);
    await tester.mountAndSettle(
      GalleryApp(controller: c, preferences: preferences),
    );
  }

  void expectFullViewport(WidgetTester tester, Finder body, double inset) {
    expect(tester.getRect(body).bottom, _screen.height);
    final scroll = tester.widget<SingleChildScrollView>(body);
    expect(
      (scroll.padding! as EdgeInsets).bottom,
      greaterThanOrEqualTo(inset + 20),
    );
  }

  Rect buttonRect(WidgetTester tester, String label) =>
      tester.getRect(find.text(label).ancestor(find.byType(TextButton)).first);

  void expectSafeButton(WidgetTester tester, String label, double inset) {
    expect(
      buttonRect(tester, label).bottom,
      lessThanOrEqualTo(_screen.height - inset),
    );
  }

  for (final inset in [24.0, 48.0]) {
    testWidgets('更换卡面半模态表面覆盖导航区，底部按钮留在手势区外（$inset）', (tester) async {
      await mount(tester, inset);
      c.showOverlay(GalleryOverlay.face, card: c.current);
      await tester.pumpAndSettle();

      final surface = find.byValueKey('gallery-face-surface');
      expect(surface, findsOneWidget);
      expect(tester.getRect(surface).bottom, _screen.height);

      // 导航栏区域填充的就是表面色，小黑条不再露出别的底色。
      expect(tester.widget<Material>(surface).color!.a, 1);
      expect(
        SystemChrome.latestStyle!.systemNavigationBarColor,
        Colors.transparent,
      );

      // 视口铺到底，只有内容末尾留出手势区。
      final body = surface.descendant(find.byType(SingleChildScrollView));
      expectFullViewport(tester, body, inset);

      await tester.ensureVisibleAndSettle(find.text('从相册选择图片'));
      expectSafeButton(tester, '从相册选择图片', inset);

      await tester.ensureVisibleAndSettle(find.text('完成'));
      expectSafeButton(tester, '完成', inset);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('裁切器在 padding 为 0 时「完成」仍按 viewPadding 避开手势区', (tester) async {
    const inset = 48.0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pickChannel, (call) async {
          expect(call.method, 'pickImage');
          return File('assets/icon/app_icon.png').absolute.path;
        });

    await mount(tester, inset, paddingBottom: 0);
    c.showOverlay(GalleryOverlay.face, card: c.current);
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      await tester.tap(find.text('从相册选择图片'));
      await tester.waitForGalleryPicker();
    });
    await tester.pumpAndSettle();

    expect(find.text('调整图片'), findsOneWidget);
    final surface = find.byValueKey('gallery-face-surface');
    expect(tester.getRect(surface).bottom, _screen.height);
    expectSafeButton(tester, '完成', inset);
    expect(tester.takeException(), isNull);
  });

  testWidgets('裁切器表面同样覆盖导航区，「完成」留在手势区外', (tester) async {
    const inset = 24.0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pickChannel, (call) async {
          expect(call.method, 'pickImage');
          return File('assets/icon/app_icon.png').absolute.path;
        });

    await mount(tester, inset);
    c.showOverlay(GalleryOverlay.face, card: c.current);
    await tester.pumpAndSettle();

    // 图片读取与解码必须在 fake async 之外完成。
    await tester.runAsync(() async {
      await tester.tap(find.text('从相册选择图片'));
      await tester.waitForGalleryPicker();
    });
    await tester.pumpAndSettle();

    expect(find.text('调整图片'), findsOneWidget);
    final surface = find.byValueKey('gallery-face-surface');
    expect(tester.getRect(surface).bottom, _screen.height);
    expectSafeButton(tester, '完成', inset);
    // 裁切交互保持不变。
    expect(find.byValueKey('face-crop-region-detail'), findsOneWidget);
    expect(find.byValueKey('face-crop-region-list'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final inset in [24.0, 48.0]) {
    testWidgets('贡献者半模态表面覆盖导航区，末位条目可完整读出（$inset）', (tester) async {
      await mount(tester, inset, page: GalleryPage.settings);
      await tester.scrollGalleryTo(find.text('贡献者'), 300);
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.text('贡献者'));
      expect(c.overlay, GalleryOverlay.contributors);

      final sheet = find.byValueKey('gallery-sheet');
      final material = sheet.descendant(find.byType(Material)).first;
      expect(tester.getRect(material).bottom, _screen.height);

      final list = tester.widget<ListView>(
        sheet.descendant(find.byType(ListView)),
      );
      expect((list.padding! as EdgeInsets).bottom, greaterThanOrEqualTo(inset));

      final scrollable = sheet.descendant(find.byType(Scrollable));
      for (var i = 0; i < 6; i++) {
        await tester.dragAndSettle(scrollable.first, const Offset(0, -400));
      }
      final last = find.text('全能开发者，2.0界面设计顾问');
      expect(last, findsOneWidget);
      expect(
        tester.getRect(last).bottom,
        lessThanOrEqualTo(_screen.height - inset),
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final inset in [24.0, 48.0]) {
    testWidgets('居中确认弹窗保持原有留白，操作按钮避开手势区（$inset）', (tester) async {
      await mount(tester, inset);
      c.showOverlay(GalleryOverlay.delete, card: c.current);
      await tester.pumpAndSettle();

      final surface = find.byValueKey('gallery-modal-surface');
      expect(surface, findsOneWidget);
      final rect = tester.getRect(surface);
      // 非半模态不改行为：不延伸进导航区，仍整体留在安全区内。
      expect(rect.bottom, lessThan(_screen.height));
      expect(rect.bottom, lessThanOrEqualTo(_screen.height - inset));
      expectSafeButton(tester, '删除卡片', inset);
      expect(tester.takeException(), isNull);
    });
  }

  for (final inset in [24.0, 48.0]) {
    testWidgets('更换卡面在 padding 为 0 时仍按 viewPadding 避开手势区（$inset）', (
      tester,
    ) async {
      await mount(tester, inset, paddingBottom: 0);
      c.showOverlay(GalleryOverlay.face, card: c.current);
      await tester.pumpAndSettle();

      final surface = find.byValueKey('gallery-face-surface');
      expect(tester.getRect(surface).bottom, _screen.height);
      final body = surface.descendant(find.byType(SingleChildScrollView));
      expectFullViewport(tester, body, inset);
      await tester.ensureVisibleAndSettle(find.text('完成'));
      expectSafeButton(tester, '完成', inset);
      expect(tester.takeException(), isNull);
    });

    testWidgets('行程半模态在 padding 为 0 时仍按 viewPadding 避开手势区（$inset）', (
      tester,
    ) async {
      await mount(tester, inset, paddingBottom: 0, page: GalleryPage.trips);
      await tester.tapAndSettle(find.text('陆家嘴'));
      expect(c.overlay, GalleryOverlay.trip);

      final surface = find.byValueKey('gallery-modal-surface');
      expect(tester.getRect(surface).bottom, _screen.height);
      final body = surface.descendant(find.byType(SingleChildScrollView));
      expectFullViewport(tester, body, inset);
      expect(tester.takeException(), isNull);
    });

    testWidgets('贡献者半模态在 padding 为 0 时末位条目仍避开手势区（$inset）', (tester) async {
      await mount(tester, inset, paddingBottom: 0, page: GalleryPage.settings);
      await tester.scrollGalleryTo(find.text('贡献者'), 300);
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.text('贡献者'));

      final sheet = find.byValueKey('gallery-sheet');
      final list = tester.widget<ListView>(
        sheet.descendant(find.byType(ListView)),
      );
      expect(
        (list.padding! as EdgeInsets).bottom,
        greaterThanOrEqualTo(24 + inset),
      );

      final scrollable = sheet.descendant(find.byType(Scrollable));
      for (var i = 0; i < 6; i++) {
        await tester.dragAndSettle(scrollable.first, const Offset(0, -400));
      }
      final last = find.text('全能开发者，2.0界面设计顾问');
      expect(
        tester.getRect(last).bottom,
        lessThanOrEqualTo(_screen.height - inset),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('键盘盖住导航区时半模态不再重复计入底部安全区', (tester) async {
    const inset = 48.0;
    const keyboard = 300.0;
    await mount(tester, inset, paddingBottom: 0, keyboard: keyboard);
    c.showOverlay(GalleryOverlay.face, card: c.current);
    await tester.pumpAndSettle();
    await tester.ensureVisibleAndSettle(find.text('完成'));

    final button = buttonRect(tester, '完成');
    expect(button.bottom, lessThanOrEqualTo(_screen.height - keyboard));
    expect(button.bottom, greaterThan(_screen.height - keyboard - 40));
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统手势区高于导航栏时半模态按更大的底部 inset 避让', (tester) async {
    const inset = 24.0;
    const gesture = 40.0;
    await mount(tester, inset, gestureBottom: gesture);
    c.showOverlay(GalleryOverlay.face, card: c.current);
    await tester.pumpAndSettle();
    final body = find
        .byValueKey('gallery-face-surface')
        .descendant(find.byType(SingleChildScrollView));
    expectFullViewport(tester, body, gesture);
    await tester.ensureVisibleAndSettle(find.text('完成'));
    expectSafeButton(tester, '完成', gesture);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Flutter 未报告底部 inset 时仍采用系统回报的手势区高度', (tester) async {
    const reported = 48.0;
    const channel = MethodChannel('transit_card_analyzer/window_insets');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'bottomInset');
          return reported;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await mount(tester, 0);
    c.showOverlay(GalleryOverlay.face, card: c.current);
    await tester.pumpAndSettle();
    final body = find
        .byValueKey('gallery-face-surface')
        .descendant(find.byType(SingleChildScrollView));
    expectFullViewport(tester, body, reported);
    await tester.ensureVisibleAndSettle(find.text('完成'));
    expectSafeButton(tester, '完成', reported);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置子页列表在 padding 为 0 时仍按 viewPadding 留出底部安全区', (tester) async {
    const inset = 48.0;
    await mount(tester, inset, paddingBottom: 0, page: GalleryPage.settings);
    final list = tester.widget<ListView>(
      find.byStorageKey('gallery-${c.generation}-settings-inspect'),
    );
    expect(
      (list.padding! as EdgeInsets).bottom,
      greaterThanOrEqualTo(30 + inset),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('卡片详情吸顶背景铺到顶，展开和折叠时返回按钮都避开状态栏', (tester) async {
    await mount(tester, 40, top: 48);
    c.openCard(c.savedCards.first);
    await tester.pumpAndSettle();
    final header = find.byValueKey('detail-pinned-header');
    final back = header.descendant(find.byTooltip('返回'));
    final initial = tester.getRect(header);
    expect(initial.top, 0);
    expect(tester.getRect(back).top, greaterThanOrEqualTo(48));
    await tester.dragAndSettle(header, const Offset(0, -420));
    expect(tester.getRect(header).top, 0);
    expect(tester.getRect(header).height, lessThan(initial.height));
    expect(tester.getRect(back).top, greaterThanOrEqualTo(48));
  });

  testWidgets('设置列表经过状态栏，首屏标题仍安全', (tester) async {
    await mount(tester, 40, top: 48, page: GalleryPage.settings);
    final list = find.byStorageKey('gallery-${c.generation}-settings-inspect');
    expect(tester.getRect(list).top, 0);
    expect(tester.getRect(find.text('设置').first).top, greaterThanOrEqualTo(48));
    final item = find.text('余额与透支额度');
    final scroll = tester.state<ScrollableState>(
      list.descendant(find.byType(Scrollable)).first,
    );
    scroll.position.jumpTo(tester.getRect(item).top - 12);
    await tester.pumpAndSettle();
    expect(tester.getRect(item).top, closeTo(12, .1));
    expect(tester.getRect(item).top, lessThan(48));
  });

  testWidgets('长行程详情滚动经过手势区，末行最终停在手势区上方', (tester) async {
    await mount(tester, 48, top: 36, page: GalleryPage.trips);
    c.showOverlay(
      GalleryOverlay.trip,
      trip: {
        ...c.trips.first,
        'terminalNumbers': <(String, String?, String)>[
          for (var i = 0; i < 30; i++)
            ('0x18', null, i.toString().padLeft(12, '0')),
        ],
      },
    );
    await tester.pumpAndSettle();
    final body = find.byStorageKey('trip-detail-scroll');
    expectFullViewport(tester, body, 48);
    final pos = tester
        .state<ScrollableState>(body.descendant(find.byType(Scrollable)).first)
        .position;
    expect(pos.maxScrollExtent, greaterThan(80));
    final last = find.text('000000000029', findRichText: true).first;
    pos.jumpTo(pos.maxScrollExtent);
    await tester.pumpAndSettle();
    final end = tester.getRect(last).bottom;
    expect(end, lessThanOrEqualTo(_screen.height - 48));
    pos.jumpTo(pos.maxScrollExtent - (_screen.height - 6 - end));
    await tester.pumpAndSettle();
    expect(tester.getRect(last).bottom, closeTo(_screen.height - 6, .1));
  });

  for (final type in [GalleryOverlay.export, GalleryOverlay.importPreview]) {
    testWidgets('$type 预览铺底，滚到末尾关闭按钮避让手势条', (tester) async {
      await mount(tester, 48);
      c.exportText = '预览内容\n' * 80;
      c.showOverlay(type);
      await tester.pumpAndSettle();
      final body = find
          .byValueKey('gallery-modal-surface')
          .descendant(find.byType(SingleChildScrollView))
          .first;
      expectFullViewport(tester, body, 48);
      final pos = tester
          .state<ScrollableState>(
            body.descendant(find.byType(Scrollable)).first,
          )
          .position;
      pos.jumpTo(pos.maxScrollExtent);
      await tester.pumpAndSettle();
      expectSafeButton(tester, '关闭预览', 48);
    });
  }

  testWidgets('行程半模态在 48px 底部安全区下覆盖透明导航栏', (tester) async {
    const inset = 48.0;
    await mount(tester, inset, page: GalleryPage.trips);
    await tester.tapAndSettle(find.text('陆家嘴'));
    expect(c.overlay, GalleryOverlay.trip);

    final surface = find.byValueKey('gallery-modal-surface');
    expect(tester.getRect(surface).bottom, _screen.height);
    final body = surface.descendant(find.byType(SingleChildScrollView));
    expectFullViewport(tester, body, inset);
    expect(tester.widget<Material>(surface).color!.a, 1);
    expect(
      SystemChrome.latestStyle!.systemNavigationBarColor,
      Colors.transparent,
    );
    expect(tester.takeException(), isNull);
  });
}
