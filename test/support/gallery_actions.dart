import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gallery_back_gesture.dart';
import 'gallery_scroll.dart';

/// Keep a single-frame pump distinct from waiting for the route to settle.
/// Tests sampling an animation depend on that first frame and its timestamp.
extension GalleryActions on WidgetTester {
  /// A visible gold ticket runs continuously. Advance the finite route and
  /// gesture animations without waiting for the decorative ticker to stop.
  Future<void> pumpTicketTransition() async {
    await pump();
    await pump(const Duration(milliseconds: 450));
    await pump();
  }

  Future<void> tapAndSettle(Finder target) async {
    await tap(target);
    await pumpAndSettle();
  }

  Future<void> tapAndPump(Finder target, {int? advanceMs}) async {
    await tap(target);
    await pump();
    if (advanceMs != null) await pump(Duration(milliseconds: advanceMs));
  }

  Future<void> mountAndSettle(Widget widget) async {
    await pumpWidget(widget);
    await pumpAndSettle();
  }

  Future<void> ensureVisibleAndSettle(Finder target) async {
    await ensureVisible(target);
    await pumpAndSettle();
  }

  Future<void> enterFaceHex(String color) async {
    final input = find.byKey(const ValueKey('face-color-hex'));
    await ensureVisibleAndSettle(input);
    await enterText(input, color);
    await pumpAndSettle();
  }

  Future<void> applyFaceHex(String color) async {
    await enterFaceHex(color);
    await ensureVisibleAndSettle(find.text('完成'));
    await tapAndSettle(find.text('完成'));
  }

  Future<void> dragAndSettle(Finder target, Offset offset) async {
    await drag(target, offset);
    await pumpAndSettle();
  }

  Future<void> popAndSettle() async {
    await binding.handlePopRoute();
    await pumpAndSettle();
  }

  /// Establish the start frame, then sample exactly [milliseconds] later.
  Future<void> pumpFromStart(int milliseconds) async {
    await pump();
    await pump(Duration(milliseconds: milliseconds));
  }

  /// Search the page's vertical list even when it contains nested carousels.
  Future<void> scrollGalleryTo(Finder target, double delta, {Finder? within}) =>
      scrollUntilVisible(
        target,
        delta,
        scrollable: galleryVerticalScroll(within: within),
      );

  /// Keep the preview, cancellation and commit independently observable.
  Future<void> previewBackSwipe(double progress) async {
    await sendBackGesture(this, 'startBackGesture');
    await sendBackGesture(this, 'updateBackGestureProgress', progress);
  }

  Future<void> cancelBackSwipeAndSettle() async {
    await sendBackGesture(this, 'cancelBackGesture');
    await pumpAndSettle();
  }

  Future<void> commitBackSwipeAndSettle() async {
    await sendBackGesture(this, 'commitBackGesture');
    await pumpAndSettle();
  }

  // File reads and the engine codec must complete outside fake async time.
  Future<void> waitForGalleryPicker() async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    do {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await pump();
      if (find.text('正在打开相册…').evaluate().isEmpty) return;
    } while (DateTime.now().isBefore(deadline));
    fail('The gallery image operation did not finish');
  }
}
