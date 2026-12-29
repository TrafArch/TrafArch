import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

extension GalleryView on WidgetTester {
  /// Preserve unrelated metrics when the caller owns the rest of the view.
  void useGallerySize(Size size, {bool dimensionsOnly = false}) {
    view.physicalSize = size;
    view.devicePixelRatio = 1;
    if (dimensionsOnly) {
      addTearDown(view.resetPhysicalSize);
      addTearDown(view.resetDevicePixelRatio);
    } else {
      addTearDown(view.reset);
    }
  }

  void useGalleryTextScale(double scale) {
    platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(platformDispatcher.clearTextScaleFactorTestValue);
  }

  void disableGalleryAnimations() {
    platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
}
