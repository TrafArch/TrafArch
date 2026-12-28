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

  setUp(() {
    controller = GalleryController(
      GalleryData(
        jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
            as GalleryRecord,
      ),
    );
  });
  tearDown(() => controller.dispose());

  Future<void> mount(WidgetTester tester, {bool reduce = false}) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduce);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pumpAndSettle();
  }

  final entry = find.byKey(const ValueKey('annual-entry'));
  final flight = find.byKey(const ValueKey('annual-page-flight'));

  testWidgets(
    'annual summary flies from the home button and reverses on return',
    (tester) async {
      await mount(tester);
      final before = tester.getRect(entry);
      await tester.tap(find.byTooltip('年度总结'));
      await tester.pump();
      expect(tester.getRect(flight), before);
      await tester.pump(const Duration(milliseconds: 60));
      expect(flight, findsOneWidget);
      final intermediate = tester.getRect(flight);
      expect(intermediate.width, greaterThan(before.width));
      expect(intermediate.height, greaterThan(before.height));
      final source = find.byKey(const ValueKey('annual-flight-source'));
      final detail = find.byKey(const ValueKey('annual-flight-detail'));
      expect(tester.widget<Opacity>(source).opacity, inExclusiveRange(0, 1));
      expect(tester.widget<Opacity>(detail).opacity, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(controller.page, GalleryPage.annual);
      expect(tester.getRect(flight), const Rect.fromLTWH(0, 0, 412, 892));
      expect(source, findsNothing);
      controller.back();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(flight, findsOneWidget);
      await tester.pumpAndSettle();
      expect(controller.page, GalleryPage.home);
      expect(tester.getRect(entry), before);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('predictive return cancels then commits the annual flight', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.byTooltip('年度总结'));
    await tester.pumpAndSettle();
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .4);
    expect(flight, findsOneWidget);
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.annual);
    expect(tester.getRect(flight), const Rect.fromLTWH(0, 0, 412, 892));
    expect(find.byKey(const ValueKey('annual-flight-scrim')), findsNothing);
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .6);
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.home);
    expect(flight, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion opens annual summary without a geometry flight', (
    tester,
  ) async {
    await mount(tester, reduce: true);
    await tester.tap(find.byTooltip('年度总结'));
    await tester.pump();
    expect(flight, findsNothing);
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.annual);
    expect(find.text('年度足迹'), findsOneWidget);
    controller.back();
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.home);
    expect(tester.takeException(), isNull);
  });
}
