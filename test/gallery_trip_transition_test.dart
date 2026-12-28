import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';

import 'support/gallery_back_gesture.dart';

void main() {
  late GalleryController controller;
  final surface = find.byKey(const ValueKey('gallery-modal-surface'));
  final transform = find.byKey(const ValueKey('gallery-trip-transform'));

  Rect paintedSurface(WidgetTester tester) {
    final box = tester.renderObject<RenderBox>(transform);
    return box.paintBounds.shift(box.localToGlobal(Offset.zero));
  }

  setUp(() {
    controller =
        GalleryController(
            GalleryData(
              jsonDecode(
                File('assets/gallery/fixtures.json').readAsStringSync(),
              ) as GalleryRecord,
            ),
          )
          ..hasRead = true
          ..navigate(GalleryPage.trips);
  });
  tearDown(() => controller.dispose());

  Future<void> pumpTrips(
    WidgetTester tester, {
    bool reduceMotion = false,
    Size size = const Size(412, 892),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduceMotion);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'ticket expands from its measured anchor and reverses continuously',
    (tester) async {
      await pumpTrips(tester);
      await tester.tap(find.text('陆家嘴'));
      await tester.pump();
      final entry = controller.navigationStack.last;
      expect(entry.anchorId, startsWith('trip-'));
      final anchor = entry.anchor!;
      final first = paintedSurface(tester);
      expect(first.left, closeTo(anchor.left, .1));
      expect(first.top, closeTo(anchor.top, .1));
      expect(first.width, closeTo(anchor.width, .1));
      expect(first.height, closeTo(anchor.height, .1));
      expect(transform, findsOneWidget);
      final ticket = find.byKey(const ValueKey('trip-flight-ticket'));
      final detail = find.byKey(const ValueKey('trip-flight-detail'));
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

  testWidgets(
    'drag cancellation restores and committed drag joins reverse flight',
    (tester) async {
      await pumpTrips(tester);
      await tester.tap(find.text('陆家嘴'));
      await tester.pumpAndSettle();
      final resting = paintedSurface(tester);
      final handle = find.byKey(const ValueKey('gallery-sheet-handle'));
      await tester.drag(handle, const Offset(0, 25));
      await tester.pumpAndSettle();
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
      await tester.tap(find.text('陆家嘴'));
      await tester.pumpAndSettle();
      final resting = paintedSurface(tester);
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .35);
      final preview = paintedSurface(tester);
      expect(preview.height, lessThan(resting.height));
      await sendBackGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(controller.overlay, GalleryOverlay.trip);
      expect(paintedSurface(tester).height, closeTo(resting.height, 1));

      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .4);
      await sendBackGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(controller.overlay, isNull);
      expect(surface, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('predictive return at its endpoint keeps the ticket visible', (
    tester,
  ) async {
    await pumpTrips(tester);
    await tester.tap(find.text('陆家嘴'));
    await tester.pumpAndSettle();
    final entry = controller.navigationStack.last;
    final source = find.byKey(ValueKey('trip-source-${entry.anchorId}'));
    double sourceOpacity() => tester
        .widget<Opacity>(
          find.descendant(of: source, matching: find.byType(Opacity)).first,
        )
        .opacity;

    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', 1);
    expect(paintedSurface(tester), entry.anchor);
    expect(sourceOpacity(), 0);
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(controller.overlay, GalleryOverlay.trip);
    expect(sourceOpacity(), 0);

    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', 1);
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
      await tester.tap(find.text('陆家嘴').last);
      await tester.pumpAndSettle();
      final id = controller.navigationStack.last.anchorId;
      final source = find.byKey(ValueKey('trip-source-$id'));
      double opacity() => tester
          .widget<Opacity>(
            find.descendant(of: source, matching: find.byType(Opacity)).first,
          )
          .opacity;

      expect(opacity(), 0);
      tester.view.physicalSize = startWide ? phone : wide;
      await tester.pumpAndSettle();
      expect(opacity(), 0);
      await tester.tap(
        find.descendant(of: surface, matching: find.byTooltip('关闭')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 190));
      expect(find.byKey(const ValueKey('trip-flight-ticket')), findsOneWidget);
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
    await tester.tap(find.text('终点6'));
    await tester.pumpAndSettle();
    final id = controller.navigationStack.last.anchorId;
    final source = find.byKey(ValueKey('trip-source-$id'));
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
        .widget<Opacity>(
          find.descendant(of: source, matching: find.byType(Opacity)).first,
        )
        .opacity;
    expect(opacity(), 0);
    await tester.tap(
      find.descendant(of: surface, matching: find.byTooltip('关闭')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 190));
    expect(find.byKey(const ValueKey('trip-flight-ticket')), findsOneWidget);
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
    await tester.tap(find.text('陆家嘴').last);
    await tester.pump();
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
      await tester.tap(find.text('陆家嘴'));
      await tester.pump();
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
}
