import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_fixture.dart';
import 'support/gallery_scroll.dart';

void main() {
  late GalleryController c;
  setUp(() {
    c = sampleGalleryController();
    c.monet = false;
    c.openCard(c.current);
  });
  tearDown(() => c.dispose());

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 1000);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.mountAndSettle(GalleryApp(controller: c));
  }

  testWidgets('landscape calendar can confirm a date without overflow', (
    tester,
  ) async {
    c.detailTab = 1;
    await mount(tester);
    await tester.tapAndSettle(find.byValueKey('spending-period-custom'));
    tester.view.physicalSize = const Size(800, 360);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final confirm = find.byValueKey('range-confirm');
    await tester.ensureVisibleAndSettle(confirm);
    await tester.tapAndSettle(confirm);
    expect(find.byValueKey('spending-range-dialog'), findsNothing);
  });

  testWidgets(
    'card contracts continuously and keeps the selector and all capsule fields',
    (tester) async {
      final sample = c.trips.first;
      c.trips.addAll(
        List.generate(30, (index) => {...sample, 'entryStation': '站点 $index'}),
      );
      await mount(tester);
      expect(find.textContaining('上次读取'), findsNothing);
      final face = find.byValueKey('detail-card-face-shanghai');
      final tabs = find.byValueKey('segments-detail-tabs-indicator');
      final faceElement = tester.element(face);
      final tabsElement = tester.element(tabs);
      final faceTitleElement = tester.element(
        find.byValueKey('face-title-shanghai'),
      );
      final expanded = tester.getRect(face);
      final scroll = tester.state<ScrollableState>(galleryVerticalScroll());
      var previousHeight = expanded.height;
      for (final offset in [20.0, 60.0, 120.0, 220.0, 360.0]) {
        scroll.position.jumpTo(offset);
        await tester.pump();
        final rect = tester.getRect(face);
        expect(rect.top, closeTo(expanded.top, .1));
        expect(rect.height, lessThanOrEqualTo(previousHeight));
        previousHeight = rect.height;
        expect(tester.element(face), same(faceElement));
        expect(tester.element(tabs), same(tabsElement));
        expect(
          tester.element(find.byValueKey('face-title-shanghai')),
          same(faceTitleElement),
        );
        expect(find.text('最近交易').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      expect(tester.getSize(face).height, lessThan(80));
      // 收缩后卡面完全收起，身份信息（卡名 · 尾号）融入顶部导航。
      expect(
        find.text('${c.current.name} · ${c.current.tail}'),
        findsOneWidget,
      );
      scroll.position.jumpTo(60);
      await tester.pump();
      expect(tester.getSize(face).height, greaterThan(previousHeight));
      expect(tester.element(face), same(faceElement));
      expect(
        tester.element(find.byValueKey('face-title-shanghai')),
        same(faceTitleElement),
      );
    },
  );

  testWidgets(
    'statistics defaults to all history and date navigation survives tab switches',
    (tester) async {
      c.detailTab = 1;
      await mount(tester);
      expect(find.text('消费统计'), findsOneWidget);
      expect(find.text('本周消费'), findsNothing);
      Color periodColor(String name) =>
          (tester
                      .widget<Container>(
                        find.byValueKey('spending-period-$name'),
                      )
                      .decoration!
                  as BoxDecoration)
              .color!;
      final tokens = Theme.of(
        tester.element(find.byValueKey('spending-periods')),
      ).extension<GalleryTokens>()!;
      expect(periodColor('all'), tokens.tone);
      expect(periodColor('week'), isNot(tokens.tone));
      final tops = [
        for (final name in ['all', 'week', 'month', 'year', 'custom'])
          tester.rectByValueKey('spending-period-$name').top,
      ];
      expect(tops.every((top) => (top - tops.first).abs() < .1), isTrue);
      expect(
        find
            .byValueKey('spending-periods')
            .descendant(find.byIcon(Icons.check)),
        findsNothing,
      );
      final overview = find.byValueKey('spending-overview');
      expect(overview.descendant(find.text('¥14.00')), findsOneWidget);
      expect(overview.descendant(find.text('5 次')), findsOneWidget);
      await tester.tapAndSettle(find.byValueKey('spending-period-month'));
      expect(find.text('2026-10-01 ～ 2026-10-31'), findsOneWidget);
      await tester.tapAndSettle(find.byTooltip('上一时段'));
      expect(find.text('2026-09-01 ～ 2026-09-30'), findsOneWidget);
      c.update(() => c.detailTab = 2);
      await tester.pumpAndSettle();
      c.update(() => c.detailTab = 1);
      await tester.pumpAndSettle();
      expect(find.text('2026-09-01 ～ 2026-09-30'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('spending keeps summaries but not individual transactions', (
    tester,
  ) async {
    const transactionTitle = '回归测试单笔扣款';
    final cardId = c.current.id;
    c.liveLedgers = {
      cardId: [
        {
          'kind': 'other',
          'title': transactionTitle,
          'amount': '−¥3.21',
          'date': '10月26日',
          'isoDate': '2026-10-26',
          'time': '10:04',
        },
      ],
    };
    c.detailTab = 1;
    await mount(tester);

    final overview = find.byValueKey('spending-overview');
    final categoryEnd = find.text('总开销');
    final scrollable = galleryVerticalScroll();
    Future<void> expectNoDetails() async {
      void expectAbsent() {
        for (final label in [
          '消费明细',
          '暂无消费记录',
          '0 笔',
          '1 笔',
          transactionTitle,
        ]) {
          expect(find.text(label), findsNothing);
        }
      }

      expectAbsent();
      await tester.scrollUntilVisible(categoryEnd, 120, scrollable: scrollable);
      await tester.pumpAndSettle();
      expect(categoryEnd, findsOneWidget);
      expect(find.textContaining('仅统计本卡已保留且币种明确的扣款'), findsNothing);
      expectAbsent();
      tester.state<ScrollableState>(scrollable).position.jumpTo(0);
      await tester.pumpAndSettle();
    }

    expect(overview.descendant(find.text('¥3.21')), findsWidgets);
    expect(find.text('消费趋势'), findsOneWidget);
    expect(find.byValueKey('spending-bar-0'), findsOneWidget);
    expect(find.text('分类开销'), findsOneWidget);
    await expectNoDetails();
    await tester.scrollUntilVisible(
      find.text('其他'),
      120,
      scrollable: scrollable,
    );
    expect(find.text('轨道交通'), findsOneWidget);
    expect(find.text('公共汽电车'), findsOneWidget);
    expect(find.text('其他'), findsOneWidget);

    await tester.tapAndSettle(find.text('最近交易'));
    expect(find.text(transactionTitle), findsOneWidget);

    c.update(() => c.liveLedgers = {cardId: []});
    await tester.tapAndSettle(find.text('消费统计'));
    expect(overview.descendant(find.text('¥0.00')), findsOneWidget);
    expect(find.text('暂无可绘制的日期记录'), findsOneWidget);
    expect(find.text('分类开销'), findsOneWidget);
    await expectNoDetails();
    expect(tester.takeException(), isNull);
  });

  testWidgets('recent transactions join consecutive rows for the same date', (
    tester,
  ) async {
    c.liveLedgers = {
      c.current.id: [
        for (final (day, title) in [
          (26, '同日第一笔'),
          (26, '同日第二笔'),
          (25, '前一日交易'),
        ])
          {
            'kind': 'other',
            'title': title,
            'amount': '−¥1.00',
            'date': '10月$day日',
            'isoDate': '2026-10-$day',
            'time': '10:04',
          },
      ],
    };
    await mount(tester);
    expect(find.byValueKey('trip-date-10月26日'), findsOneWidget);
    final sameDayDividers = find.byWidgetPredicate(
      (widget) => widget is Divider && widget.height == 1,
    );
    expect(sameDayDividers, findsOneWidget);
    expect(
      tester.getTopLeft(sameDayDividers).dy,
      inExclusiveRange(
        tester.getBottomLeft(find.text('同日第一笔')).dy,
        tester.getTopLeft(find.text('同日第二笔')).dy,
      ),
    );
    expect(find.byValueKey('trip-date-10月25日'), findsOneWidget);
  });

  testWidgets('同日普通票与黑金票共用一组圆角，每两笔之间仅一条分隔线', (tester) async {
    c.liveLedgers = {
      c.current.id: [
        for (final (from, business) in [
          ('北京站', false),
          ('沙河', false),
          ('草桥', true),
          ('大兴机场', true),
          ('西直门', false),
        ])
          {
            'kind': 'rail',
            'city': '北京',
            'title': business ? '地铁 大兴机场线' : '地铁 2号线',
            'entryStation': from,
            'exitStation': '终点',
            'entryTime': '12:37',
            'exitTime': '14:55',
            'amount': business ? '-¥50.00' : '-¥7.00',
            if (business) 'seatLabel': '商务座',
            'date': '10月23日',
            'isoDate': '2026-10-23',
          },
      ],
    };
    await mount(tester);
    tester.view.physicalSize = const Size(412, 1450);
    await tester.pumpAndSettle();
    expect(find.byValueKey('trip-date-10月23日'), findsOneWidget);
    final divider = find.byWidgetPredicate(
      (w) => w is Divider && w.height == 1,
    );
    expect(divider, findsNWidgets(4));
    expect(find.byValueKey('trip-vip-ticket'), findsNWidgets(2));
    final panel = find.byWidgetPredicate(
      (w) =>
          w is Material &&
          w.borderRadius != null &&
          w.clipBehavior == Clip.antiAlias,
    );
    const stops = ['北京站', '沙河', '草桥', '大兴机场', '西直门'];
    Rect? prior;
    for (final (index, stop) in stops.indexed) {
      final row = find.text(stop).ancestor(panel).first;
      final rect = tester.getRect(row);
      expect(
        tester.widget<Material>(row).borderRadius,
        BorderRadius.vertical(
          top: index == 0 ? const Radius.circular(24) : Radius.zero,
          bottom: index == stops.length - 1
              ? const Radius.circular(24)
              : Radius.zero,
        ),
      );
      expect(
        row.descendant(divider),
        index == 0 ? findsNothing : findsOneWidget,
      );
      if (prior != null) {
        expect(rect.top, closeTo(prior.bottom, .01));
        expect(rect.left, prior.left);
        expect(rect.right, prior.right);
      }
      prior = rect;
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'spending period controls stay fully visible as the face closes',
    (tester) async {
      c.detailTab = 1;
      await mount(tester);
      final header = find.byValueKey('detail-pinned-header');
      final periods = find.byValueKey('spending-periods');
      final scroll = galleryVerticalScroll();
      final position = tester.state<ScrollableState>(scroll).position;
      expect(tester.getRect(header).left, tester.getRect(scroll).left);
      expect(tester.getRect(header).right, tester.getRect(scroll).right);
      expect(header.descendant(periods), findsOneWidget);
      final original = tester.element(periods);
      for (final offset in [100.0, 230.0, 270.0, 350.0]) {
        position.jumpTo(offset.clamp(0, position.maxScrollExtent).toDouble());
        await tester.pump();
        expect(tester.element(periods), same(original));
        expect(tester.getRect(periods).bottom, tester.getRect(header).bottom);
        expect(
          find.byValueKey('spending-period-week').hitTestable(),
          findsOneWidget,
        );
      }
      expect(position.pixels, greaterThan(0));
      expect(
        find.text('${c.current.name} · ${c.current.tail}').hitTestable(),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'custom date picker cancels without changes and applies both inclusive dates',
    (tester) async {
      c.detailTab = 1;
      final original = jsonEncode(c.trips);
      await mount(tester);
      await tester.tapAndSettle(find.byValueKey('spending-period-custom'));
      final picker = find.byValueKey('spending-range-dialog');
      expect(picker, findsOneWidget);
      await tester.tapAndSettle(find.byValueKey('range-cancel'));
      expect(find.text('全部已保留记录'), findsOneWidget);
      await tester.tapAndSettle(find.byValueKey('spending-period-custom'));
      await tester.tapAndPump(find.byValueKey('range-day-2026-10-26'));
      await tester.tapAndPump(find.byValueKey('range-day-2026-10-27'));
      await tester.tapAndSettle(find.byValueKey('range-confirm'));
      expect(picker, findsNothing);
      expect(find.text('2026-10-26 ～ 2026-10-27'), findsOneWidget);
      final overview = find.byValueKey('spending-overview');
      expect(overview.descendant(find.text('¥12.00')), findsOneWidget);
      expect(overview.descendant(find.text('4 次')), findsOneWidget);
      expect(jsonEncode(c.trips), original);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'card information shows card fields without raw actions or duplicate management buttons',
    (tester) async {
      c.detailTab = 2;
      await mount(tester);
      await tester.scrollGalleryTo(find.text('协议'), 150);
      await tester.pumpAndSettle();
      expect(find.text('完整卡号'), findsOneWidget);
      expect(find.text('原始数据'), findsNothing);
      for (final label in ['复制原始数据', '原始数据反馈预览']) {
        expect(find.byTooltip(label), findsNothing);
      }
      for (final label in ['重命名', '更换卡面', '导出记录', '删除本卡']) {
        expect(find.text(label), findsNothing);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'detail and statistics fit narrow windows and system font scaling',
    (tester) async {
      await mount(tester);
      for (final width in [240.0, 320.0, 412.0]) {
        for (final scale in [1.0, 2.0]) {
          tester.view.physicalSize = Size(width, 1000);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          for (final tab in [0, 1, 2]) {
            c.update(() => c.detailTab = tab);
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: '$width $scale $tab',
            );
          }
        }
      }
    },
  );

  testWidgets(
    'custom image fills the expanded face and collapse keeps a neutral identity nav',
    (tester) async {
      Future<ui.Image> image(Color color) async {
        final recorder = ui.PictureRecorder();
        Canvas(
          recorder,
        ).drawRect(const Rect.fromLTWH(0, 0, 16, 16), Paint()..color = color);
        final picture = recorder.endRecording();
        final result = await picture.toImage(16, 16);
        picture.dispose();
        return result;
      }

      Future<void> setImage(Color color) async {
        await tester.runAsync(() async {
          final bitmap = await image(color);
          final data = (await bitmap.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          bitmap.dispose();
          c.update(() => c.current.image = data.buffer.asUint8List());
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 250));
        });
        await tester.pumpAndSettle();
      }

      await mount(tester);
      final sample = c.trips.first;
      c.trips.addAll(
        List.generate(30, (index) => {...sample, 'entryStation': '站点 $index'}),
      );
      c.update(() {});
      await tester.pumpAndSettle();
      MemoryImage? faceImage() {
        final images = find
            .byValueKey('card-face-shanghai')
            .descendant(find.byType(Image));
        return tester
            .widgetList<Image>(images)
            .map((image) => image.image)
            .whereType<MemoryImage>()
            .firstOrNull;
      }

      expect(faceImage(), isNull);
      await setImage(Colors.red);
      final red = faceImage();
      expect(red, isNotNull);
      await setImage(Colors.green);
      expect(faceImage(), isNot(red));
      final scroll = tester.state<ScrollableState>(galleryVerticalScroll());
      scroll.position.jumpTo(350);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byValueKey('detail-card-face-shanghai')).height,
        lessThan(80),
      );
      expect(
        find.text('${c.current.name} · ${c.current.tail}'),
        findsOneWidget,
      );
      c.update(() => c.themeMode = ThemeMode.dark);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
