import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_fixture.dart';

void main() {
  late GalleryController controller;

  setUp(() {
    controller = sampleGalleryController();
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
    await tester.mountAndSettle(GalleryApp(controller: controller));
  }

  final entry = find.byValueKey('annual-entry');
  Finder report() =>
      find.byValueKey('route-${controller.navigationStack.last.id}');

  testWidgets('annual summary slides at full size and reverses on return', (
    tester,
  ) async {
    await mount(tester);
    final before = tester.getRect(entry);
    await tester.tapAndPump(find.byTooltip('年度总结'));
    final page = report();
    await tester.pump(const Duration(milliseconds: 60));
    final intermediate = tester.getRect(page);
    expect(intermediate.size, const Size(412, 892));
    expect(intermediate.top, 0);
    expect(intermediate.left, inExclusiveRange(0, 412));
    expect(
      tester.getRect(entry).left,
      closeTo(before.left - .06 * (412 - intermediate.left), .01),
    );
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.annual);
    expect(tester.getRect(page), const Rect.fromLTWH(0, 0, 412, 892));
    controller.back();
    await tester.pumpFromStart(70);
    expect(tester.getRect(page).left, inExclusiveRange(0, 412));
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.home);
    expect(tester.getRect(entry), before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('predictive return cancels then commits the annual slide', (
    tester,
  ) async {
    await mount(tester);
    await tester.tapAndSettle(find.byTooltip('年度总结'));
    final page = report();
    await tester.previewBackSwipe(.4);
    expect(tester.getRect(page).left, inExclusiveRange(0, 412));
    await tester.cancelBackSwipeAndSettle();
    expect(controller.page, GalleryPage.annual);
    expect(tester.getRect(page), const Rect.fromLTWH(0, 0, 412, 892));
    await tester.previewBackSwipe(.6);
    await tester.commitBackSwipeAndSettle();
    expect(controller.page, GalleryPage.home);
    expect(page, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion opens annual summary without sliding', (
    tester,
  ) async {
    await mount(tester, reduce: true);
    await tester.tapAndPump(find.byTooltip('年度总结'));
    expect(tester.getRect(report()), const Rect.fromLTWH(0, 0, 412, 892));
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.annual);
    expect(find.text('年度足迹'), findsOneWidget);
    controller.back();
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.home);
    expect(tester.takeException(), isNull);
  });
}
