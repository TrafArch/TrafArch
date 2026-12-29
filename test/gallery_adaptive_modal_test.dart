import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_capture.dart';
import 'support/gallery_fixture.dart';

void main() {
  late GalleryController controller;
  final surface = find.byValueKey('gallery-modal-surface');
  final rail = find.byValueKey('gallery-navigation');
  final handle = find.byValueKey('gallery-sheet-handle');
  final longLicense = LicenseEntryWithLineBreaks(
    ['adaptive-modal-test'],
    List.generate(150, (index) => 'MIT License paragraph $index').join('\n\n'),
  );

  setUp(() {
    controller = sampleGalleryController()..monet = false;
  });
  tearDown(() => controller.dispose());

  Future<void> mount(
    WidgetTester tester, {
    bool reduced = false,
    GlobalKey? boundary,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final app = GalleryApp(controller: controller);
    await tester.mountAndSettle(
      boundary == null ? app : RepaintBoundary(key: boundary, child: app),
    );
  }

  testWidgets(
    'drawer preserves rail, route and scroll through window changes',
    (tester) async {
      await mount(tester);
      controller.navigate(GalleryPage.settings);
      await tester.pumpAndSettle();
      final railBounds = tester.getRect(rail);
      controller.showLicense(longLicense);
      await tester.pumpAndSettle();

      expect(handle, findsNothing);
      final wide = tester.getRect(surface);
      expect(wide.right, 1200);
      expect(wide.width, 500);
      expect(tester.getRect(rail), railBounds);
      final body = surface.descendant(find.byType(Scrollable)).first;
      final scrolling = tester.state<ScrollableState>(body);
      scrolling.position.jumpTo(350);
      await tester.pumpAndSettle();
      final entry = controller.navigationStack.last;

      tester.view.physicalSize = const Size(920, 900);
      await tester.pumpFromStart(100);
      final resizing = tester.getSize(surface).width;
      expect(resizing, inExclusiveRange(466.4, 500));
      await tester.pumpAndSettle();
      expect(tester.getSize(surface).width, closeTo(466.4, .1));

      tester.view.physicalSize = const Size(839, 900);
      await tester.pumpAndSettle();
      expect(handle, findsOneWidget);
      tester.view.physicalSize = const Size(480, 820);
      await tester.pumpAndSettle();
      expect(handle, findsOneWidget);
      expect(tester.getRect(surface).bottom, 820);
      expect(tester.state<ScrollableState>(body), same(scrolling));
      expect(scrolling.position.pixels, closeTo(350, .1));
      expect(controller.navigationStack.last, same(entry));

      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();
      expect(tester.getRect(surface), wide);
      expect(tester.state<ScrollableState>(body), same(scrolling));
      expect(scrolling.position.pixels, closeTo(350, .1));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(controller.overlay, isNull);
      expect(controller.page, GalleryPage.settings);
    },
  );

  testWidgets('drawer slides sideways with reversible predictive back', (
    tester,
  ) async {
    await mount(tester);
    controller.showOverlay(GalleryOverlay.contributors);
    await tester.pumpFromStart(80);
    final entering = tester.getRect(surface);
    await tester.pumpAndSettle();
    final open = tester.getRect(surface);
    expect(entering.left, greaterThan(open.left));
    expect(entering.top, open.top);
    expect(open.width, 340);
    expect(open.overlaps(tester.getRect(rail)), isFalse);

    await tester.previewBackSwipe(.5);
    expect(tester.getRect(surface).left, closeTo(open.left + 170, .1));
    await tester.cancelBackSwipeAndSettle();
    expect(tester.getRect(surface), open);

    await tester.previewBackSwipe(.5);
    await tester.commitBackSwipeAndSettle();
    expect(surface, findsNothing);
    expect(controller.overlay, isNull);
  });

  testWidgets('reduced motion shows the drawer at its final position', (
    tester,
  ) async {
    await mount(tester, reduced: true);
    controller.showOverlay(GalleryOverlay.contributors);
    await tester.pumpFromStart(30);
    final entering = tester.getRect(surface);
    await tester.pumpAndSettle();
    expect(tester.getRect(surface), entering);
    await tester.tapAt(const Offset(500, 450));
    await tester.pumpAndSettle();
    expect(surface, findsNothing);
  });

  final captureDir = Platform.environment['GALLERY_ADAPTIVE_CAPTURE_DIR'];
  if (captureDir != null) {
    final recordFrame = galleryFrameRecorder(captureDir);
    testWidgets('capture adaptive modal and expanded rail', (tester) async {
      await prepareGalleryCapture(tester, outputDirectory: captureDir);
      final boundary = GlobalKey();
      await mount(tester, boundary: boundary);
      await tester.tapAndSettle(find.byValueKey('gallery-rail-toggle'));
      await recordFrame(tester, boundary, 'expanded-rail');
      controller.navigate(GalleryPage.trips);
      controller.showOverlay(GalleryOverlay.trip, trip: controller.trips.first);
      await tester.pumpAndSettle();
      await recordFrame(tester, boundary, 'trip-drawer');
      tester.view.physicalSize = const Size(412, 892);
      await tester.pumpAndSettle();
      await recordFrame(tester, boundary, 'trip-sheet');
      expect(tester.takeException(), isNull);
    });
  }
}
