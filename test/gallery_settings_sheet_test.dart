import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_info.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_back_gesture.dart';
import 'support/gallery_fixture.dart';
import 'support/gallery_scroll.dart';

void main() {
  late GalleryController c;
  late GalleryPreferences preferences;

  setUp(() {
    LicenseRegistry.reset();
    c = sampleGalleryController()..monet = false;
    preferences = GalleryPreferences();
  });

  tearDown(() {
    c.dispose();
    preferences.dispose();
    LicenseRegistry.reset();
  });

  Future<void> mount(WidgetTester tester, {List<String>? links}) async {
    tester.useGallerySize(const Size(412, 892));
    c.navigate(GalleryPage.settings);
    await tester.mountAndSettle(
      GalleryApp(
        controller: c,
        preferences: preferences,
        openWebLink: links == null
            ? null
            : (url) async => links.add(url.toString()),
      ),
    );
  }

  Future<void> openSettingsRow(WidgetTester tester, String label) async {
    await tester.scrollGalleryTo(find.text(label), 300);
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text(label));
  }

  test('版权署名使用途光软件，结束年份从 2027 起更新', () {
    expect(AppInfo.copyrightForYear(2026), '© 2026-2027 途光软件');
    expect(AppInfo.copyrightForYear(2027), '© 2026-2027 途光软件');
    expect(AppInfo.copyrightForYear(2028), '© 2026-2028 途光软件');
  });

  testWidgets('settings keeps the 2.3 information architecture inline', (
    tester,
  ) async {
    final links = <String>[];
    await mount(tester, links: links);
    expect(c.readAnytime, isFalse);
    expect(find.text('随时读取'), findsNothing);
    expect(c.autoSaveEnabled, isFalse);
    expect(find.text('开启后各页面新卡自动入包，旧卡行程始终按已有记录策略处理'), findsOneWidget);
    expect(find.text('样例管理'), findsNothing);
    expect(find.text('内置场景'), findsNothing);
    expect(find.text('恢复初始样例'), findsNothing);
    Future<void> reveal(String label) async {
      await tester.scrollGalleryTo(find.text(label), 200);
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget, reason: label);
    }

    for (final item in [
      '读卡与数据',
      '自动保存',
      '余额与透支额度',
      '知识库',
      '数据与备份',
      '导出卡片记录',
      '导入卡片记录',
      '界面与外观',
      '外观主题',
      '莫奈取色',
      '震动',
      '预测性返回手势',
      '底栏样式',
      '日志',
      '启用运行日志',
      '帮助与支持',
      '问题反馈',
    ]) {
      await reveal(item);
    }
    // About data is inline: logo, name, version and build number.
    await reveal('版本 ${AppInfo.version} (${AppInfo.displayBuildNumber})');
    expect(find.text(AppInfo.appName), findsWidgets);
    for (final item in ['关于 TrafArch', '致谢', '开放源代码许可', '隐私政策', '贡献者']) {
      await reveal(item);
    }
    final copyright = AppInfo.copyrightForYear(DateTime.now().year);
    await reveal(copyright);
    const filingLabel = 'ICP备案号：闽ICP备2026045944号-2A';
    await reveal(filingLabel);
    final filing = find.text(filingLabel);
    expect(
      tester.getTopLeft(filing).dy,
      greaterThan(tester.getBottomLeft(find.text(copyright)).dy),
    );
    await tester.tapAndSettle(filing);
    expect(links, ['https://beian.miit.gov.cn/']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('分别切换上海和八达通的额度显示，返回保留所选状态', (tester) async {
    await mount(tester);
    expect(find.text('上海交通卡可透支余额'), findsNothing);
    await openSettingsRow(tester, '余额与透支额度');
    final shanghai = find.widgetWithText(SwitchListTile, '上海交通卡可透支余额');
    final octopus = find.widgetWithText(SwitchListTile, '八达通可透支余额');
    await tester.tapAndSettle(octopus);
    expect(tester.widget<SwitchListTile>(shanghai).value, isFalse);
    expect(tester.widget<SwitchListTile>(octopus).value, isTrue);
    await tester.popAndSettle();
    await openSettingsRow(tester, '余额与透支额度');
    expect(tester.widget<SwitchListTile>(octopus).value, isTrue);
    await tester.tapAndSettle(shanghai);
    expect(tester.widget<SwitchListTile>(octopus).value, isTrue);
  });

  testWidgets('天府通两种卡各自选择余额，沿用年份菜单的锚点、选中标记与分隔线', (tester) async {
    await mount(tester);
    await openSettingsRow(tester, '余额与透支额度');
    expect(find.text('天府通交通联合卡'), findsOneWidget);
    expect(find.text('天府通单标卡'), findsOneWidget);
    final tu = find.byValueKey('tft-tunion-balance-selector');
    final single = find.byValueKey('tft-standalone-balance-selector');
    final menu = find.byValueKey('gallery-dropdown');
    const tuBalance = '交通联合（TU）余额';
    const local = '地方钱包余额';
    const trips = '公交次卡余额';

    Future<void> checkMenu(
      Finder anchor,
      String current,
      List<String> options,
    ) async {
      expect(anchor.descendant(find.text(current)), findsOneWidget);
      await tester.tapAndSettle(anchor);
      final shape =
          tester.widget<Material>(menu).shape! as RoundedRectangleBorder;
      expect(shape.side, BorderSide.none);
      expect(shape.borderRadius, BorderRadius.circular(14));
      expect(
        tester.getRect(menu).right,
        closeTo(tester.getRect(anchor).right, 1),
      );
      expect(
        menu.descendant(find.byType(Divider)),
        findsNWidgets(options.length - 1),
      );
      expect(
        tester
            .widgetList<Text>(menu.descendant(find.byType(Text)))
            .map((w) => w.data),
        options,
      );
      final selected = find.byValueKey('menu-option-$current');
      expect(
        selected.descendant(find.byIcon(Icons.check_rounded)),
        findsOneWidget,
      );
    }

    await checkMenu(tu, tuBalance, [tuBalance, local, trips]);
    await tester.tapAndSettle(find.byValueKey('menu-option-$local'));
    expect(menu, findsNothing);
    await checkMenu(single, local, [local, trips]);
    await tester.tapAndSettle(find.byValueKey('menu-option-$trips'));
    await tester.popAndSettle();
    await openSettingsRow(tester, '余额与透支额度');
    await checkMenu(tu, local, [tuBalance, local, trips]);
    await tester.popAndSettle();
    expect(single.descendant(find.text(trips)), findsOneWidget);
    expect(tu.descendant(find.text(local)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('data and backup rows export and preview imported files', (
    tester,
  ) async {
    const channel = MethodChannel('transit_card_analyzer/archive_documents');
    final export = jsonEncode({
      'cards': [
        {'name': '上海公共交通卡', 'number': '1234'},
      ],
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'openJson') {
        return {'name': 'backup.json', 'content': export};
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await mount(tester);
    await openSettingsRow(tester, '导出卡片记录');
    expect(c.overlay, GalleryOverlay.export);
    expect(find.text('内容预览 · 尚未保存文件'), findsOneWidget);
    await tester.ensureVisibleAndSettle(find.text('关闭预览'));
    await tester.tapAndSettle(find.text('关闭预览'));
    expect(c.overlay, isNull);
    await openSettingsRow(tester, '导入卡片记录');
    await tester.pumpAndSettle();
    expect(find.text('选择导入来源'), findsNothing);
    expect(find.textContaining('读卡识途'), findsNothing);
    expect(c.overlay, GalleryOverlay.importPreview);
    expect(find.text('导入预览'), findsOneWidget);
    expect(find.textContaining('识别到 1 张卡片记录'), findsOneWidget);
    expect(find.textContaining('backup.json'), findsOneWidget);
    await tester.ensureVisibleAndSettle(find.text('关闭预览'));
    await tester.tapAndSettle(find.text('关闭预览'));
    expect(c.overlay, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('contributor entry stacks avatars and opens the shared sheet', (
    tester,
  ) async {
    final links = <String>[];
    await mount(tester, links: links);
    await tester.scrollGalleryTo(find.text('贡献者'), 300);
    await tester.pumpAndSettle();
    final row = find.byValueKey('settings-contributors');
    expect(row, findsOneWidget);
    expect(find.text('8 位'), findsOneWidget);
    expect(find.text('+5'), findsOneWidget);
    // Only the first three bundled avatars are stacked when collapsed.
    expect(row.descendant(find.byType(Image)), findsNWidgets(3));

    await openSettingsRow(tester, '贡献者');
    expect(c.overlay, GalleryOverlay.contributors);
    expect(find.text('感谢所有参与 TrafArch 建设的人'), findsOneWidget);
    for (final name in [
      'kajolno',
      'Nightingale0504',
      'Makitoid',
      '林天仪',
      'mitkimi',
      '倒是哥哥BG7LLA',
    ]) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    double top(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(top('Nightingale0504'), lessThan(top('Makitoid')));
    expect(top('Makitoid'), lessThan(top('林天仪')));
    expect(find.textContaining('钻石赞助商'), findsNWidgets(4));
    expect(find.text('钻石赞助商\nTrafArch 主开发者'), findsOneWidget);
    expect(find.text('钻石赞助商，赞助了腾讯云边缘安全加速EO'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is AssetImage &&
            (widget.image as AssetImage).assetName ==
                'assets/contributors/daoshige.png',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('钻石级'), findsNothing);
    // Only contributors with a verified profile show the external link.
    expect(find.text('主页'), findsNWidgets(5));
    await tester.tapAndSettle(find.text('主页').first);
    expect(links, ['https://github.com/kajolno']);
    links.clear();
    final lintianyiRow = find.text('林天仪').ancestor(find.byType(Row)).first;
    await tester.tapAndSettle(lintianyiRow.descendant(find.text('主页')));
    expect(links, ['https://github.com/wanghao-create']);
    // A longer list keeps its own scroll position inside the sheet.
    final sheet = find.byValueKey('gallery-sheet');
    final scrollable = sheet.descendant(galleryVerticalScroll());
    await tester.scrollUntilVisible(
      find.text('鳄鱼宝宝'),
      120,
      scrollable: scrollable,
    );
    expect(top('倒是哥哥BG7LLA'), lessThan(top('鳄鱼宝宝')));
    expect(find.text('热心网友，2.0界面设计顾问'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('DearVa'),
      200,
      scrollable: scrollable,
    );
    expect(find.text('DearVa'), findsOneWidget);
    final dearVaRow = find.text('DearVa').ancestor(find.byType(Row)).first;
    final dearVaAvatar = tester.widget<Image>(
      dearVaRow.descendant(find.byType(Image)),
    );
    expect(
      (dearVaAvatar.image as AssetImage).assetName,
      'assets/contributors/dearva-profile.jpg',
    );
    expect(find.text('全能开发者，2.0界面设计顾问'), findsOneWidget);
    await tester.tapAndSettle(find.byTooltip('关闭'));
    expect(c.overlay, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'license rows open a medium sheet that expands and closes by drag',
    (tester) async {
      final longText = List.generate(
        80,
        (i) => 'Permission is hereby granted, free of charge, line $i',
      ).join('\n');
      LicenseRegistry.addLicense(
        () => Stream.value(
          LicenseEntryWithLineBreaks(['drag-test-package'], longText),
        ),
      );
      await mount(tester);
      await openSettingsRow(tester, '开放源代码许可');
      expect(c.page, GalleryPage.licenses);
      await tester.tapAndSettle(find.text('drag-test-package'));
      expect(c.overlay, GalleryOverlay.licenseDetail);

      final sheet = find.byValueKey('gallery-sheet');
      expect(sheet, findsOneWidget);
      expect(find.byValueKey('gallery-sheet-handle'), findsOneWidget);
      final barrier = tester.widget<ModalBarrier>(
        find.byType(ModalBarrier).last,
      );
      expect(barrier.color, const Color(0x66000000));

      final material = sheet.descendant(find.byType(Material)).first;
      final shape = tester.widget<Material>(material).shape;
      expect(shape, isA<RoundedRectangleBorder>());
      expect(
        (shape! as RoundedRectangleBorder).borderRadius,
        const BorderRadius.vertical(top: Radius.circular(24)),
      );

      double fraction() => (892 - tester.getTopLeft(material).dy) / 892;
      expect(fraction(), closeTo(.57, .02));
      // The license type is derived from the bundled text and linked.
      expect(find.text('MIT'), findsOneWidget);
      expect(find.text('许可证原文链接'), findsOneWidget);

      final handle = find.byValueKey('gallery-sheet-handle');
      final gesture = await tester.startGesture(tester.getCenter(handle));
      for (var step = 1; step <= 3; step++) {
        final elapsed = Duration(milliseconds: 100 * step);
        await gesture.moveBy(const Offset(0, -75), timeStamp: elapsed);
        await tester.pump(const Duration(milliseconds: 100));
      }
      final releasedAt = fraction();
      expect(releasedAt, inExclusiveRange(.74, .9));
      await gesture.up(timeStamp: const Duration(milliseconds: 450));
      await tester.pump();
      await tester.pumpFromStart(65);
      final settlingAt = fraction();
      expect(settlingAt, inExclusiveRange(releasedAt, .9));
      expect(settlingAt - releasedAt, greaterThan((.9 - releasedAt) / 4));
      await tester.pumpAndSettle();
      expect(fraction(), closeTo(.9, .01));

      await tester.dragAndSettle(handle, const Offset(0, 240));
      expect(fraction(), closeTo(.57, .02));

      final scrollable = sheet.descendant(find.byType(Scrollable));
      await tester.dragAndSettle(scrollable.first, const Offset(0, -500));
      expect(fraction(), closeTo(.9, .02));

      // Dragging down past the medium size dismisses through the same route.
      await tester.dragAndSettle(scrollable.first, const Offset(0, 700));
      expect(c.overlay, isNull);
      expect(find.byValueKey('gallery-sheet'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'predictive back cancels without resetting scroll or sheet height',
    (tester) async {
      final longText = List.generate(
        120,
        (i) => 'Apache License Version 2.0 line $i',
      ).join('\n');
      LicenseRegistry.addLicense(
        () => Stream.value(
          LicenseEntryWithLineBreaks(['back-test-package'], longText),
        ),
      );
      await mount(tester);
      await openSettingsRow(tester, '开放源代码许可');
      await tester.tapAndSettle(find.text('back-test-package'));
      expect(c.overlay, GalleryOverlay.licenseDetail);
      expect(find.text('Apache License 2.0'), findsOneWidget);

      final sheet = find.byValueKey('gallery-sheet');
      final scrollable = sheet.descendant(find.byType(Scrollable));
      await tester.dragAndSettle(scrollable.first, const Offset(0, -500));
      await tester.dragAndSettle(scrollable.first, const Offset(0, -300));
      final offset = tester
          .state<ScrollableState>(scrollable.first)
          .position
          .pixels;
      expect(offset, greaterThan(0));
      final material = sheet.descendant(find.byType(Material)).first;
      final height = tester.getTopLeft(material).dy;

      await tester.previewBackSwipe(.5);
      await tester.cancelBackSwipeAndSettle();
      expect(c.overlay, GalleryOverlay.licenseDetail);
      expect(tester.getTopLeft(material).dy, closeTo(height, .1));
      expect(
        tester.state<ScrollableState>(scrollable.first).position.pixels,
        offset,
      );

      await sendBackGesture(tester, 'startBackGesture', 0, 1);
      await sendBackGesture(tester, 'updateBackGestureProgress', .6, 1);
      await sendBackGesture(tester, 'commitBackGesture', 0, 1);
      await tester.pumpAndSettle();
      expect(c.overlay, isNull);
      expect(find.byValueKey('gallery-sheet'), findsNothing);
      expect(c.page, GalleryPage.licenses);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
