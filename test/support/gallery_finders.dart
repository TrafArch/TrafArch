import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

extension GalleryFinders on CommonFinders {
  Finder byValueKey<T>(T value, {bool skipOffstage = true}) =>
      byKey(ValueKey<T>(value), skipOffstage: skipOffstage);

  Finder byStorageKey(String key) => byKey(PageStorageKey(key));
}

/// Scope an assertion to one route or card when labels occur more than once.
extension GalleryScope on Finder {
  Finder descendant(Finder target) =>
      find.descendant(of: this, matching: target);
  Finder ancestor(Finder target) => find.ancestor(of: this, matching: target);
}

extension GalleryGeometry on WidgetTester {
  Rect rectByValueKey(String key) => getRect(find.byValueKey(key));
}
