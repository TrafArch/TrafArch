import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_fixture.dart';

void main() {
  late GalleryData data;
  setUpAll(() {
    data = GalleryData(gallerySample());
  });

  testWidgets('navigation and saving work by touch without a fallback UI', (
    tester,
  ) async {
    tester.useGallerySize(const Size(412, 892), dimensionsOnly: true);
    final c = GalleryController(data);
    addTearDown(c.dispose);
    await tester.mountAndSettle(GalleryApp(controller: c));
    await tester.tap(find.text('开始读取'));
    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text('保存卡片'));
    expect(find.text('卡片名称'), findsNothing);
    expect(find.textContaining('卡号尾号'), findsNothing);
    final form = find.byType(TextField).ancestor(find.byType(Material)).first;
    expect(tester.getSize(form).height, lessThan(250));
    await tester.enterText(find.byType(TextField), '我的通勤卡');
    await tester.tapAndSettle(find.text('确认'));
    expect(c.current.saved, isTrue);
    expect(c.current.name, '我的通勤卡');
    await tester.tapAndSettle(find.byValueKey('nav-cards'));
    await tester.tapAndSettle(find.text('我的通勤卡'));
    expect(find.text('卡片详情'), findsOneWidget);
    await tester.tapAndSettle(find.text('消费统计'));
    expect(find.text('消费趋势'), findsOneWidget);
    // The save banner survives navigation and can still cover the back button.
    final dismiss = find.byValueKey('gallery-feedback-dismiss');
    if (dismiss.evaluate().isNotEmpty) {
      await tester.tapAndSettle(dismiss);
    }
    await tester.tapAndSettle(find.byTooltip('返回'));
    expect(c.page, GalleryPage.cards);
    expect(find.text('卡片详情'), findsNothing);
    c.navigate(GalleryPage.settings);
    await tester.pumpAndSettle();
    expect(find.textContaining('备用界面', skipOffstage: false), findsNothing);
  });

  testWidgets('source and mode use working dropdown menus', (tester) async {
    tester.useGallerySize(const Size(412, 892), dimensionsOnly: true);
    final c = GalleryController(data);
    addTearDown(c.dispose);
    c.applyScene(data.scenes.firstWhere((s) => s.id == 'main-trips'));
    await tester.mountAndSettle(GalleryApp(controller: c));
    await tester.tapAndSettle(find.text('全部来源'));
    final menu = find.byValueKey('gallery-dropdown');
    expect(
      (tester.widget<Material>(menu).shape! as RoundedRectangleBorder).side,
      BorderSide.none,
    );
    expect(menu.descendant(find.byType(Divider)), findsNWidgets(3));
    expect(find.byType(CheckedPopupMenuItem<String>), findsNothing);
    expect(menu.descendant(find.byType(TextButton)), findsNWidgets(4));
    final selectedText = menu.descendant(find.text('全部来源'));
    final check = menu.descendant(find.byIcon(Icons.check_rounded));
    expect(
      tester.getRect(selectedText).left - tester.getRect(menu).left,
      lessThan(24),
    );
    expect(
      tester.getRect(check).left,
      greaterThan(tester.getRect(selectedText).right),
    );
    await tester.tapAndSettle(find.byValueKey('menu-option-0x1E 过程'));
    expect(c.source, '0x1E 过程');
    await tester.tapAndSettle(find.text('全部方式'));
    await tester.tapAndSettle(find.byValueKey('menu-option-公共汽电车'));
    expect(c.mode, '公共汽电车');
    expect(find.text('当前筛选下没有记录'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'capsule moves while selected pages slide directly to the destination',
    (tester) async {
      tester.useGallerySize(const Size(360, 892), dimensionsOnly: true);
      final c = GalleryController(data);
      addTearDown(c.dispose);
      await tester.mountAndSettle(GalleryApp(controller: c));
      final capsule = find.byValueKey('nav-capsule');
      final initialRect = tester.getRect(capsule);
      final originalElement = tester.element(capsule);
      final home = find.byValueKey('nav-home');
      expect(initialRect.height, closeTo(54, .1));
      expect(
        initialRect.contains(
          tester.getCenter(home.descendant(find.byIcon(Icons.home_outlined))),
        ),
        isTrue,
      );
      expect(
        initialRect.contains(
          tester.getCenter(home.descendant(find.text('首页'))),
        ),
        isTrue,
      );

      await tester.tapAndPump(find.byValueKey('nav-cards'));
      final headerY = tester.getTopLeft(find.text('卡包').first).dy;
      expect(find.byValueKey(GalleryPage.home), findsOneWidget);
      final incoming = find
          .byValueKey(GalleryPage.cards)
          .descendant(find.byType(CustomScrollView));
      expect(tester.getTopLeft(incoming).dx, greaterThan(0));
      final fade = incoming.ancestor(
        find.byWidgetPredicate(
          (widget) =>
              widget is Opacity &&
              widget.key == const ValueKey(GalleryPage.cards),
        ),
      );
      expect(tester.widget<Opacity>(fade).opacity, 0);
      expect(find.byValueKey(GalleryPage.trips), findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      final midway = tester.getRect(capsule);
      final target = tester.getCenter(find.byValueKey('nav-cards')).dx;
      expect(midway.center.dx, greaterThan(initialRect.center.dx));
      expect(midway.center.dx, lessThan(target));
      expect(tester.element(capsule), same(originalElement));
      expect(tester.getTopLeft(find.text('卡包').first).dy, headerY);
      expect(tester.getTopLeft(incoming).dx, greaterThan(0));
      expect(tester.widget<Opacity>(fade).opacity, inExclusiveRange(0, 1));

      // A new tap redirects the existing moving capsule without replacing it.
      await tester.tapAndPump(find.byValueKey('nav-trips'));
      expect(tester.getRect(capsule).left, closeTo(midway.left, .1));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(capsule).center.dx,
        closeTo(tester.getCenter(find.byValueKey('nav-trips')).dx, .1),
      );
      expect(find.byValueKey(GalleryPage.trips), findsOneWidget);
      c.update(() => c.docked = true);
      await tester.pumpAndSettle();
      expect(capsule, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'bottom bar paints one shadow-free glyph layer through touch transitions',
    (tester) async {
      final c = GalleryController(data);
      addTearDown(c.dispose);
      await tester.mountAndSettle(GalleryApp(controller: c));
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        for (final docked in [false, true]) {
          c.update(() {
            c.themeMode = mode;
            c.docked = docked;
          });
          await tester.pumpAndSettle();
          final nav = find.byValueKey('nav-expert');
          final gesture = await tester.startGesture(tester.getCenter(nav));
          await tester.pump(const Duration(milliseconds: 45));
          await gesture.up();
          for (var frame = 0; frame < 5; frame++) {
            await tester.pump(const Duration(milliseconds: 45));
            final text = tester.widget<Text>(nav.descendant(find.text('专家')));
            final icon = tester.widget<Icon>(
              nav.descendant(find.byIcon(Icons.science_outlined)),
            );
            expect(text.style!.inherit, isFalse);
            expect(text.style!.shadows, isEmpty);
            expect(text.style!.fontWeight, FontWeight.w600);
            expect(icon.shadows, isEmpty);
            expect(icon.color, text.style!.color);
            expect(nav.descendant(find.byType(Material)), findsNothing);
          }
          await tester.pumpAndSettle();
          await tester.tapAndSettle(find.byValueKey('nav-home'));
        }
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('expert raw tab keeps horizontal offset and list identity', (
    tester,
  ) async {
    tester.useGallerySize(const Size(360, 892), dimensionsOnly: true);
    final c = GalleryController(data);
    c.update(() => c.hasRead = true);
    c.navigate(GalleryPage.expert);
    addTearDown(c.dispose);
    await tester.mountAndSettle(GalleryApp(controller: c));
    final vertical = find.byStorageKey('gallery-${c.generation}-expert');
    final listElement = tester.element(vertical);
    final horizontal = find.byStorageKey('gallery-${c.generation}-expert-tabs');
    await tester.dragAndSettle(horizontal, const Offset(-300, 0));
    final scroll = tester.state<ScrollableState>(
      horizontal.descendant(find.byType(Scrollable)),
    );
    final offset = scroll.position.pixels;
    expect(offset, greaterThan(0));
    final raw = find.text('APDU / Raw Data');
    final before = tester.getRect(raw);
    await tester.tapAndPump(raw);
    expect(c.expertTab, 3);
    expect(tester.element(vertical), same(listElement));
    expect(scroll.position.pixels, closeTo(offset, .1));
    expect(tester.getRect(raw), before);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(raw), before);
    expect(find.textContaining('C-APDU'), findsWidgets);
    // Other updates and leaving the page must preserve the tab strip offset.
    c.update(() => c.includeOverdraft = true);
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, closeTo(offset, .1));
    c.navigate(GalleryPage.cards);
    await tester.pumpAndSettle();
    c.navigate(GalleryPage.expert);
    await tester.pumpAndSettle();
    final restored = tester.state<ScrollableState>(
      horizontal.descendant(find.byType(Scrollable)),
    );
    expect(restored.position.pixels, closeTo(offset, .1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('card actions stay anchored and edit only the chosen card', (
    tester,
  ) async {
    tester.useGallerySize(const Size(360, 892), dimensionsOnly: true);
    final c = GalleryController(data)..navigate(GalleryPage.cards);
    addTearDown(c.dispose);
    await tester.mountAndSettle(GalleryApp(controller: c));
    await tester.tapAndSettle(find.byValueKey('wallet-card-shenzhen'));
    final trigger = find.byTooltip('深圳通 管理');
    final anchor = tester.getRect(trigger);
    await tester.tapAndSettle(trigger);
    final menu = find.byValueKey('gallery-dropdown');
    final rect = tester.getRect(menu);
    expect(rect.top, closeTo(anchor.bottom + 6, 1));
    expect(rect.right, closeTo(anchor.right, 1));
    expect(c.page, GalleryPage.detail);
    expect(find.text('卡片管理'), findsNothing);
    expect(menu.descendant(find.byType(TextButton)), findsNWidgets(3));
    await tester.tapAndSettle(find.text('重命名'));
    await tester.enterText(find.byType(TextField), '通勤深圳通');
    await tester.tapAndSettle(find.text('确认'));
    expect(c.cards.firstWhere((card) => card.id == 'shenzhen').name, '通勤深圳通');
    expect(c.current.name, '上海公共交通卡');
    // The accepted top-right feedback temporarily covers the fixed actions.
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.byTooltip('通勤深圳通 管理'));
    await tester.tapAndSettle(find.text('更改卡面'));
    await tester.tapAndSettle(find.text('海蓝'));
    expect(c.selectedCard.face, 'blue');
    c.back();
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.byTooltip('通勤深圳通 管理'));
    await tester.tapAndSettle(find.text('删除本卡'));
    expect(c.selectedCard.saved, isTrue);
    await tester.tapAndSettle(find.text('取消'));
    expect(c.selectedCard.saved, isTrue);
    await tester.tapAndSettle(find.byTooltip('通勤深圳通 管理'));
    await tester.tapAndSettle(find.text('删除本卡'));
    expect(c.selectedCard.saved, isTrue);
    await tester.tapAndPump(find.text('删除卡片'), advanceMs: 400);
    expect(c.savedCards.map((card) => card.id), isNot(contains('shenzhen')));
    expect(find.text('撤回'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'scene dropdowns fit short screens and dismiss without activating the page',
    (tester) async {
      tester.view.physicalSize = const Size(320, 420);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final c = GalleryController(data);
      addTearDown(c.dispose);
      await tester.mountAndSettle(GalleryApp(controller: c));
      for (final scene in ['card-menu', 'trips-filter']) {
        c.applyScene(data.scenes.firstWhere((s) => s.id == scene));
        await tester.pumpAndSettle();
        final rect = tester.rectByValueKey('gallery-dropdown');
        expect(rect.left, greaterThanOrEqualTo(12));
        expect(rect.right, lessThanOrEqualTo(308));
        expect(rect.top, greaterThanOrEqualTo(8));
        expect(rect.bottom, lessThanOrEqualTo(412));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(c.overlay, isNull);
        expect(c.isMainPage, isTrue);
        expect(tester.takeException(), isNull);
      }
      c.showOverlay(GalleryOverlay.source);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(310, 410));
      await tester.pumpAndSettle();
      expect(c.overlay, isNull);
      expect(c.page, GalleryPage.trips);
      c.showOverlay(GalleryOverlay.mode);
      await tester.pumpAndSettle();
      await tester.popAndSettle();
      expect(c.overlay, isNull);
      expect(c.page, GalleryPage.trips);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'pressed controls stay flat and reduced motion switches immediately',
    (tester) async {
      tester.disableGalleryAnimations();
      final c = GalleryController(data);
      addTearDown(c.dispose);
      await tester.mountAndSettle(GalleryApp(controller: c));
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        c.update(() => c.themeMode = mode);
        await tester.pumpAndSettle();
        final control = find.widgetWithText(TextButton, '开始读取');
        final theme = Theme.of(tester.element(control));
        for (final style in [
          theme.textButtonTheme.style,
          theme.filledButtonTheme.style,
          theme.iconButtonTheme.style,
        ]) {
          expect(
            style!.overlayColor!.resolve({WidgetState.pressed}),
            Colors.transparent,
          );
          expect(style.elevation!.resolve({WidgetState.pressed}), 0);
        }
        final gesture = await tester.startGesture(tester.getCenter(control));
        await tester.pump(const Duration(milliseconds: 100));
        final surfaces = tester.widgetList<Material>(
          control.descendant(find.byType(Material)),
        );
        expect(surfaces.every((surface) => surface.elevation == 0), isTrue);
        await gesture.cancel();
      }
      await tester.tapAndPump(find.byValueKey('nav-trips'));
      await tester.pump();
      expect(find.byValueKey(GalleryPage.home), findsNothing);
      expect(find.byValueKey(GalleryPage.trips), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final sample in [
    ('shanghai', '¥12.00', '周一，¥8.00'),
    ('suica', 'JP￥337', '周一，JP￥337'),
    ('octopus', 'HK\$10.60', '周一，HK\$10.60'),
  ]) {
    testWidgets('weekly totals and chart semantics use ${sample.$1} currency', (
      tester,
    ) async {
      tester.useGallerySize(const Size(360, 892), dimensionsOnly: true);
      final fixture = GalleryData(
        jsonDecode(jsonEncode(data.json)) as GalleryRecord,
      );
      // Dates exist only in this test; the frozen undated fixtures stay intact.
      for (final id in ['suica', 'octopus']) {
        for (final row in fixture.ledger(id)) {
          row['isoDate'] = '2026-10-26';
        }
      }
      final c = GalleryController(fixture);
      addTearDown(c.dispose);
      c.openCard(c.cards.firstWhere((card) => card.id == sample.$1));
      c.update(() => c.detailTab = 1);
      await tester.mountAndSettle(GalleryApp(controller: c));
      await tester.tapAndSettle(find.byValueKey('spending-period-week'));
      expect(find.text(sample.$2), findsWidgets);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              (widget.properties.label?.contains(sample.$3) ?? false),
        ),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('分类开销'),
        250,
        scrollable: find
            .byWidgetPredicate(
              (widget) =>
                  widget is Scrollable &&
                  widget.axisDirection == AxisDirection.down,
            )
            .last,
      );
      await tester.pumpAndSettle();
      expect(find.text(sample.$2), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'large text, long fields and both bottom bars fit narrow screens',
    (tester) async {
      tester.view.physicalSize = const Size(360, 892);
      tester.view.devicePixelRatio = 1;
      tester.useGalleryTextScale(1.5);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = GalleryController(data);
      addTearDown(c.dispose);
      await tester.pumpWidget(GalleryApp(controller: c));
      await tester.pump();
      for (final page in [
        GalleryPage.home,
        GalleryPage.trips,
        GalleryPage.cards,
        GalleryPage.detail,
        GalleryPage.settings,
        GalleryPage.expert,
        GalleryPage.feedback,
        GalleryPage.acknowledgements,
        GalleryPage.qr,
      ]) {
        for (final dock in [false, true]) {
          c.applyScene(data.scenes.firstWhere((s) => s.id == 'home-long'));
          c.navigate(page);
          c.update(() => c.docked = dock);
          await tester.pumpFromStart(400);
          expect(
            tester.takeException(),
            isNull,
            reason: '$page dock=$dock large text',
          );
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
