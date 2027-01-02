import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_async.dart';
import 'support/gallery_scroll.dart';
import 'support/platform_channels.dart';
import 'support/test_database.dart';

void main() {
  Future<AppDependencies> boot(WidgetTester tester) async {
    tester.useGallerySize(const Size(412, 892), dimensionsOnly: true);
    final nfc = IdleNfcChannel();
    final app = AppDependencies(
      database: testDatabase(),
      bundle: MissingTestAssets(),
      channel: nfc,
      nfcAdapterStates: Stream.value(NfcAdapterState.unavailable),
      felicaReaderSupport: () async => false,
      logger: AppLogger(store: MemoryLogStore()),
      settingsStore: MemorySettingsStore(),
    );
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    final preferences = GalleryPreferences();
    addTearDown(preferences.dispose);
    await tester.mountAndSettle(
      GalleryApp(
        liveApp: app,
        now: () => DateTime(2026, 12, 27, 12),
        preferences: preferences,
      ),
    );
    return app;
  }

  Future<void> openTicket(
    WidgetTester tester,
    AppDependencies app, {
    required String id,
    int year = 2026,
    Map<String, String?> cities = const {'3100': '上海市'},
  }) async {
    await tester.tap(find.byTooltip('年度总结'));
    await tester.waitForText('还没有已保存的行程', '空卡包应先显示空态');
    final snapshot = CardSessionSnapshot(
      context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
      cardCityCode: cities.keys.first,
      recordProvenance: {
        for (final (index, name) in cities.values.indexed)
          if (name != null)
            'cycle[$index]': {
              'capturedDisplay': {'cityName': name},
            },
      },
      processTrips: [
        for (final (index, code) in cities.keys.indexed)
          TUnionTripRecord(
            typeCode: 6,
            appTypeCode: 2,
            cityCode: code,
            terminalId: '0000000000000073',
            lineStationCode: '00010000000000',
            time: DateTime(year, 7, 12, 10, 34 - index),
            amountFen: 100,
            balanceFen: 5000,
          ),
      ],
    );
    await tester.runAsync(
      () => app.cardRepository.saveIdentity(
        fingerprint: id,
        identity: CardArchiveIdentity(
          cardType: 'china_tunion',
          officialName: '来信测试卡$id',
        ),
        sessionDataJson: snapshot.encode(),
        readAt: DateTime(year, 7, 12, 11),
      ),
    );
    await tester.waitUntil(
      () => find.byValueKey('annual-ticket').evaluate().isNotEmpty,
      '$year 年报告应生成车票',
    );
  }

  Future<void> openAnnualReport(
    WidgetTester tester,
    AppDependencies app, {
    required String tripId,
  }) async {
    await openTicket(tester, app, id: tripId);
    await tester.waitForText('打开来信', '2026 年有行程时应露出年末来信入口');
  }

  Future<void> openSettledLetter(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      find.byValueKey('annual-letter-open'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tapAndPump(
      find.byValueKey('annual-letter-open'),
      advanceMs: 600,
    );
    await tester.pumpAndSettle();
  }

  Future<void> makeCard(WidgetTester tester) async {
    await openSettledLetter(tester);
    final make = find.byValueKey('annual-letter-make-card');
    await tester.scrollGalleryTo(
      make,
      300,
      within: find.byValueKey('annual-letter-scroll'),
    );
    await tester.tapAndSettle(make);
  }

  Future<void> openCard(WidgetTester tester, String id) async {
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: id);
    await makeCard(tester);
    await tester.waitUntil(
      () =>
          tester
              .widget<FilledButton>(find.byValueKey('annual-letter-save'))
              .onPressed !=
          null,
      '卡面应完成加载',
    );
    await tester.pumpAndSettle();
  }

  testWidgets('横屏制卡弹出键盘仍可编辑昵称并滚动到分享和保存', (tester) async {
    await openCard(tester, 'letter-keyboard');
    addTearDown(tester.view.reset);
    tester.view.physicalSize = const Size(844, 390);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 28);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 28);
    await tester.pumpAndSettle();
    final field = find.byValueKey('annual-letter-nickname');
    final sheet = find.byValueKey('annual-letter-sheet');
    await tester.scrollGalleryTo(field, 300, within: sheet);
    await tester.tapAndSettle(field);
    await tester.enterText(field, '小满');
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(
      field.hitTestable(),
      findsOneWidget,
      reason: '昵称框 ${tester.getRect(field)}',
    );
    expect(tester.getRect(field).bottom, lessThanOrEqualTo(170));
    final save = find.byValueKey('annual-letter-save');
    await tester.scrollGalleryTo(save, 100, within: sheet);
    await tester.pumpAndSettle();
    expect(save.hitTestable(), findsOneWidget);
    expect(
      find.byValueKey('annual-letter-share').hitTestable(),
      findsOneWidget,
    );
    expect(tester.getRect(save).bottom, lessThanOrEqualTo(170));
    tester.view.viewInsets = const FakeViewPadding();
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 28);
    await tester.pumpAndSettle();
    expect(tester.getRect(save).bottom, lessThanOrEqualTo(390 - 28));
    await tester.scrollGalleryTo(field, 100, within: sheet);
    expect(tester.widget<TextField>(field).controller!.text, '小满');
    expect(tester.takeException(), isNull);
  });

  for (final escape in [false, true]) {
    testWidgets('制卡时${escape ? '按 Esc' : '点遮罩'}，原位返回来信，再次操作才关闭信纸', (
      tester,
    ) async {
      await openCard(tester, 'letter-barrier-$escape');
      final sheet = find.byValueKey('annual-letter-sheet');
      final route = ModalRoute.of(tester.element(sheet))!;
      final backdrop = Offset(200, tester.getRect(sheet).top / 2);
      Future<void> dismiss() async {
        if (escape) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await tester.tapAt(backdrop);
        }
        await tester.pumpAndSettle();
      }

      await dismiss();
      expect(find.byValueKey('annual-letter-scroll'), findsOneWidget);
      expect(ModalRoute.of(tester.element(sheet)), same(route));
      expect(route.isCurrent, isTrue);
      await dismiss();
      expect(sheet, findsNothing);
      expect(find.text('再读一次'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final action in ['返回来信', '关闭']) {
    testWidgets('正在编辑昵称时点「$action」一次即生效', (tester) async {
      await openCard(tester, 'letter-action-$action');
      final field = find.byValueKey('annual-letter-nickname');
      await tester.ensureVisibleAndSettle(field);
      await tester.tapAndSettle(field);
      await tester.enterText(field, '小满');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      await tester.tapAndSettle(find.byTooltip(action));
      expect(
        find.byValueKey('annual-letter-scroll'),
        action == '关闭' ? findsNothing : findsOneWidget,
      );
      expect(find.text('年度总结卡片'), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);
      if (action == '关闭') {
        expect(find.byValueKey('annual-letter-sheet'), findsNothing);
        expect(find.text('再读一次'), findsOneWidget);
      } else {
        final make = find.byValueKey('annual-letter-make-card');
        await tester.scrollGalleryTo(
          make,
          300,
          within: find.byValueKey('annual-letter-scroll'),
        );
        await tester.tapAndSettle(make);
        expect(tester.widget<TextField>(field).controller!.text, '小满');
        expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final tooLong in [false, true]) {
    testWidgets('重开来信同步恢复昵称草稿与导出状态（${tooLong ? '超长' : '正常'}）', (tester) async {
      await openCard(tester, 'letter-draft-$tooLong');
      final field = find.byValueKey('annual-letter-nickname');
      final draft = tooLong ? '车' * 21 : '小满';
      void checkDraft(String name, {required bool valid}) {
        expect(tester.widget<TextField>(field).controller!.text, name);
        expect(find.text('昵称最多 20 个字符'), valid ? findsNothing : findsOneWidget);
        for (final action in ['share', 'save']) {
          final button = find.byValueKey('annual-letter-$action');
          expect(
            tester.widget<FilledButton>(button).onPressed,
            valid ? isNotNull : isNull,
          );
        }
      }

      await tester.ensureVisibleAndSettle(field);
      await tester.enterText(field, draft);
      await tester.pumpAndSettle();
      checkDraft(draft, valid: !tooLong);
      await tester.tapAndSettle(find.byTooltip('关闭'));
      expect(find.text('再读一次'), findsOneWidget);
      await makeCard(tester);
      // The export controls are disabled while the art is loading too.
      await tester.waitUntil(
        () => find.text('正在载入卡面').evaluate().isEmpty,
        '重新生成卡片后应完成插画加载',
      );
      expect(find.text('卡面加载失败'), findsNothing);
      await tester.ensureVisibleAndSettle(field);
      checkDraft(draft, valid: !tooLong);
      if (tooLong) {
        final corrected = '车' * 20;
        await tester.enterText(field, corrected);
        await tester.pumpAndSettle();
        checkDraft(corrected, valid: true);
      }
    });
  }

  for (final exitFromDetail in [false, true]) {
    final action = exitFromDetail ? '切回首页后清空来信草稿' : '返回同一报告保留草稿，退出后清空';
    testWidgets('侧栏最近使用$action', (tester) async {
      final id = 'letter-rail-$exitFromDetail';
      await openCard(tester, id);
      final field = find.byValueKey('annual-letter-nickname');
      final open = find.byValueKey('annual-letter-open');
      final night = find.text('夜间');
      final nightSurface = night.ancestor(find.byType(Material)).first;
      bool nightSelected() =>
          tester.widget<Material>(nightSurface).color != Colors.transparent;
      await tester.tapAndSettle(night);
      expect(nightSelected(), isTrue);
      await tester.ensureVisibleAndSettle(field);
      await tester.enterText(field, '小满');
      await tester.tapAndSettle(find.byTooltip('关闭'));
      expect(find.text('再读一次'), findsOneWidget);

      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();
      final report = ModalRoute.of(tester.element(open))!;
      await tester.tapAndSettle(find.byValueKey('gallery-rail-toggle'));
      await tester.waitForText('最近使用 · 来信测试卡$id', '侧栏加载最近使用的卡片');
      await tester.tapAndPump(find.byValueKey('gallery-glance-recentCard'));
      await tester.waitForText('最近交易', '从侧栏打开卡片详情');
      await tester.pumpAndSettle();
      expect(report.isCurrent, isFalse);
      if (exitFromDetail) {
        await tester.tapAndSettle(find.byValueKey('nav-home'));
      } else {
        await tester.popAndSettle();
        await tester.waitUntil(() => open.evaluate().isNotEmpty, '返回原年度报告');
        expect(ModalRoute.of(tester.element(open)), same(report));
        expect(find.text('再读一次'), findsOneWidget);
        await makeCard(tester);
        await tester.ensureVisibleAndSettle(field);
        expect(tester.widget<TextField>(field).controller!.text, '小满');
        expect(nightSelected(), isTrue);
        await tester.tapAndSettle(find.byTooltip('关闭'));
        await tester.popAndSettle();
      }

      await tester.tapAndPump(find.byTooltip('年度总结'));
      await tester.waitUntil(() => open.evaluate().isNotEmpty, '重新进入年度报告');
      expect(ModalRoute.of(tester.element(open)), isNot(same(report)));
      expect(find.text('打开来信'), findsOneWidget);
      await makeCard(tester);
      await tester.ensureVisibleAndSettle(field);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(nightSelected(), isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('昵称输入时系统返回逐层收起输入框、制卡和来信', (tester) async {
    await openCard(tester, 'letter-editing-back');
    final field = find.byValueKey('annual-letter-nickname');
    await tester.ensureVisibleAndSettle(field);
    await tester.tapAndSettle(field);
    await tester.enterText(field, '小满');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await tester.popAndSettle();
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.widget<TextField>(field).controller!.text, '小满');
    await tester.popAndSettle();
    expect(find.byValueKey('annual-letter-scroll'), findsOneWidget);
    await tester.popAndSettle();
    expect(find.text('再读一次'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2026 年度报告可打开来信并进入制卡', (tester) async {
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: 'letter-2026');
    await tester.pumpAndSettle();

    await openSettledLetter(tester);
    expect(find.text('亲爱的朋友：'), findsOneWidget);
    expect(find.byValueKey('annual-letter-rules'), findsOneWidget);
    expect(find.text('　　此致'), findsOneWidget);
    expect(find.text('敬礼'), findsOneWidget);
    expect(find.textContaining('2026 年 12 月 31 日'), findsOneWidget);
    expect(
      tester.widget<Material>(find.byValueKey('annual-letter-sheet')).color,
      const Color(0xFFF8F4EA),
    );

    await tester.scrollUntilVisible(
      find.byValueKey('annual-letter-make-card'),
      300,
      scrollable: find
          .byValueKey('annual-letter-scroll')
          .descendant(find.byType(Scrollable)),
    );
    await tester.tapAndSettle(find.byValueKey('annual-letter-make-card'));
    expect(find.text('年度总结卡片'), findsOneWidget);
    expect(find.text('保存图片'), findsOneWidget);
    expect(find.text('昼间'), findsOneWidget);
    expect(find.text('夜间'), findsOneWidget);
    expect(find.byValueKey('annual-letter-nickname'), findsOneWidget);
    expect(find.text('昵称（选填）'), findsOneWidget);

    final save = find.byValueKey('annual-letter-save');
    final share = find.byValueKey('annual-letter-share');
    expect(find.text('一键分享'), findsOneWidget);
    expect(tester.getRect(share).right + 12, tester.getRect(save).left);
    expect(tester.getSize(share), tester.getSize(save));
    await tester.waitUntil(
      () => tester.widget<FilledButton>(save).onPressed != null,
      '昼间插画和应用图标加载完成后应可制卡',
    );
    await tester.tapAndSettle(find.text('夜间'));
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);

    const channel = MethodChannel('transit_card_analyzer/archive_documents');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'sharePng') {
        throw PlatformException(code: 'IMAGE_SHARE_FAILED');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.tapAndPump(share);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(tester.widget<FilledButton>(share).onPressed, isNull);
    await tester.waitUntil(() => calls.isNotEmpty, '应直接分享 PNG');
    await tester.pumpAndSettle();
    expect(calls.single.method, 'sharePng');
    expect(calls.single.arguments['fileName'], 'TrafArch-2026-Night.png');
    expect(find.text('无法打开分享，请稍后重试'), findsOneWidget);
    await tester.tapAndPump(save);
    await tester.waitUntil(() => calls.length == 2, '分享失败后仍可保存');
    expect(calls.last.method, 'savePng');
    expect(calls.last.arguments['bytes'], calls.first.arguments['bytes']);
    await tester.pumpAndSettle();

    await tester.tapAndSettle(find.byTooltip('返回来信'));
    expect(find.text('亲爱的朋友：'), findsOneWidget);
    await tester.tapAndSettle(find.byTooltip('关闭'));
    expect(find.text('再读一次'), findsOneWidget);
    expect(find.text('年度足迹'), findsOneWidget);
  });

  for (final exit in ['返回来信', '关闭']) {
    testWidgets('制卡分享仍在写入时$exit，只取消当前请求且可再次分享', (tester) async {
      await openCard(tester, 'letter-cancel-$exit');
      const channel = MethodChannel('transit_card_analyzer/archive_documents');
      final messenger = tester.binding.defaultBinaryMessenger;
      final pending = Completer<void>();
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'sharePng' && calls.length == 1) {
          await pending.future;
          throw PlatformException(code: 'IMAGE_SHARE_FAILED');
        }
        return null;
      });
      addTearDown(() {
        if (!pending.isCompleted) pending.complete();
        messenger.setMockMethodCallHandler(channel, null);
      });
      final share = find.byValueKey('annual-letter-share');
      await tester.tapAndPump(share);
      await tester.waitUntil(() => calls.isNotEmpty, '分享请求已交给后台');
      expect(calls.single.method, 'sharePng');
      await tester.tapAndSettle(find.byTooltip(exit));
      expect(calls.map((e) => e.method), ['sharePng', 'cancelSharePng']);
      final id = calls.first.arguments['shareId'];
      expect(id, isA<String>().having((value) => value.isNotEmpty, '非空', true));
      expect(calls.last.arguments, {'shareId': id});
      if (exit == '关闭') {
        await openSettledLetter(tester);
      }
      final make = find.byValueKey('annual-letter-make-card');
      await tester.scrollGalleryTo(
        make,
        300,
        within: find.byValueKey('annual-letter-scroll'),
      );
      await tester.tapAndSettle(make);
      await tester.waitUntil(
        () => tester.widget<FilledButton>(share).onPressed != null,
        '重新制卡不等待旧请求',
      );
      await tester.tapAndPump(share);
      await tester.waitUntil(() => calls.length == 3, '新分享可独立启动');
      expect(calls.last.method, 'sharePng');
      expect(calls.last.arguments['shareId'], isNot(id));
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('无法打开分享，请稍后重试'), findsNothing);
      await tester.tapAndSettle(find.byTooltip('关闭'));
      expect(calls, hasLength(3), reason: '已打开的分享不回收');
    });
  }

  for (final (action, label) in [('share', '分享'), ('save', '保存选择器')]) {
    testWidgets('制卡编码中返回并立即重开，不弹出上次的$label', (tester) async {
      await openCard(tester, 'letter-$action-encode');
      const channel = MethodChannel('transit_card_analyzer/archive_documents');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.tapAndSettle(find.byTooltip('返回来信'));
      final button = find.byValueKey('annual-letter-make-card');
      await tester.scrollGalleryTo(
        button,
        300,
        within: find.byValueKey('annual-letter-scroll'),
      );
      final make = tester.widget<FilledButton>(button).onPressed!;
      make();
      await tester.pumpAndSettle();
      final share = find.byValueKey('annual-letter-share');
      final back = tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip == '返回来信',
            ),
          )
          .onPressed!;
      tester
          .widget<FilledButton>(find.byValueKey('annual-letter-$action'))
          .onPressed!();
      back();
      make();
      await tester.pumpAndSettle();
      await tester.waitUntil(
        () => tester.widget<FilledButton>(share).onPressed != null,
        '新卡片可以分享',
      );
      await tester.tapAndPump(share);
      await tester.waitUntil(
        () => tester.widget<FilledButton>(share).onPressed != null,
        '新卡片分享完成',
      );
      expect(calls.map((e) => e.method), ['sharePng']);
    });
  }

  testWidgets('没有对应信稿的年份不显示来信入口', (tester) async {
    final app = await boot(tester);
    await openTicket(
      tester,
      app,
      id: 'letter-2025',
      year: 2025,
      cities: const {'6900': '重庆市'},
    );
    expect(find.text('打开来信'), findsNothing);
  });

  for (final (year, places, title, heading, target) in [
    (2026, {'3100': '上海市', '6900': null}, '在 2 处地区乘过车', '乘车地区', '地区 6900'),
    (2025, {'3100': null, '6900': null}, '在 2 处地区乘过车', '乘车地区', '地区 6900'),
    (2026, {'3100': '上海市', '6900': '重庆市'}, '在 2 座城市乘过车', '乘车城市', '重庆'),
  ]) {
    testWidgets('年度足迹车票和排行按已核实名称显示地点（$year 年，$target）', (tester) async {
      final app = await boot(tester);
      await openTicket(
        tester,
        app,
        id: 'annual-places',
        year: year,
        cities: places,
      );
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(find.text(heading), findsOneWidget);
      expect(find.text('7 月乘车最多，共 2 趟'), findsOneWidget);
      final rank = find.text(target);
      await tester.ensureVisibleAndSettle(rank);
      await tester.tapAndSettle(rank);
      expect(find.text('$year 年 · 1 趟'), findsOneWidget);
      expect(find.byValueKey('trip-one-way'), findsOneWidget);
    });
  }

  for (final returnEarly in [false, true]) {
    testWidgets('来信礼炮期间查看城市行程${returnEarly ? '并立即返回' : ''}，旧请求不会打开信纸', (
      tester,
    ) async {
      final app = await boot(tester);
      await openTicket(
        tester,
        app,
        id: 'letter-city-$returnEarly',
        cities: const {'3100': '上海市', '6900': '重庆市'},
      );
      final open = find.byValueKey('annual-letter-open');
      final sheet = find.byValueKey('annual-letter-sheet');
      final trips = find.text('2026 年 · 1 趟');
      await tester.ensureVisibleAndSettle(open);
      await tester.tapAndPump(open, advanceMs: 100);
      expect(sheet, findsNothing);
      await tester.tapAndPump(find.text('重庆'), advanceMs: 100);
      expect(trips, findsOneWidget);
      if (returnEarly) {
        await tester.binding.handlePopRoute();
        await tester.pump();
      }
      await tester.pump(GalleryMotion.letterConfettiOpen);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      if (!returnEarly) {
        expect(trips, findsOneWidget);
        await tester.popAndSettle();
      }
      expect(find.text('打开来信'), findsOneWidget);
      expect(open.hitTestable(), findsOneWidget);
      await tester.tapAndPump(open, advanceMs: 600);
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      await tester.popAndSettle();
      expect(find.text('再读一次'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('全部行程横向滑入，行程卡片仍从原位展开', (tester) async {
    final app = await boot(tester);
    await openTicket(tester, app, id: 'annual-slide-2026');
    await tester.pumpAndSettle();
    final all = find.byValueKey('annual-all-trips');
    await tester.ensureVisibleAndSettle(all);
    await tester.tapAndPump(all);
    await tester.pump(const Duration(milliseconds: 60));
    final ticket = find.byValueKey('trip-one-way');
    final during = tester.getRect(ticket);
    await tester.pumpAndSettle();
    final after = tester.getRect(ticket);
    expect(during.left, greaterThan(after.left));
    expect(during.top, after.top);
    expect(during.size, after.size);
    await tester.tapAndPump(ticket);
    expect(find.byValueKey('gallery-trip-transform'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  Future<void> openAnnualLetter(WidgetTester tester, String tripId) async {
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: tripId);
    await tester.scrollGalleryTo(find.byValueKey('annual-letter-open'), 300);
    await tester.pumpAndSettle();
    await tester.tapAndPump(
      find.byValueKey('annual-letter-open'),
      advanceMs: 600,
    );
  }

  for (final scale in [1.0, 1.7]) {
    testWidgets('来信横线跟随各段文字基线与字号 $scale', (tester) async {
      tester.useGalleryTextScale(scale);
      await openAnnualLetter(tester, 'letter-rules-$scale');
      await tester.pumpAndSettle();
      final rules = find.byValueKey('annual-letter-rules');
      final blocks = rules.descendant(find.byType(CustomPaint));
      expect(blocks, findsNWidgets(8));
      for (final element in blocks.evaluate()) {
        final block = find.byWidget(element.widget);
        final richText = tester.widget<RichText>(
          block.descendant(find.byType(RichText)),
        );
        final size = tester.getSize(block);
        final paragraph = TextPainter(
          text: richText.text,
          textAlign: richText.textAlign,
          textDirection: richText.textDirection,
          textScaler: richText.textScaler,
          locale: richText.locale,
          textHeightBehavior: richText.textHeightBehavior,
        )..layout(minWidth: size.width, maxWidth: size.width);
        final lines = paragraph.computeLineMetrics();
        final pattern = paints;
        for (final line in lines) {
          final y = (line.baseline + richText.textScaler.scale(3)).clamp(
            0.0,
            size.height - 0.5,
          );
          pattern.line(p1: Offset(0, y), p2: Offset(size.width, y));
        }
        final painter = (element.widget as CustomPaint).painter!;
        void paintRules(Canvas canvas) => painter.paint(canvas, size);
        expect(paintRules, pattern);
        expect(paintRules, paintsExactlyCountTimes(#drawLine, lines.length));
        paragraph.dispose();
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('打开来信时地铁驶过一次，重开可重播并可中途关闭', (tester) async {
    await openAnnualLetter(tester, 'letter-train');
    final train = find.byValueKey('annual-letter-train');
    final width = tester.getSize(train).width;
    expect(train, paints..translate(x: -312, y: 0));
    await tester.pump(GalleryMotion.letterTrain * 0.5);
    expect(train, paints..translate(x: (width - 300) / 2, y: 0));
    await tester.pumpAndSettle();
    expect(train, paints..translate(x: width + 12, y: 0));
    await tester.tapAndSettle(find.byTooltip('关闭'));
    await tester.tapAndPump(find.byValueKey('annual-letter-open'));
    expect(train, paints..translate(x: -312, y: 0));
    await tester.pump(GalleryMotion.letterTrain * 0.25);
    await tester.tapAndSettle(find.byTooltip('关闭'));
    expect(train, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动态效果时信头地铁保持静止', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await openAnnualLetter(tester, 'letter-train-reduced');
    await tester.pumpAndSettle();
    final train = find.byValueKey('annual-letter-train');
    final center = (tester.getSize(train).width - 300) / 2;
    expect(train, paints..translate(x: center, y: 0));
    await tester.pump(GalleryMotion.letterTrain);
    expect(train, paints..translate(x: center, y: 0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('来信暗色模式使用深色信纸', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: 'letter-dark-2026');
    await openSettledLetter(tester);
    expect(
      tester.widget<Material>(find.byValueKey('annual-letter-sheet')).color,
      const Color(0xFF2A2722),
    );
  });

  testWidgets('上拉来信越过满环阈值时给出震动', (tester) async {
    final haptics = interceptHaptics(tester);
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: 'letter-pull-2026');
    await tester.scrollGalleryTo(find.byValueKey('annual-letter-open'), 300);
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(galleryVerticalScroll())
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    haptics.clear();

    await tester.drag(galleryVerticalScroll(), const Offset(0, -200));
    await tester.pump();
    expect(haptics, isNotEmpty, reason: '上拉越过满环阈值应振动一次');
  });

  testWidgets('页面滑到末尾给出震动', (tester) async {
    final haptics = interceptHaptics(tester);
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: 'letter-end-2026');
    await tester.scrollGalleryTo(find.byValueKey('annual-letter-open'), 300);
    await tester.pumpAndSettle();
    await tester.tapAndPump(
      find.byValueKey('annual-letter-open'),
      advanceMs: 600,
    );
    await tester.pumpAndSettle();
    haptics.clear();

    await tester.dragAndSettle(
      find.byValueKey('annual-letter-scroll'),
      const Offset(0, -2400),
    );
    expect(haptics, isNotEmpty, reason: '页面滑到末尾应振动一次');
  });
}
