import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_fixture.dart';
import 'support/platform_channels.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GalleryController controller;
  const navigationKey = ValueKey('gallery-navigation');
  const capsuleKey = ValueKey('nav-capsule');
  final capsule = find.byKey(capsuleKey);
  Finder destination(GalleryPage page) => find.byValueKey('nav-${page.name}');

  setUp(() {
    controller = sampleGalleryController();
  });

  tearDown(() => controller.dispose());

  Future<void> pumpGallery(WidgetTester tester, {required bool docked}) async {
    tester.useGallerySize(const Size(412, 892));
    controller.update(() {
      controller.monet = false;
      controller.docked = docked;
    });
    await tester.mountAndSettle(GalleryApp(controller: controller));
  }

  for (final docked in [false, true]) {
    testWidgets('${docked ? '下沉' : '悬浮'}底栏切换页面振动一次，重复点按不振动', (tester) async {
      final haptics = interceptHaptics(tester);
      await pumpGallery(tester, docked: docked);
      expect(controller.mainPage, GalleryPage.home);

      await tester.tapAndSettle(find.byValueKey('nav-trips'));
      expect(controller.mainPage, GalleryPage.trips);
      expect(haptics, ['HapticFeedbackType.selectionClick']);

      // The current page is inert: no haptic, no navigation event.
      await tester.tapAndSettle(find.byValueKey('nav-trips'));
      expect(controller.mainPage, GalleryPage.trips);
      expect(haptics, hasLength(1));

      await tester.tapAndSettle(find.byValueKey('nav-cards'));
      expect(controller.mainPage, GalleryPage.cards);
      expect(haptics, hasLength(2));
    });
  }

  testWidgets('超椭圆外壳沿用 TrafArch 玻璃材质', (tester) async {
    final navigation = find.byKey(navigationKey);
    Finder inside(Finder matching) => navigation.descendant(matching);
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      controller.update(() => controller.themeMode = mode);
      await pumpGallery(tester, docked: false);
      final tokens = Theme.of(tester.element(navigation))
          .extension<GalleryTokens>()!;
      final bar = find.byValueKey('nav-bar');
      final surface =
          tester.widget<Container>(bar).decoration! as ShapeDecoration;
      final shape = surface.shape as RoundedSuperellipseBorder;
      expect(shape.borderRadius, BorderRadius.circular(31));
      expect(surface.color, tokens.surface.withValues(alpha: .78));
      expect(tester.getSize(bar), const Size(320, 62));
      final clip = inside(find.byType(ClipRSuperellipse));
      expect(
        tester.widget<ClipRSuperellipse>(clip).borderRadius,
        shape.borderRadius,
      );
      final blur = clip.descendant(find.byType(BackdropFilter));
      expect(
        tester.widget<BackdropFilter>(blur).filter,
        ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
      );
      final shadow = clip.ancestor(
        find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is ShapeDecoration &&
              (widget.decoration as ShapeDecoration).shape == shape,
        ),
      );
      expect(
        (tester.widget<DecoratedBox>(shadow).decoration as ShapeDecoration)
            .shadows,
        tokens.floatingNavigationShadows,
      );
      final edge = inside(
        find.byWidgetPredicate((widget) {
          if (widget is! DecoratedBox ||
              widget.position != DecorationPosition.foreground) {
            return false;
          }
          final decoration = widget.decoration;
          return decoration is ShapeDecoration &&
              decoration.shape is RoundedSuperellipseBorder;
        }),
      );
      if (mode == ThemeMode.dark) {
        expect(
          (tester.widget<DecoratedBox>(edge).decoration as ShapeDecoration)
              .shape,
          shape.copyWith(
            side: BorderSide(color: Colors.white.withValues(alpha: .24)),
          ),
        );
      } else {
        expect(edge, findsNothing);
      }
      final indicator =
          tester.widget<DecoratedBox>(capsule).decoration as ShapeDecoration;
      expect(
        indicator.shape,
        const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(27)),
        ),
      );
    }

    await pumpGallery(tester, docked: true);
    final tokens = Theme.of(tester.element(navigation))
        .extension<GalleryTokens>()!;
    final docked = tester.widget<Container>(find.byValueKey('nav-bar'));
    expect(
      (docked.decoration! as BoxDecoration).color,
      tokens.dockedNavigationSurface,
    );
    expect(
      find
          .byValueKey('gallery-navigation')
          .descendant(find.byType(BackdropFilter)),
      findsNothing,
    );
  });

  testWidgets('悬浮底栏在系统边缘不切页，内侧起滑仍可切页', (tester) async {
    tester.view.systemGestureInsets = const FakeViewPadding(left: 64);
    await pumpGallery(tester, docked: false);
    final home = destination(GalleryPage.home);
    final start = tester.getCenter(home);
    await tester.dragFrom(Offset(56, start.dy), const Offset(160, 0));
    await tester.pumpAndSettle();
    expect(controller.mainPage, GalleryPage.home);
    await tester.dragAndSettle(home, const Offset(160, 0));
    expect(controller.mainPage, isNot(GalleryPage.home));
  });

  for (final reduced in [false, true]) {
    testWidgets('悬浮底栏跟手预览，松手仅提交一次 reduced=$reduced', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final haptics = interceptHaptics(tester);
      await pumpGallery(tester, docked: false);
      final home = destination(GalleryPage.home);
      final expert = destination(GalleryPage.expert);
      final origin = tester.getCenter(home);
      final gesture = await tester.startGesture(origin);
      for (final offset in [50.0, 112.0, 70.0, 160.0]) {
        await gesture.moveTo(origin + Offset(offset, 0));
        await tester.pump(const Duration(milliseconds: 64));
        expect(tester.getCenter(capsule).dx, closeTo(origin.dx + offset, .1));
        expect(controller.mainPage, GalleryPage.home);
        expect(
          tester.getSemantics(home).flagsCollection.isSelected.toBoolOrNull(),
          isTrue,
        );
        expect(
          tester.getSemantics(expert).flagsCollection.isSelected.toBoolOrNull(),
          isFalse,
        );
        expect(haptics, isEmpty);
      }
      await gesture.up();
      await tester.pump();
      if (!reduced) await tester.pumpAndSettle();
      expect(controller.mainPage, GalleryPage.expert);
      expect(tester.getCenter(capsule), tester.getCenter(expert));
      expect(
        tester.getSemantics(expert).flagsCollection.isSelected.toBoolOrNull(),
        isTrue,
      );
      expect(haptics, ['HapticFeedbackType.selectionClick']);

      controller.update(() => controller.hapticEnabled = false);
      await tester.pump();
      final mutedDrag = await tester.startGesture(tester.getCenter(expert));
      await mutedDrag.moveBy(const Offset(-80, 0));
      await mutedDrag.up();
      await tester.pumpAndSettle();
      expect(controller.mainPage, GalleryPage.trips);
      expect(haptics, hasLength(1));
    });
  }

  testWidgets('首尾拖动有阻尼，系统取消与纵向拖离回到原页', (tester) async {
    await pumpGallery(tester, docked: false);
    for (final (page, direction) in [
      (GalleryPage.home, -1.0),
      (GalleryPage.cards, 1.0),
    ]) {
      controller.navigate(page);
      await tester.pumpAndSettle();
      final origin = tester.getCenter(destination(page));
      final gesture = await tester.startGesture(origin);
      await gesture.moveBy(Offset(40 * direction, 0));
      await tester.pump();
      final overshoot = (tester.getCenter(capsule).dx - origin.dx) * direction;
      expect(overshoot, inExclusiveRange(0, 18));
      await gesture.moveBy(Offset(40 * direction, 0));
      await tester.pump();
      expect(
        (tester.getCenter(capsule).dx - origin.dx) * direction,
        inExclusiveRange(overshoot, 18),
      );
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(tester.getCenter(capsule), origin);
    }
    final origin = tester.getCenter(destination(GalleryPage.cards));
    for (final systemCancel in [false, true]) {
      final gesture = await tester.startGesture(origin);
      await gesture.moveBy(const Offset(-160, 0));
      await tester.pump();
      expect(tester.getCenter(capsule).dx, lessThan(origin.dx - 100));
      if (systemCancel) {
        await gesture.cancel();
      } else {
        await gesture.moveBy(const Offset(0, -60));
        await tester.pumpAndSettle();
        expect(tester.getCenter(capsule), origin);
        await gesture.up();
      }
      await tester.pumpAndSettle();
      expect(controller.mainPage, GalleryPage.cards);
      expect(tester.getCenter(capsule), origin);
    }
  });

  testWidgets('悬浮底栏支持键盘焦点和读屏激活', (tester) async {
    await pumpGallery(tester, docked: false);
    final trips = destination(GalleryPage.trips);
    final focusContext = tester.element(
      trips.descendant(find.byIcon(Icons.route_outlined)),
    );
    Focus.of(focusContext).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.mainPage, GalleryPage.trips);
    final cardsNode = tester.getSemantics(destination(GalleryPage.cards));
    expect(cardsNode.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    cardsNode.owner!.performAction(cardsNode.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(controller.mainPage, GalleryPage.cards);
  });
}
