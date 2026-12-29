import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_fixture.dart';

void main() {
  late GalleryController c;
  setUp(() {
    c = sampleGalleryController();
    c.themeMode = ThemeMode.light;
    c.monet = false;
  });
  tearDown(() => c.dispose());

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 1000);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.mountAndSettle(GalleryApp(controller: c));
  }

  test('visible scenes omit footprints and preserve all frozen samples', () {
    final original = jsonEncode(c.data.json);
    expect(c.data.scenes, hasLength(52));
    expect(c.visibleScenes, hasLength(51));
    expect(
      c.visibleScenes.map((scene) => scene.id),
      isNot(contains('main-footprints')),
    );
    expect(c.data.scenes.map((scene) => scene.id), contains('main-footprints'));
    expect(jsonEncode(c.data.json), original);
  });

  for (final docked in [false, true]) {
    testWidgets('home exposes four destinations with docked=$docked', (
      tester,
    ) async {
      c.docked = docked;
      await mount(tester);
      final navigation = find.byValueKey('gallery-navigation');
      double? itemWidth;
      Rect? previousItem;
      for (final name in ['home', 'trips', 'expert', 'cards']) {
        final item = navigation.descendant(find.byValueKey('nav-$name'));
        expect(item, findsOneWidget);
        final bounds = tester.getRect(item);
        itemWidth ??= bounds.width;
        expect(bounds.width, closeTo(itemWidth, .1));
        if (previousItem != null) {
          expect(bounds.left, greaterThanOrEqualTo(previousItem.right - .1));
          expect(bounds.center.dy, closeTo(previousItem.center.dy, .1));
        }
        previousItem = bounds;
      }
      expect(find.byValueKey('nav-footprints'), findsNothing);
      expect(find.textContaining('足迹'), findsNothing);
      await tester.tapAndSettle(find.byValueKey('nav-cards'));
      expect(c.page, GalleryPage.cards);
      await tester.tapAndSettle(find.byValueKey('nav-home'));
      expect(c.page, GalleryPage.home);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('settings exposes no footprints or scene management entry', (
    tester,
  ) async {
    c.navigate(GalleryPage.settings);
    await mount(tester);
    final settingsList = find.byType(ListView).last;
    await tester.scrollGalleryTo(
      find.text('关于 TrafArch'),
      350,
      within: settingsList,
    );
    expect(find.textContaining('足迹'), findsNothing);
    expect(find.text('样例管理'), findsNothing);
    expect(find.text('内置场景'), findsNothing);
    expect(find.text('恢复初始样例'), findsNothing);
    expect(find.textContaining('预置场景'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
