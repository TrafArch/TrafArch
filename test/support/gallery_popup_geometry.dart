import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';

import 'gallery_finders.dart';

Finder galleryDialogCard(String title) => find
    .text(title)
    .ancestor(
      find.byWidgetPredicate(
        (widget) => widget is Material && widget.type == MaterialType.card,
      ),
    )
    .first;

// Check the specified durations independently of the animation controller.
double get popupEnter90ms => GalleryMotion.popupEnterCurve.transform(90 / 260);
double get popupExit60ms =>
    GalleryMotion.popupExitCurve.flipped.transform(1 - 60 / 180);

/// Project the actual panel into the reveal's coordinate space. Each suite
/// keeps its own centre tolerance and clip-count assertions.
(Rect, Rect) galleryRevealRects(
  WidgetTester tester,
  Finder panel,
  Finder reveal,
  double progress,
) {
  final box = tester.renderObject<RenderBox>(panel);
  final transition = tester.renderObject<RenderProxyBox>(reveal);
  final bounds = MatrixUtils.transformRect(
    box.getTransformTo(transition.child),
    Offset.zero & box.size,
  );
  final expected = Rect.fromCenter(
    center: bounds.center,
    width: bounds.width,
    height:
        bounds.height *
        (GalleryMotion.confirmationClosedHeight +
            (1 - GalleryMotion.confirmationClosedHeight) * progress),
  );
  return (bounds, expected);
}
