import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_back_gesture.dart';
import 'support/gallery_fixture.dart';

void main() {
  late GalleryController controller;
  final surface = find.byValueKey('gallery-modal-surface');
  final transform = find.byValueKey('gallery-trip-transform');

  Rect paintedSurface(WidgetTester tester) {
    final box = tester.renderObject<RenderBox>(transform);
    return box.paintBounds.shift(box.localToGlobal(Offset.zero));
  }

  setUp(() {
    controller = sampleGalleryController()
      ..hasRead = true
      ..navigate(GalleryPage.trips);
  });
  tearDown(() => controller.dispose());

  void showBusinessTicket({required bool foreign}) {
    controller.trips = [
      {
        ...controller.trips.first,
        'city': '北京',
        'kind': 'rail',
        'entryLine': '大兴机场线',
        'exitLine': '大兴机场线',
        'entryStation': '草桥',
        'exitStation': '大兴机场',
        'amount': '-¥50.00',
        'seatLabel': '商务座',
        'foreign': foreign,
        'isCrossCity': false,
      },
    ];
  }

  Future<void> pumpTrips(
    WidgetTester tester, {
    bool reduceMotion = false,
    Size size = const Size(412, 892),
  }) async {
    tester.useGallerySize(size);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduceMotion);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pumpTicketTransition();
  }

  Future<Uint8List> foilPixels(WidgetTester tester, Finder ticket) async {
    final layer = ticket.descendant(find.byValueKey('business-foil'));
    final boundary = tester.renderObject<RenderRepaintBoundary>(layer);
    return (await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        return bytes!.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        );
      } finally {
        image.dispose();
      }
    }))!;
  }

  testWidgets('商务座鎏金只重绘底纹，列表和展开摘要均有光泽且不移动文字', (tester) async {
    showBusinessTicket(foreign: true);
    tester.useGallerySize(const Size(412, 892));
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pump();
    final ticket = find.byValueKey('trip-vip-ticket');
    final fare = ticket.descendant(find.text('-¥50.00'));
    expect(find.byValueKey('business-foil-emblem'), findsNothing);
    final original = tester.getRect(fare);
    final before = await foilPixels(tester, ticket);
    final element = tester.element(fare);
    await tester.pump(const Duration(milliseconds: 1350));
    final moving = await foilPixels(tester, ticket);
    expect(listEquals(moving, before), isFalse);
    expect(tester.element(fare), same(element));
    expect(tester.getRect(fare), original);

    await tester.tapAndPump(ticket);
    final flying = find.byValueKey('trip-flight-ticket').descendant(ticket);
    expect(listEquals(await foilPixels(tester, flying), moving), isTrue);
    await tester.pump(GalleryMotion.sheet);
    await tester.pump();
    final summary = find.byValueKey('trip-vip-summary');
    final open = await foilPixels(tester, summary);
    await tester.pump(const Duration(milliseconds: 600));
    expect(listEquals(await foilPixels(tester, summary), open), isFalse);
    // Sample past a full cycle, including the former 4.8 s idle period.
    var previous = await foilPixels(tester, summary);
    for (var i = 0; i < 14; i++) {
      await tester.pump(GalleryMotion.businessGoldSweep ~/ 12);
      final current = await foilPixels(tester, summary);
      expect(listEquals(previous, current), isFalse, reason: 'phase $i');
      previous = current;
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续扫光跨越一轮末尾时仍在移动，无静止帧或回跳', (tester) async {
    showBusinessTicket(foreign: false);
    tester.useGallerySize(const Size(412, 892));
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pump();
    final ticket = find.byValueKey('trip-vip-ticket');
    final first = await foilPixels(tester, ticket);
    const step = Duration(milliseconds: 35);
    await tester.pump(GalleryMotion.businessGoldSweep - step);
    final before = await foilPixels(tester, ticket);
    await tester.pump(step);
    final seam = await foilPixels(tester, ticket);
    await tester.pump(step);
    final after = await foilPixels(tester, ticket);
    expect(listEquals(first, seam), isTrue);
    expect(listEquals(before, seam), isFalse);
    expect(listEquals(seam, after), isFalse);
    expect(tester.binding.hasScheduledFrame, isTrue);
  });

  testWidgets('详情黑金票滚出视口后停止定时绘制，滚回可见区域恢复', (tester) async {
    showBusinessTicket(foreign: false);
    controller.trips.single['tuReaderDetails'] = [
      for (var i = 1; i <= 28; i++) ('明细', '$i'),
    ];
    await pumpTrips(tester);
    await tester.tap(find.byValueKey('trip-vip-ticket'));
    await tester.pumpTicketTransition();
    final body = find.byStorageKey('trip-detail-scroll');
    final summary = find.byValueKey('trip-vip-summary');
    await tester.drag(body, const Offset(0, -500));
    await tester.pumpTicketTransition();
    expect(
      tester.getBottomLeft(summary).dy,
      lessThan(tester.getTopLeft(body).dy),
    );
    await tester.pump(GalleryMotion.businessGoldSweep);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.drag(body, const Offset(0, 600));
    await tester.pumpTicketTransition();
    expect(
      tester.getTopLeft(summary).dy,
      greaterThan(tester.getTopLeft(body).dy),
    );
    final idle = await foilPixels(tester, summary);
    await tester.pump(GalleryMotion.businessGoldSweep ~/ 2);
    expect(listEquals(await foilPixels(tester, summary), idle), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('鎏金在应用失去焦点时停住，恢复后续播，移除票面时停止重绘', (tester) async {
    showBusinessTicket(foreign: false);
    tester.useGallerySize(const Size(412, 892));
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pump();
    await tester.pump(GalleryMotion.businessGoldSweep ~/ 2);
    final ticket = find.byValueKey('trip-vip-ticket');
    final mid = await foilPixels(tester, ticket);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    try {
      await tester.pump(GalleryMotion.businessGoldSweep ~/ 3);
      expect(listEquals(await foilPixels(tester, ticket), mid), isTrue);
      expect(tester.binding.hasScheduledFrame, isFalse);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await tester.pump();
    expect(listEquals(await foilPixels(tester, ticket), mid), isTrue);
    await tester.pump(const Duration(milliseconds: 400));
    expect(listEquals(await foilPixels(tester, ticket), mid), isFalse);
    controller.update(() => controller.trips.single.remove('seatLabel'));
    await tester.pumpAndSettle();
    expect(find.byValueKey('business-foil'), findsNothing);
    await tester.pump(GalleryMotion.businessGoldSweep);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统减少动画和高对比模式下黑金票保持静止', (tester) async {
    showBusinessTicket(foreign: false);
    await pumpTrips(tester, reduceMotion: true);
    final ticket = find.byValueKey('trip-vip-ticket');
    for (final highContrast in [false, true]) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(
            disableAnimations: !highContrast,
            highContrast: highContrast,
          );
      await tester.pumpAndSettle();
      final still = await foilPixels(tester, ticket);
      await tester.pump(const Duration(milliseconds: 1300));
      expect(listEquals(await foilPixels(tester, ticket), still), isTrue);
      expect(tester.binding.hasScheduledFrame, isFalse);
    }
  });

  testWidgets(
    'ticket expands from its measured anchor and reverses continuously',
    (tester) async {
      await pumpTrips(tester);
      await tester.tapAndPump(find.text('陆家嘴'));
      final entry = controller.navigationStack.last;
      expect(entry.anchorId, startsWith('trip-'));
      final anchor = entry.anchor!;
      final first = paintedSurface(tester);
      expect(first.left, closeTo(anchor.left, .1));
      expect(first.top, closeTo(anchor.top, .1));
      expect(first.width, closeTo(anchor.width, .1));
      expect(first.height, closeTo(anchor.height, .1));
      expect(transform, findsOneWidget);
      final ticket = find.byValueKey('trip-flight-ticket');
      final detail = find.byValueKey('trip-flight-detail');
      expect(tester.widget<Opacity>(ticket).opacity, 1);
      expect(tester.widget<Opacity>(detail).opacity, 0);

      await tester.pump(const Duration(milliseconds: 90));
      final middle = paintedSurface(tester);
      await tester.pumpAndSettle();
      final end = paintedSurface(tester);
      expect(middle.height, greaterThan(anchor.height));
      expect(middle.height, lessThan(end.height));
      expect(end.bottom, closeTo(892, 1));
      expect(tester.takeException(), isNull);

      controller.back();
      await tester.pump();
      expect(paintedSurface(tester).height, closeTo(end.height, .1));
      await tester.pump(const Duration(milliseconds: 90));
      final reversing = paintedSurface(tester);
      expect(reversing.height, greaterThan(anchor.height));
      expect(reversing.height, lessThan(end.height));
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
      expect(find.text('陆家嘴'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final foreign in [false, true]) {
    testWidgets('黑金票从原位展开，手势取消和收起均保留席别（异地=$foreign）', (tester) async {
      showBusinessTicket(foreign: foreign);
      await pumpTrips(tester);
      final card = find.byValueKey('trip-vip-ticket');
      final summary = find.byValueKey('trip-vip-summary');
      final flight = find.byValueKey('trip-flight-ticket');
      final original = tester.getRect(card);
      await tester.tapAndPump(card);
      final id = controller.navigationStack.last.anchorId;
      final source = find.byValueKey('trip-source-$id');
      double sourceOpacity() => tester
          .widget<Opacity>(source.descendant(find.byType(Opacity)).first)
          .opacity;
      expect(paintedSurface(tester), original);
      expect(sourceOpacity(), 0);
      expect(flight.descendant(card), findsOneWidget);
      expect(flight.descendant(find.text('商务座')), findsOneWidget);
      expect(
        flight.descendant(find.text('异地用卡')),
        foreign ? findsOneWidget : findsNothing,
      );
      // Sample the overlap interval, not just the two resting surfaces.
      double summaryOpacity() => tester
          .widget<Opacity>(summary.ancestor(find.byType(Opacity)).first)
          .opacity;
      Rect movingTicket() {
        expect(sourceOpacity(), 0);
        expect(summaryOpacity(), 0);
        expect(flight.descendant(card), findsOneWidget);
        return tester.getRect(flight.descendant(card));
      }

      expect(movingTicket(), original);
      await tester.pump(const Duration(milliseconds: 50));
      final middle = movingTicket();
      await tester.pump(const Duration(milliseconds: 40));
      final opening = paintedSurface(tester);
      final later = movingTicket();
      await tester.pumpTicketTransition();
      final opened = paintedSurface(tester);
      final target = tester.getRect(summary);
      expect(summaryOpacity(), 1);
      expect(middle.height, inExclusiveRange(original.height, target.height));
      expect(later.height, inExclusiveRange(middle.height, target.height));
      expect(
        (later.center - target.center).distance,
        lessThan((middle.center - target.center).distance),
      );
      expect(opening.height, greaterThan(original.height));
      expect(opening.height, lessThan(opened.height));
      expect(summary.descendant(find.text('商务座')), findsOneWidget);
      expect(
        summary.descendant(find.text('异地用卡')),
        foreign ? findsOneWidget : findsNothing,
      );
      expect(flight, findsNothing);
      expect(sourceOpacity(), 0);

      await tester.previewBackSwipe(.4);
      expect(paintedSurface(tester).height, lessThan(opened.height));
      final reversing = movingTicket();
      final expected = Rect.lerp(target, original, .4)!;
      expect(reversing.left, closeTo(expected.left, .5));
      expect(reversing.top, closeTo(expected.top, .5));
      expect(reversing.width, closeTo(expected.width, .5));
      expect(reversing.height, closeTo(expected.height, .5));
      await sendBackGesture(tester, 'cancelBackGesture');
      await tester.pumpTicketTransition();
      expect(paintedSurface(tester), opened);
      expect(summaryOpacity(), 1);
      expect(tester.getRect(summary), target);
      expect(sourceOpacity(), 0);
      if (foreign) {
        await tester.previewBackSwipe(1);
        expect(paintedSurface(tester), original);
        expect(movingTicket(), original);
        await sendBackGesture(tester, 'commitBackGesture');
      } else {
        final handle = find.byValueKey('gallery-sheet-handle');
        await tester.drag(handle, const Offset(0, 25));
        await tester.pumpTicketTransition();
        expect(paintedSurface(tester).top, closeTo(opened.top, 1));
        await tester.drag(handle, const Offset(0, 220));
        await tester.pumpTicketTransition();
      }
      expect(transform, findsNothing);
      expect(sourceOpacity(), 1);
      expect(tester.getRect(card.hitTestable()), original);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('同日首笔、中间和末笔商务座均为独立圆角票，展开收回不变形', (tester) async {
    showBusinessTicket(foreign: false);
    final business = controller.trips.single;
    final normal = {...business, 'amount': '-¥7.00'}..remove('seatLabel');
    final card = find.byValueKey('trip-vip-ticket');
    final flying = find.byValueKey('trip-flight-ticket').descendant(card);
    BorderRadiusGeometry corners(Finder row) => tester
        .widget<ClipRRect>(row.descendant(find.byType(ClipRRect)).first)
        .borderRadius;
    await pumpTrips(tester);
    for (final index in [0, 1, 2]) {
      controller.update(
        () => controller.trips = [
          for (var i = 0; i < 3; i++) i == index ? business : {...normal},
        ],
      );
      await tester.pumpTicketTransition();
      final start = BorderRadius.circular(20);
      expect(corners(card), start);
      final origin = tester.getRect(card);
      await tester.tapAndPump(card);
      expect(corners(flying), start);
      expect(tester.getRect(flying), origin);
      await tester.pumpTicketTransition();
      await tester.previewBackSwipe(.5);
      expect(corners(flying), start);
      await sendBackGesture(tester, 'commitBackGesture');
      await tester.pumpTicketTransition();
      expect(corners(card), start);
      expect(tester.getRect(card.hitTestable()), origin);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('黑金票详情滚过票面后返回，取消保留阅读位置，点遮罩收回原票', (tester) async {
    showBusinessTicket(foreign: false);
    controller.trips.single['tuReaderDetails'] = [
      for (var i = 1; i <= 28; i++) ('明细', '$i'),
    ];
    await pumpTrips(tester);
    final card = find.byValueKey('trip-vip-ticket');
    final summary = find.byValueKey('trip-vip-summary');
    final origin = tester.getRect(card);
    await tester.tap(card);
    await tester.pumpTicketTransition();
    final body = find.byStorageKey('trip-detail-scroll');
    await tester.drag(body, const Offset(0, -480));
    await tester.pumpTicketTransition();
    final scrolled = tester.getRect(summary);
    expect(scrolled.bottom, lessThan(tester.getTopLeft(body).dy));
    await tester.previewBackSwipe(.6);
    final moving = find.byValueKey('trip-flight-ticket').descendant(card);
    expect(
      tester.getBottomLeft(moving).dy,
      greaterThan(paintedSurface(tester).top),
    );
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpTicketTransition();
    expect(tester.getRect(summary), scrolled);
    await tester.tapAt(const Offset(8, 5));
    await tester.pumpTicketTransition();
    expect(transform, findsNothing);
    expect(tester.getRect(card.hitTestable()), origin);
    expect(tester.takeException(), isNull);
  });

  testWidgets('黑金票在紧凑宽度交界处跟手移动，转为宽屏后仍能收回', (tester) async {
    showBusinessTicket(foreign: true);
    await pumpTrips(tester, size: const Size(384, 850));
    final card = find.byValueKey('trip-vip-ticket');
    final plane = find.byIcon(Icons.flight_takeoff_rounded);
    final from = tester.getCenter(plane).dx;
    await tester.tap(card);
    await tester.pumpTicketTransition();
    final to = tester
        .getCenter(find.byValueKey('trip-vip-summary').descendant(plane))
        .dx;
    await tester.previewBackSwipe(.5);
    final moving = find.byValueKey('trip-flight-ticket');
    expect(
      tester.getCenter(moving.descendant(plane)).dx,
      closeTo((from + to) / 2, 1),
    );
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpTicketTransition();
    tester.view.physicalSize = const Size(1200, 900);
    await tester.pumpTicketTransition();
    final origin = tester.getRect(card);
    await tester.previewBackSwipe(1);
    expect(tester.getRect(moving.descendant(card)), origin);
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpTicketTransition();
    expect(tester.getRect(card.hitTestable()), origin);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'drag cancellation restores and committed drag joins reverse flight',
    (tester) async {
      await pumpTrips(tester);
      await tester.tapAndSettle(find.text('陆家嘴'));
      final resting = paintedSurface(tester);
      final handle = find.byValueKey('gallery-sheet-handle');
      await tester.dragAndSettle(handle, const Offset(0, 25));
      expect(paintedSurface(tester).top, closeTo(resting.top, 1));
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveBy(const Offset(0, 200));
      await tester.pump();
      final dragged = paintedSurface(tester);
      expect(dragged.top, greaterThan(resting.top + 100));
      await gesture.up();
      await tester.pump();
      final released = paintedSurface(tester);
      expect(released.top, closeTo(dragged.top, 1));
      await tester.pump(const Duration(milliseconds: 60));
      expect(paintedSurface(tester).height, lessThan(released.height));
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('programmatic trip without source keeps the ordinary sheet', (
    tester,
  ) async {
    await pumpTrips(tester);
    controller.showOverlay(GalleryOverlay.trip, trip: controller.trips.first);
    await tester.pumpAndSettle();
    expect(transform, findsNothing);
    expect(surface, findsOneWidget);
    expect(find.text('记录来源'), findsOneWidget);
    controller.back();
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('same-day ticket instances use distinct transition identities', (
    tester,
  ) async {
    await pumpTrips(tester);
    final ids = tester
        .widgetList<Widget>(
          find.byWidgetPredicate(
            (widget) =>
                widget.key is ValueKey<String> &&
                (widget.key! as ValueKey<String>).value.startsWith(
                  'trip-source-',
                ),
          ),
        )
        .map((widget) => (widget.key! as ValueKey<String>).value)
        .toList();
    expect(ids, isNotEmpty);
    expect(ids.where((id) => id.endsWith('-1-0')), hasLength(1));
    expect(ids.where((id) => id.endsWith('-1-1')), hasLength(1));
    expect(ids.toSet(), hasLength(ids.length));
  });

  testWidgets(
    'predictive popup return cancels and commits from current progress',
    (tester) async {
      await pumpTrips(tester);
      await tester.tapAndSettle(find.text('陆家嘴'));
      final resting = paintedSurface(tester);
      await tester.previewBackSwipe(.35);
      final preview = paintedSurface(tester);
      expect(preview.height, lessThan(resting.height));
      await tester.cancelBackSwipeAndSettle();
      expect(controller.overlay, GalleryOverlay.trip);
      expect(paintedSurface(tester).height, closeTo(resting.height, 1));

      await tester.previewBackSwipe(.4);
      await tester.commitBackSwipeAndSettle();
      expect(controller.overlay, isNull);
      expect(surface, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('predictive return at its endpoint keeps the ticket visible', (
    tester,
  ) async {
    await pumpTrips(tester);
    await tester.tapAndSettle(find.text('陆家嘴'));
    final entry = controller.navigationStack.last;
    final source = find.byValueKey('trip-source-${entry.anchorId}');
    double sourceOpacity() => tester
        .widget<Opacity>(source.descendant(find.byType(Opacity)).first)
        .opacity;

    await tester.previewBackSwipe(1);
    expect(paintedSurface(tester), entry.anchor);
    expect(sourceOpacity(), 0);
    await tester.cancelBackSwipeAndSettle();
    expect(controller.overlay, GalleryOverlay.trip);
    expect(sourceOpacity(), 0);

    await tester.previewBackSwipe(1);
    await sendBackGesture(tester, 'commitBackGesture');
    expect(transform, findsNothing);
    expect(sourceOpacity(), 1);
    expect(source.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final startWide in [true, false]) {
    testWidgets('行程详情跨宽度切换后收起，转场结束前只显示一张票据（宽屏开始=$startWide）', (tester) async {
      const wide = Size(1200, 900);
      const phone = Size(412, 892);
      await pumpTrips(tester, size: startWide ? wide : phone);
      await tester.tapAndSettle(find.text('陆家嘴').last);
      final id = controller.navigationStack.last.anchorId;
      final source = find.byValueKey('trip-source-$id');
      double opacity() => tester
          .widget<Opacity>(source.descendant(find.byType(Opacity)).first)
          .opacity;

      expect(opacity(), 0);
      tester.view.physicalSize = startWide ? phone : wide;
      await tester.pumpAndSettle();
      expect(opacity(), 0);
      await tester.tapAndPump(
        surface.descendant(find.byTooltip('关闭')),
        advanceMs: 190,
      );
      expect(find.byValueKey('trip-flight-ticket'), findsOneWidget);
      expect(opacity(), 0);
      await tester.pumpAndSettle();
      expect(opacity(), 1);
      expect(source.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('缩窗回收原票据再放大重建，详情收起前仍只显示一张票据', (tester) async {
    const tall = Size(412, 1500);
    final first = controller.trips.first;
    controller.trips = [
      for (var i = 0; i < 10; i++) {...first, 'exitStation': '终点$i'},
    ];
    await pumpTrips(tester, size: tall);
    await tester.tapAndSettle(find.text('终点6'));
    final id = controller.navigationStack.last.anchorId;
    final source = find.byValueKey('trip-source-$id');
    final original = tester.element(source);
    tester.view.physicalSize = const Size(412, 440);
    await tester.pumpAndSettle();
    expect(source, findsNothing);
    // The drawer takes over while the list no longer has this row.
    tester.view.physicalSize = const Size(1200, 500);
    await tester.pumpAndSettle();
    expect(source, findsNothing);
    tester.view.physicalSize = const Size(1200, 1500);
    await tester.pumpAndSettle();
    expect(tester.element(source), isNot(same(original)));
    double opacity() => tester
        .widget<Opacity>(source.descendant(find.byType(Opacity)).first)
        .opacity;
    expect(opacity(), 0);
    await tester.tapAndPump(
      surface.descendant(find.byTooltip('关闭')),
      advanceMs: 190,
    );
    expect(find.byValueKey('trip-flight-ticket'), findsOneWidget);
    expect(opacity(), 0);
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    expect(source.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide drawer uses the same measured container flight', (
    tester,
  ) async {
    await pumpTrips(tester, size: const Size(1200, 900));
    await tester.tapAndPump(find.text('陆家嘴').last);
    final anchor = controller.navigationStack.last.anchor!;
    expect(paintedSurface(tester).top, closeTo(anchor.top, .1));
    expect(paintedSurface(tester).height, closeTo(anchor.height, .1));
    await tester.pumpAndSettle();
    expect(paintedSurface(tester).right, closeTo(1200, 1));
    expect(paintedSurface(tester).height, greaterThan(anchor.height));
    controller.back();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reduced motion fades at the final bounds without geometry flight',
    (tester) async {
      await pumpTrips(tester, reduceMotion: true);
      await tester.tapAndPump(find.text('陆家嘴'));
      final first = tester.getRect(surface);
      expect(transform, findsNothing);
      await tester.pumpAndSettle();
      expect(tester.getRect(surface), first);
      controller.back();
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('宽屏黑金票在减弱动效时直接显示抽屉摘要', (tester) async {
    showBusinessTicket(foreign: true);
    await pumpTrips(tester, reduceMotion: true, size: const Size(1200, 900));
    final ticket = find.byValueKey('trip-vip-ticket');
    await tester.tapAndPump(ticket);
    final initial = tester.getRect(surface);
    expect(transform, findsNothing);
    await tester.pumpAndSettle();
    expect(tester.getRect(surface), initial);
    expect(initial.right, closeTo(1200, 1));
    expect(find.byValueKey('trip-vip-summary'), findsOneWidget);
    controller.back();
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
    expect(ticket.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
