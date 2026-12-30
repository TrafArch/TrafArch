import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_capture.dart';
import 'support/gallery_fixture.dart';

void main() {
  late GalleryController controller;

  setUp(() {
    controller = sampleGalleryController();
  });

  tearDown(() => controller.dispose());

  Future<void> pumpSheet(WidgetTester tester, [GalleryRecord? trip]) async {
    tester.useGallerySize(const Size(412, 892));
    controller.hasRead = true;
    controller.navigate(GalleryPage.trips);
    await tester.mountAndSettle(GalleryApp(controller: controller));
    if (trip != null) {
      controller.showOverlay(GalleryOverlay.trip, trip: trip);
      await tester.pumpAndSettle();
    } else {
      await tester.tapAndSettle(find.text('陆家嘴'));
    }
    expect(controller.overlay, GalleryOverlay.trip);
    expect(
      find.text(
        trip?['kind'] == 'other' || trip?['kind'] == 'recharge'
            ? '交易详情'
            : '行程详情',
      ),
      findsWidgets,
    );
  }

  final surface = find.byValueKey('gallery-modal-surface');
  Finder inDetail(String value) => surface.descendant(find.text(value));

  testWidgets('行程详情可从拖动条和顶部内容下滑收起，短拖动回弹', (tester) async {
    await pumpSheet(tester);
    final initialTop = tester.getTopLeft(surface).dy;
    await tester.dragAndSettle(
      find.byValueKey('gallery-sheet-handle'),
      const Offset(0, 25),
    );
    expect(controller.overlay, GalleryOverlay.trip);
    expect(tester.getTopLeft(surface).dy, closeTo(initialTop, 1));
    await tester.dragAndSettle(
      find.byValueKey('gallery-sheet-handle'),
      const Offset(0, 240),
    );
    expect(surface, findsNothing);

    controller.showOverlay(GalleryOverlay.trip, trip: controller.trips.first);
    await tester.pumpAndSettle();
    final start = tester.getTopLeft(surface) + const Offset(150, 150);
    await tester.dragFrom(start, const Offset(0, 260));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行程长详情先滚回顶部，下一次下拉才收起', (tester) async {
    await pumpSheet(tester, {
      ...controller.trips.first,
      'terminalNumbers': <(String, String?, String)>[
        for (var index = 0; index < 30; index++)
          ('0x18', null, index.toString().padLeft(12, '0')),
      ],
    });
    final scrollable = surface.descendant(find.byType(Scrollable)).first;
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(180);
    await tester.pump();
    final start = tester.getTopLeft(surface) + const Offset(150, 200);
    await tester.dragFrom(start, const Offset(0, 260));
    await tester.pumpAndSettle();
    expect(surface, findsOneWidget);
    expect(position.pixels, closeTo(position.minScrollExtent, 1));
    await tester.dragFrom(start, const Offset(0, 260));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长行程详情在半模态和宽屏抽屉间切换保留阅读位置', (tester) async {
    controller.trips = [
      {
        ...controller.trips.first,
        'terminalNumbers': <(String, String?, String)>[
          for (var index = 0; index < 30; index++)
            ('0x18', null, index.toString().padLeft(12, '0')),
        ],
      },
    ];
    await pumpSheet(tester);
    final scrollable = surface.descendant(find.byType(Scrollable)).first;
    ScrollPosition position() =>
        tester.state<ScrollableState>(scrollable).position;
    final route = controller.navigationStack.last;
    for (final (size, offset) in const [
      (Size(1200, 900), 280.0),
      (Size(412, 892), 420.0),
    ]) {
      position().jumpTo(offset);
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(offset, .1));
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(controller.navigationStack.last, same(route));
      expect(position().pixels, closeTo(offset, .1));
    }
    await tester.popAndSettle();
    await tester.tapAndSettle(find.text('陆家嘴'));
    expect(position().pixels, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行程详情滚动中切换半模态与抽屉时保留实时位置', (tester) async {
    await pumpSheet(tester, {
      ...controller.trips.first,
      'terminalNumbers': <(String, String?, String)>[
        for (var index = 0; index < 30; index++)
          ('0x18', null, index.toString().padLeft(12, '0')),
      ],
    });
    final scrollable = surface.descendant(find.byType(Scrollable)).first;
    ScrollPosition position() =>
        tester.state<ScrollableState>(scrollable).position;
    for (final size in const [Size(1200, 900), Size(412, 892)]) {
      final before = position().pixels;
      final gesture = await tester.startGesture(tester.getCenter(scrollable));
      await gesture.moveBy(const Offset(0, -40));
      await gesture.moveBy(const Offset(0, -160));
      await tester.pump();
      final reading = position().pixels;
      expect(reading, greaterThan(before + 100));
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(position().pixels, closeTo(reading, .1));
    }
    expect(controller.overlay, GalleryOverlay.trip);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行程与卡包列表保留票面，手机和宽屏详情均显示摘要与明细', (tester) async {
    final output = Platform.environment['GALLERY_TRIP_CAPTURE_DIR'];
    final boundary = GlobalKey();
    if (output != null) {
      await prepareGalleryCapture(tester, outputDirectory: output);
    }
    Future<void> capture(String name, Finder area) async {
      if (output == null) return;
      final rect = tester.getRect(area);
      debugPrint(
        'trip-crop $name ${rect.left} ${rect.top} ${rect.right} ${rect.bottom}',
      );
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: name,
        outputDirectory: output,
      );
    }

    final trip = <String, dynamic>{
      ...controller.trips.first,
      'sources': ['0x1E 过程记录', '0x18'],
      'terminalNumbers': const <(String, String?, String)>[
        ('0x1E 过程记录', '进站', '000001234501'),
        ('0x18', '出站', '0000AB345602'),
      ],
      'rawHex': '0000DEADBEEF',
      'events': [
        {
          'source': '交易明细',
          'fields': [
            ['交易序号', '000987'],
          ],
        },
      ],
    };
    final card = controller.savedCards.first;
    controller
      ..monet = false
      ..hasRead = true
      ..currentCardId = card.id
      ..trips = [trip]
      ..liveLedgers = {
        card.id: [trip],
      }
      ..navigate(GalleryPage.trips);
    tester.useGallerySize(const Size(412, 892));
    await tester.mountAndSettle(
      RepaintBoundary(
        key: boundary,
        child: GalleryApp(controller: controller),
      ),
    );
    const labels = [
      '日期',
      '记录来源',
      '交通方式',
      '受理城市',
      '交易金额',
      '交易后余额',
      '终端编号',
      '0x18 · 出站',
    ];
    List<String>? first;
    for (final archived in [false, true]) {
      if (archived) {
        await tester.tapAndSettle(find.byValueKey('nav-cards'));
        await tester.tapAndSettle(find.byValueKey('wallet-card-${card.id}'));
        expect(find.text('最近交易'), findsOneWidget);
      }
      final source = archived ? 'wallet' : 'trip';
      final station = find.text('陆家嘴');
      final endpoints = find.byValueKey('trip-endpoints');
      final ticket = endpoints.ancestor(find.byType(InkWell)).first;
      void expectListTicket() {
        expect(surface, findsNothing);
        for (final value in ['徐家汇', '陆家嘴', '08:07', '08:42', '上海', '−¥4.00']) {
          expect(
            ticket.descendant(find.text(value)),
            findsOneWidget,
            reason: value,
          );
        }
        for (final key in [
          'trip-entry-line-badge',
          'trip-exit-line-badge',
          'trip-direction-arrow',
        ]) {
          expect(
            endpoints.descendant(find.byKey(ValueKey(key))),
            findsOneWidget,
            reason: key,
          );
        }
      }

      void expectSummaryAndFields() {
        for (final label in ['未记录换乘站']) {
          expect(inDetail(label), findsNothing, reason: label);
        }
        for (final key in [
          'trip-endpoints',
          'trip-direction-arrow',
          'trip-entry-line-badge',
          'trip-exit-line-badge',
        ]) {
          expect(
            surface.descendant(find.byKey(ValueKey(key))),
            findsOneWidget,
            reason: key,
          );
        }
        for (final label in [
          '−¥4.00',
          '上海',
          '¥86.50',
          '城市轨道交通',
          card.type,
          '徐家汇',
          '陆家嘴',
          '08:07',
          '08:42',
        ]) {
          expect(inDetail(label), findsWidgets, reason: label);
        }
        final divider = surface.descendant(find.byType(Divider));
        expect(divider, findsOneWidget);
        final firstRow = surface.descendant(
          find.byValueKey('trip-detail-field-日期'),
        );
        expect(
          tester.getTopLeft(firstRow).dy - tester.getBottomLeft(divider).dy,
          greaterThan(16.0),
        );
        expect(tester.widget<Container>(firstRow).decoration, isNull);
        final texts = tester
            .widgetList<Text>(surface.descendant(find.byType(Text)))
            .map((item) => item.data)
            .whereType<String>()
            .toList();
        expect(texts.where(labels.contains), orderedEquals(labels));
        expect(texts, isNot(contains('000001234501')));
        expect(texts, contains('0000AB345602'));
        for (final extra in [
          '交易信息',
          '技术信息',
          '000987',
          '交易原码',
          '0000DEADBEEF',
          '交易时间',
        ]) {
          expect(inDetail(extra), findsNothing);
        }
        expect(texts, orderedEquals(first ??= texts));
      }

      const phone = Size(412, 892);
      const wide = Size(1200, 900);
      final handle = find.byValueKey('gallery-sheet-handle');
      // Open independently from each layout, then resize the same route in
      // both directions. The ticket behind the modal remains in the tree.
      for (final start in [phone, wide]) {
        tester.view.physicalSize = start;
        await tester.pumpAndSettle();
        await tester.ensureVisibleAndSettle(station);
        expectListTicket();
        final layout = start == phone ? 'sheet' : 'drawer';
        await capture('$source-$layout-list', ticket);
        await tester.tapAndSettle(station);
        final route = controller.navigationStack.last;
        for (final size in [
          start,
          start == phone ? wide : phone,
          const Size(1200, 480),
          start,
        ]) {
          if (tester.view.physicalSize != size) {
            tester.view.physicalSize = size;
            await tester.pumpAndSettle();
          }
          expect(controller.navigationStack.last, same(route));
          expect(surface, findsOneWidget);
          expect(handle, size == phone ? findsOneWidget : findsNothing);
          if (size != phone) {
            expect(tester.getRect(surface).right, size.width);
            expect(tester.getRect(surface).width, lessThan(size.width));
          }
          expectSummaryAndFields();
          expect(tester.takeException(), isNull);
        }
        await capture('$source-$layout', surface);
        await tester.ensureVisibleAndSettle(inDetail('0000AB345602'));
        expect(inDetail('0000AB345602').hitTestable(), findsOneWidget);
        if (archived) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(surface.descendant(find.byTooltip('关闭')));
        }
        await tester.pumpAndSettle();
        expectListTicket();
        expect(tester.takeException(), isNull);
      }
      tester.view.physicalSize = phone;
      await tester.pumpAndSettle();
    }
  });

  testWidgets('字段 JSON 仅按导入顺序列出实际字段，空值和前导零不丢失', (tester) async {
    await pumpSheet(tester, {
      'kind': 'other',
      'title': '导入记录',
      'time': '未记录',
      'sub': '',
      'fieldJson': {
        'entry_station_code': '00018',
        'terminal': '0000B2',
        'balance': null,
      },
    });
    for (final value in [
      '导入来源',
      'TrafArch 字段 JSON',
      '进入站点编码',
      '00018',
      '终端编码',
      '0000B2',
      '余额',
      '未知',
    ]) {
      expect(inDetail(value), findsOneWidget);
    }
    for (final value in [
      '交易后余额',
      '终端编号',
      '受理城市',
      '日期',
      '记录来源',
      '交易时间',
      '技术信息',
    ]) {
      expect(inDetail(value), findsNothing);
    }
  });

  testWidgets('字段导入跨断点仅列原始字段，不重建路径卡', (tester) async {
    await pumpSheet(tester, {
      'kind': 'other',
      'title': '导入行程',
      'fieldJson': {
        'entry_station': '测试甲站',
        'exit_station': '测试乙站',
        'entry_time': '11:21',
        'exit_time': '11:45',
        'terminal': '000088',
      },
    });
    final path = surface.descendant(find.byValueKey('trip-endpoints'));
    for (final size in const [
      Size(412, 892),
      Size(1200, 700),
      Size(412, 892),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(path, findsNothing);
      expect(inDetail('导入行程'), findsNothing);
      for (final value in ['测试甲站', '测试乙站', '11:21', '11:45']) {
        expect(inDetail(value), findsOneWidget);
      }
      expect(inDetail('000088'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('充值保留交易类型和时间，行旅录明细与原码只出现一次', (tester) async {
    await pumpSheet(tester, {
      'kind': 'recharge',
      'title': '充值',
      'time': '12:30:15',
      'amount': '¥10.00',
      'balanceAfter': '—',
      'source': '行旅录',
      'tuReaderDetails': const [('行旅录原值', '00003')],
      'tuReaderRaw': '000012AB',
    });
    for (final value in [
      '交易类型',
      '交易时间',
      '行旅录原值',
      '00003',
      '交易原码',
      '000012AB',
    ]) {
      expect(inDetail(value), findsOneWidget);
    }
    expect(inDetail('交通方式'), findsNothing);
    expect(
      find.byValueKey('trip-detail-field-交易后余额').descendant(find.text('未知')),
      findsOneWidget,
    );
  });

  testWidgets('行程弹层显示单次交易后余额', (tester) async {
    await pumpSheet(tester);
    expect(find.text('交易后余额'), findsOneWidget);
    expect(find.text('¥86.50'), findsOneWidget);
  });

  testWidgets('进站事件不伪造交易后余额', (tester) async {
    final event = controller.trips.firstWhere((t) => t['kind'] == 'event');
    await pumpSheet(tester, event);
    expect(find.text('交易后余额'), findsNothing);
  });

  testWidgets('半模态背景覆盖系统导航区，导航栏透明且图标按表面取色', (tester) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(bottom: 24);
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.reset);

    controller.hasRead = true;
    controller.navigate(GalleryPage.trips);
    await tester.mountAndSettle(GalleryApp(controller: controller));
    await tester.tapAndSettle(find.text('陆家嘴'));

    final surface = find.byValueKey('gallery-modal-surface');
    expect(surface, findsOneWidget);
    expect(tester.getRect(surface).bottom, tester.view.physicalSize.height);
    final fill = tester.widget<Material>(surface).color!;
    final style = SystemChrome.latestStyle!;
    expect(style.systemNavigationBarColor, Colors.transparent);
    expect(style.systemNavigationBarContrastEnforced, isFalse);
    expect(
      style.systemNavigationBarIconBrightness,
      fill.computeLuminance() < .179 ? Brightness.light : Brightness.dark,
    );
  });

  testWidgets('行程详情半模态按内容定高，短明细不留大片空白，长明细到上限才滚动', (tester) async {
    const screen = Size(412, 892);
    await pumpSheet(tester);
    final short = tester.getRect(surface);
    // 标题＋字段行＋底部安全区决定高度，不再占用固定的 82%。
    expect(short.top, greaterThan(screen.height * .25));
    expect(short.bottom, screen.height);
    expect(short.height, lessThan(screen.height * .75));
    expect(inDetail('交易金额'), findsOneWidget);

    // 放大字号后内容变高，仍按内容增长，并在 90% 上限内滚动。
    tester.useGalleryTextScale(2.2);
    await tester.pumpAndSettle();
    final tall = tester.getRect(surface);
    expect(tall.height, greaterThan(short.height));
    expect(tall.height, lessThanOrEqualTo(screen.height * .9 + .1));
  });
}
