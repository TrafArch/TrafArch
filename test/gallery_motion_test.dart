import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

import 'support/gallery_back_gesture.dart';
import 'support/gallery_scroll.dart';
import 'support/gallery_knowledge_fixture.dart';

class _EmptyGalleryFaceStore implements GalleryFaceStore {
  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async => null;

  @override
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot) async {}

  @override
  Future<void> delete(String cardId) async {}
}

void main() {
  late GalleryController c;
  late GalleryPreferences preferences;
  setUp(() {
    c = GalleryController(GalleryData(galleryKnowledgeFixture()));
    preferences = GalleryPreferences(faceStore: _EmptyGalleryFaceStore());
  });
  tearDown(() {
    c.dispose();
    preferences.dispose();
  });

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      GalleryApp(controller: c, preferences: preferences),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'navigation exposes stable immutable entries and snapshots popup payload',
    (tester) async {
      final mainId = c.navigationStack.single.id;
      c.navigate(GalleryPage.cards);
      expect(c.navigationStack.single.id, mainId);
      c.openCard(c.cards[1]);
      final detailId = c.navigationStack.last.id;
      c.showOverlay(GalleryOverlay.face);
      final overlay = c.navigationStack.last;
      c.update(() => c.selectedCardId = c.cards[2].id);
      expect(c.navigationStack.last.cardId, overlay.cardId);
      expect(() => c.navigationStack.clear(), throwsUnsupportedError);
      c.back();
      expect(c.navigationStack.last.id, detailId);
      c.didPopRoute(overlay.id); // A late callback from the outgoing popup.
      expect(c.page, GalleryPage.detail);
      c.back();
      c.openCard(c.cards[1]);
      expect(c.navigationStack.last.id, isNot(detailId));
      c.reset();
      expect(c.navigationStack.single.id, isNot(mainId));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'page push slides left and reverse continues right to its saved parent',
    (tester) async {
      await mount(tester);
      c.navigate(GalleryPage.settings);
      await tester.pump();
      final settings = find.byKey(const ValueKey(GalleryPage.settings));
      await tester.pump(const Duration(milliseconds: 70));
      expect(tester.getTopLeft(settings).dx, inExclusiveRange(0, 412));
      expect(find.text('设置'), findsWidgets);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(settings).dx, 0);
      c.back();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getTopLeft(settings).dx, inExclusiveRange(0, 412));
      await tester.pump(const Duration(milliseconds: 201));
      await tester.pump();
      expect(settings, findsNothing);
      expect(c.page, GalleryPage.home);
    },
  );

  testWidgets(
    'state notifications keep the app theme stable instead of re-tweening it',
    (tester) async {
      await mount(tester);
      Theme theme() => tester.widget<Theme>(find.byType(Theme).first);
      final before = theme().data;
      c.update(() {});
      await tester.pump();
      expect(theme().data, same(before));
      expect(tester.hasRunningAnimations, isFalse);
      c.navigate(GalleryPage.settings);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(theme().data, same(before));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'covered routes keep their built content until they are visible again',
    (tester) async {
      await mount(tester);
      final read = find.text('开始读取', skipOffstage: false);
      final readWidget = tester.widget<Text>(read);
      c.navigate(GalleryPage.settings);
      await tester.pumpAndSettle();
      c.update(() {});
      await tester.pump();
      expect(tester.widget<Text>(read), same(readWidget));
      c.back();
      await tester.pumpAndSettle();
      c.update(() {});
      await tester.pump();
      expect(tester.widget<Text>(read), isNot(same(readWidget)));
    },
  );

  testWidgets(
    'predictive page cancel preserves history, commit resumes from the current offset',
    (tester) async {
      c.navigate(GalleryPage.settings);
      c.navigate(GalleryPage.feedback);
      await mount(tester);
      final about = find.byKey(const ValueKey(GalleryPage.feedback));
      final original = c.navigationStack.map((e) => e.id).toList();
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .35);
      final partial = tester.getTopLeft(about).dx;
      expect(partial, closeTo(412 * .35, .1));
      expect(c.navigationStack.map((e) => e.id), original);
      await sendBackGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.feedback);
      expect(tester.getTopLeft(about).dx, 0);
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .35);
      await sendBackGesture(tester, 'commitBackGesture');
      expect(c.page, GalleryPage.settings);
      expect(tester.getTopLeft(about).dx, closeTo(partial, .1));
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.getTopLeft(about).dx, greaterThan(partial));
      await tester.pumpAndSettle();
      expect(about, findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.home);
    },
  );

  testWidgets(
    'sheets slide straight from below, and canceling back keeps the parent',
    (tester) async {
      await mount(tester);
      c.showOverlay(GalleryOverlay.face, card: c.current);
      await tester.pump();
      final title = find.text('更换卡面');
      double titleWidth() =>
          tester.getBottomRight(title).dx - tester.getTopLeft(title).dx;
      await tester.pump(const Duration(milliseconds: 65));
      final partialY = tester.getTopLeft(title).dy;
      final partialWidth = titleWidth();
      await tester.pump(const Duration(milliseconds: 220));
      expect(
        ModalRoute.of(tester.element(title))!.animation!.isCompleted,
        isFalse,
      );
      await tester.pumpAndSettle();
      final restingY = tester.getTopLeft(title).dy;
      final restingWidth = titleWidth();
      expect(partialY, greaterThan(restingY));
      // 打开动画只做下方平移，不再向内收缩。
      expect(partialWidth, closeTo(restingWidth, .1));
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .3);
      expect(titleWidth(), closeTo(restingWidth, .1));
      expect(tester.getTopLeft(title).dy, greaterThan(restingY));
      await sendBackGesture(tester, 'updateBackGestureProgress', .8);
      expect(tester.getTopLeft(title).dy, greaterThan(restingY));
      await sendBackGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(c.overlay, GalleryOverlay.face);
      expect(tester.getTopLeft(title).dy, closeTo(restingY, .1));
      expect(titleWidth(), closeTo(restingWidth, .1));
      c.back();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(titleWidth(), closeTo(restingWidth, .1));
      expect(tester.getTopLeft(title).dy, greaterThan(restingY));
      expect(title.hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.getTopLeft(title).dy, greaterThan(restingY));
      expect(title, findsOneWidget);
      await tester.pumpAndSettle();
      expect(c.overlay, isNull);
      expect(c.page, GalleryPage.home);
    },
  );

  testWidgets(
    'dialogs and anchored menus animate both entrance and dismissal',
    (tester) async {
      await mount(tester);
      for (final overlay in [GalleryOverlay.rename, GalleryOverlay.source]) {
        c.showOverlay(overlay, anchor: const Rect.fromLTWH(16, 160, 140, 40));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 35));
        final route = find.byKey(
          ValueKey('route-${c.navigationStack.last.id}'),
        );
        final menu = overlay == GalleryOverlay.source;
        final surface = find.descendant(
          of: route,
          matching: find.byKey(
            ValueKey(menu ? 'gallery-dropdown' : 'gallery-modal-surface'),
          ),
        );
        expect(surface, findsOneWidget);
        final popupRoute = ModalRoute.of(tester.element(surface))!;
        double expectSurfaceMotion() {
          if (menu) {
            final opacity = find
                .ancestor(of: surface, matching: find.byType(Opacity))
                .first;
            final alpha = tester.renderObject<RenderOpacity>(opacity).opacity;
            expect(alpha, inExclusiveRange(0, 1));
            return alpha;
          }
          final reveal = find.ancestor(
            of: surface,
            matching: find.byKey(const ValueKey('gallery-popup-reveal')),
          );
          expect(reveal, findsOneWidget);
          final transition = tester.renderObject<RenderProxyBox>(reveal);
          final box = tester.renderObject<RenderBox>(surface);
          final bounds = MatrixUtils.transformRect(
            box.getTransformTo(transition.child),
            Offset.zero & box.size,
          );
          final animation = popupRoute.animation!;
          final progress = popupRoute.popGestureInProgress
              ? animation.value
              : (animation.status == AnimationStatus.reverse
                        ? GalleryMotion.popupExitCurve.flipped
                        : GalleryMotion.popupEnterCurve)
                    .transform(animation.value);
          expect(progress, inExclusiveRange(0, 1));
          final expectedClip = Rect.fromCenter(
            center: bounds.center,
            width: bounds.width,
            height:
                bounds.height *
                (GalleryMotion.confirmationClosedHeight +
                    (1 - GalleryMotion.confirmationClosedHeight) * progress),
          );
          final clips = tester.layers.whereType<ClipRectLayer>().where(
            (layer) =>
                (layer.clipRect!.width - expectedClip.width).abs() < .01 &&
                (layer.clipRect!.height - expectedClip.height).abs() < .01,
          );
          expect(clips, hasLength(1));
          expect(clips.single.clipRect!.center, expectedClip.center);
          Layer? layer = clips.single.parent;
          while (layer != null && layer is! OpacityLayer) {
            layer = layer.parent;
          }
          expect(layer, isA<OpacityLayer>());
          final alpha = (layer! as OpacityLayer).alpha!;
          expect(alpha, (progress * 255).round());
          expect(alpha, inExclusiveRange(0, 255));
          return alpha / 255;
        }

        expectSurfaceMotion();
        final entering = tester.getRect(surface);
        await tester.pumpAndSettle();
        final resting = tester.getRect(surface);
        final layoutSize = tester.getSize(surface);
        expect(entering.width, lessThan(resting.width));
        expect(entering.height, lessThan(resting.height));
        final parentId = c.navigationStack[c.navigationStack.length - 2].id;
        await sendBackGesture(tester, 'startBackGesture');
        await sendBackGesture(tester, 'updateBackGestureProgress', .4);
        expectSurfaceMotion();
        expect(tester.getSize(surface), layoutSize);
        expect(tester.getRect(surface).width, lessThan(resting.width));
        await sendBackGesture(tester, 'commitBackGesture');
        expect(c.navigationStack.last.id, parentId);
        expect(route.hitTestable(), findsNothing);
        final leavingAlpha = expectSurfaceMotion();
        await tester.pump(const Duration(milliseconds: 30));
        expect(route, findsOneWidget);
        expect(expectSurfaceMotion(), lessThan(leavingAlpha));
        expect(tester.getSize(surface), layoutSize);
        expect(tester.getRect(surface).width, lessThan(resting.width));
        await tester.pumpAndSettle();
        expect(route, findsNothing);
        expect(surface, findsNothing);
      }
    },
  );

  testWidgets('QR cancel does not cancel acquisition until back is committed', (
    tester,
  ) async {
    c.navigate(GalleryPage.qr);
    c.qr.open('camera');
    await mount(tester);
    c.qr.acquire('valid');
    await tester.pump();
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .2);
    expect(c.qr.busy, isTrue);
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pump(const Duration(milliseconds: 200));
    expect(c.qr.view, 'camera');
    expect(c.qr.busy, isTrue);
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .2);
    await sendBackGesture(tester, 'commitBackGesture');
    expect(c.qr.view, 'inspect');
    expect(c.qr.busy, isFalse);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(c.qr.result, isNull);
    expect(c.page, GalleryPage.qr);
  });

  testWidgets('setting off and reduced motion retain ordinary system back', (
    tester,
  ) async {
    c.navigate(GalleryPage.settings);
    await preferences.setEnabled(false);
    await mount(tester);
    final page = find.byKey(const ValueKey(GalleryPage.settings));
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .5);
    expect(tester.getTopLeft(page).dx, 0);
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(c.page, GalleryPage.home);
    await preferences.setEnabled(true);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    c.navigate(GalleryPage.settings);
    await tester.pump();
    await tester.pump();
    expect(tester.getTopLeft(page).dx, 0);
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .5);
    expect(tester.getTopLeft(page).dx, 0);
    await sendBackGesture(tester, 'cancelBackGesture');
    final reducedPop = tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await reducedPop;
    expect(c.page, GalleryPage.home);
  });

  testWidgets(
    'reset during a gesture releases routes and observers without late mutations',
    (tester) async {
      c.navigate(GalleryPage.settings);
      await mount(tester);
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .4);
      c.reset();
      await tester.pumpAndSettle();
      await sendBackGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.home);
      expect(c.navigationStack, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'folds retain their contents while shrinking and disable closing controls',
    (tester) async {
      c.navigate(GalleryPage.settings);
      c.navigate(GalleryPage.knowledge);
      await mount(tester);
      expect(find.text('资料来源'), findsNothing);
      await tester.tap(find.text('数据来源与版本'));
      await tester.pump();
      final clipped = find
          .ancestor(of: find.text('资料来源'), matching: find.byType(ClipRect))
          .first;
      await tester.pump(const Duration(milliseconds: 45));
      final growing = tester.getSize(clipped).height;
      await tester.pumpAndSettle();
      final full = tester.getSize(clipped).height;
      expect(growing, inExclusiveRange(0, full));
      await tester.tap(find.text('数据来源与版本'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      expect(tester.getSize(clipped).height, inExclusiveRange(0, full));
      expect(find.text('资料来源').hitTestable(), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('资料来源'), findsNothing);
    },
  );

  testWidgets(
    'QR completion in a gesture retires the acquisition route and ignores its late commit',
    (tester) async {
      c.navigate(GalleryPage.qr);
      c.qr.open('gallery');
      await mount(tester);
      c.qr.acquire('valid');
      await tester.pump();
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .4);
      await tester.pump(const Duration(milliseconds: 750));
      await tester.pumpAndSettle();
      expect(c.qr.result, isNotNull);
      expect(c.qr.view, 'inspect');
      await sendBackGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.qr);
      expect(c.qr.result, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('keyboard focus is visible and activation switches tabs once', (
    tester,
  ) async {
    await mount(tester);
    final nav = find.byKey(const ValueKey('nav-cards'));
    final focusable = find.descendant(
      of: nav,
      matching: find.byType(FocusableActionDetector),
    );
    final focus = Focus.of(
      tester.element(
        find.descendant(of: focusable, matching: find.byType(GestureDetector)),
      ),
    );
    focus.requestFocus();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    // Move focus back after entering keyboard traversal mode.
    focus.requestFocus();
    await tester.pumpAndSettle();
    final containers = tester.widgetList<Container>(
      find.descendant(of: nav, matching: find.byType(Container)),
    );
    expect(
      containers.any(
        (w) =>
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).border != null,
      ),
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(c.page, GalleryPage.cards);
    expect(c.navigationStack, hasLength(1));
  });

  testWidgets(
    'main tabs slide horizontally and reverse from their current positions',
    (tester) async {
      await mount(tester);
      final cards = find.byKey(PageStorageKey('gallery-${c.generation}-cards'));
      await tester.tap(find.byKey(const ValueKey('nav-cards')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final cardsPartial = tester.getTopLeft(cards).dx;
      expect(cardsPartial, greaterThan(0));
      expect(c.page, GalleryPage.cards);
      expect(c.navigationStack, hasLength(1));

      await tester.tap(find.byKey(const ValueKey('nav-home')));
      await tester.pump();
      expect(tester.getTopLeft(cards).dx, closeTo(cardsPartial, .1));
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.getTopLeft(cards).dx, greaterThan(cardsPartial));
      await tester.pumpAndSettle();
      expect(
        find.byKey(PageStorageKey('gallery-${c.generation}-cards')),
        findsNothing,
      );
      expect(c.page, GalleryPage.home);
      expect(c.navigationStack, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('卡包切换到行程途中立即切回，仍可见的卡片不会闪空一帧', (tester) async {
    c.navigate(GalleryPage.cards);
    await mount(tester);
    final wallet = find.byKey(const ValueKey(GalleryPage.cards));
    double opacity() => tester.widget<Opacity>(wallet).opacity;
    await tester.tap(find.byKey(const ValueKey('nav-trips')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));
    final partial = opacity();
    expect(partial, inExclusiveRange(.5, 1));
    await tester.tap(find.byKey(const ValueKey('nav-cards')));
    await tester.pump();
    expect(opacity(), closeTo(partial, .001));
    await tester.pump(const Duration(milliseconds: 60));
    expect(opacity(), greaterThan(partial));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    expect(c.page, GalleryPage.cards);
    expect(tester.takeException(), isNull);
  });

  testWidgets('惯性滚动时切走行程，返回时保留切换时的阅读位置', (tester) async {
    final sample = c.trips.first;
    c.trips = [
      for (var i = 0; i < 40; i++) {...sample, 'exitStation': '终点$i'},
    ];
    c.hasRead = true;
    c.navigate(GalleryPage.trips);
    await mount(tester);
    final trips = find.byKey(const ValueKey(GalleryPage.trips));
    ScrollPosition position() => tester
        .state<ScrollableState>(galleryVerticalScroll(within: trips))
        .position;
    await tester.fling(trips, const Offset(0, -320), 2000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final before = position().pixels;
    expect(before, greaterThan(300));
    expect(position().isScrollingNotifier.value, isTrue);
    await tester.tap(find.byKey(const ValueKey('nav-cards')));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(trips, findsNothing);
    await tester.tap(find.byKey(const ValueKey('nav-trips')));
    await tester.pumpAndSettle();
    expect(position().pixels, closeTo(before, .1));
  });

  testWidgets('连续切换三页再点回卡包，仍可见的卡片从当前位置返回', (tester) async {
    c.navigate(GalleryPage.cards);
    await mount(tester);
    final wallet = find.byKey(PageStorageKey('gallery-${c.generation}-cards'));
    for (final page in ['expert', 'trips']) {
      await tester.tap(find.byKey(ValueKey('nav-$page')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
    }
    final before = tester.getTopLeft(wallet).dx;
    expect(before, inExclusiveRange(0, 412));
    await tester.tap(find.byKey(const ValueKey('nav-cards')));
    await tester.pump();
    expect(tester.getTopLeft(wallet).dx, closeTo(before, .1));
    await tester.pump(const Duration(milliseconds: 32));
    expect(tester.getTopLeft(wallet).dx, inExclusiveRange(0, before));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(wallet).dx, 0);
    expect(c.page, GalleryPage.cards);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'main tabs switch without translation when reduced motion is enabled',
    (tester) async {
      await mount(tester);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('nav-cards')));
      await tester.pump();
      final cards = find.byKey(PageStorageKey('gallery-${c.generation}-cards'));
      expect(tester.getTopLeft(cards).dx, closeTo(0, .1));
      expect(c.page, GalleryPage.cards);
      expect(c.navigationStack, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'rapid nonadjacent reversals keep the viewport covered and settle on the last tab',
    (tester) async {
      await mount(tester);
      void expectCovered() {
        final rectangles = <Rect>[];
        for (final page in GalleryController.visibleMainPages) {
          final lists = find.descendant(
            of: find.byKey(ValueKey(page)),
            matching: find.byWidgetPredicate(
              (widget) => widget is ListView || widget is CustomScrollView,
            ),
          );
          if (lists.evaluate().isNotEmpty) {
            rectangles.add(tester.getRect(lists.first));
          }
        }
        rectangles.sort((a, b) => a.left.compareTo(b.left));
        var covered = 0.0;
        for (final rect in rectangles) {
          if (rect.right < 0 || rect.left > 412) continue;
          expect(
            rect.left,
            lessThanOrEqualTo(covered + .1),
            reason: 'No uncovered stripe during a rapid change',
          );
          if (rect.right > covered) covered = rect.right;
        }
        expect(covered, greaterThanOrEqualTo(411.9));
      }

      c.navigate(GalleryPage.cards);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      for (final page in [
        GalleryPage.trips,
        GalleryPage.cards,
        GalleryPage.home,
        GalleryPage.expert,
      ]) {
        c.navigate(page);
        await tester.pump();
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(milliseconds: 12));
          expectCovered();
        }
      }
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.expert);
      expect(find.byKey(const ValueKey(GalleryPage.expert)), findsOneWidget);
      expect(find.byKey(const ValueKey(GalleryPage.home)), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'knowledge switches protocols without refreshing its selector or fading content',
    (tester) async {
      c.navigate(GalleryPage.settings);
      c.navigate(GalleryPage.knowledge);
      await mount(tester);
      final list = find.byKey(
        PageStorageKey('gallery-${c.generation}-knowledge'),
      );
      final tu = find.text('交通联合参考数据');
      final cu = find.text('城市一卡通参考数据');
      final scroll = tester.state<ScrollableState>(
        galleryVerticalScroll(within: list),
      );
      final selector = tester.element(
        find.byKey(const ValueKey('segments-knowledge-tabs-indicator')),
      );
      await tester.drag(list, const Offset(0, -240));
      await tester.pumpAndSettle();
      double offset() => tester
          .state<ScrollableState>(galleryVerticalScroll(within: list))
          .position
          .pixels;
      final savedOffset = offset();
      expect(savedOffset, greaterThan(0));
      c.update(() => c.knowledgeTab = 'cu');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(tu, findsNothing);
      expect(cu, findsOneWidget);
      expect(
        find.descendant(of: list, matching: find.byType(FadeTransition)),
        findsNothing,
      );
      expect(
        tester.element(
          find.byKey(const ValueKey('segments-knowledge-tabs-indicator')),
        ),
        same(selector),
      );
      expect(
        tester.state<ScrollableState>(galleryVerticalScroll(within: list)),
        same(scroll),
      );
      await tester.pumpAndSettle();
      expect(tu, findsNothing);
      expect(offset(), 0);
      c.update(() => c.knowledgeTab = 'tu');
      await tester.pumpAndSettle();
      expect(offset(), closeTo(savedOffset, .1));
    },
  );

  testWidgets(
    'knowledge builds coverage regions only as they approach the viewport',
    (tester) async {
      await mount(tester);
      c.navigate(GalleryPage.settings);
      await tester.pumpAndSettle();
      c.navigate(GalleryPage.knowledge);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      final system =
          (c.data.knowledge['systems'] as Map)['tu'] as GalleryRecord;
      final regions = (system['regions'] as List).cast<GalleryRecord>();
      final last = find.text(regions.last['name'] as String);
      expect(last, findsNothing);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey(GalleryPage.knowledge))).dx,
        inExclusiveRange(0, 412),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(
        PageStorageKey('gallery-${c.generation}-knowledge'),
      );
      await tester.scrollUntilVisible(
        last,
        500,
        scrollable: galleryVerticalScroll(within: list),
      );
      expect(last, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'knowledge city cards open the city page and popping restores the list',
    (tester) async {
      c.navigate(GalleryPage.settings);
      c.navigate(GalleryPage.knowledge);
      await mount(tester);
      final list = find.byKey(
        PageStorageKey('gallery-${c.generation}-knowledge'),
      );
      final card = find.byKey(const ValueKey('knowledge-city-tu:12'));
      await tester.scrollUntilVisible(
        card,
        220,
        scrollable: galleryVerticalScroll(within: list),
      );
      await tester.pumpAndSettle();
      final offset = tester
          .state<ScrollableState>(galleryVerticalScroll(within: list))
          .position
          .pixels;
      expect(offset, greaterThan(0));
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.knowledgeCity);
      expect(find.text('城市编码'), findsOneWidget);
      expect(c.selectedKnowledgeCity?.name, isNotEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.knowledge);
      expect(
        tester
            .state<ScrollableState>(galleryVerticalScroll(within: list))
            .position
            .pixels,
        closeTo(offset, .1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'theme segment slides continuously and reverses from its current position',
    (tester) async {
      c.navigate(GalleryPage.settings);
      await mount(tester);
      final indicator = find.byKey(const ValueKey('segments-跟随系统-indicator'));
      await tester.ensureVisible(indicator);
      await tester.pumpAndSettle();
      final start = tester.getCenter(indicator).dx;
      await tester.tap(find.text('深色'));
      await tester.pump();
      expect(tester.getCenter(indicator).dx, closeTo(start, .1));
      await tester.pump(const Duration(milliseconds: 60));
      final partial = tester.getCenter(indicator).dx;
      final destination = tester.getCenter(find.text('深色')).dx;
      expect(partial, inExclusiveRange(start, destination));
      await tester.tap(find.text('跟随系统'));
      await tester.pump();
      expect(tester.getCenter(indicator).dx, closeTo(partial, .1));
      await tester.pump(const Duration(milliseconds: 45));
      expect(tester.getCenter(indicator).dx, inExclusiveRange(start, partial));
      await tester.pumpAndSettle();
      expect(tester.getCenter(indicator).dx, closeTo(start, .1));
    },
  );

  for (final page in [GalleryPage.detail, GalleryPage.knowledge]) {
    for (final reduced in [false, true]) {
      testWidgets('$page segment slides and reverses, reduced=$reduced', (
        tester,
      ) async {
        if (page == GalleryPage.detail) {
          c.openCard(c.current);
        } else {
          c.navigate(page);
        }
        await mount(tester);
        if (reduced) {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
          await tester.pumpAndSettle();
        }
        final detail = page == GalleryPage.detail;
        final indicator = find.byKey(
          ValueKey(
            'segments-${detail ? 'detail' : 'knowledge'}-tabs-indicator',
          ),
        );
        final first = find.text(detail ? '最近交易' : '交通联合 TU');
        final last = find.text(detail ? '卡片信息' : '城市一卡通 CU');
        await tester.ensureVisible(indicator);
        await tester.pumpAndSettle();
        final start = tester.getCenter(indicator).dx;
        final state = tester.state(
          find.ancestor(
            of: indicator,
            matching: find.byType(AnimatedPositionedDirectional),
          ),
        );
        await tester.tap(last);
        await tester.pump();
        if (reduced) {
          await tester.pump();
          expect(
            tester.getCenter(indicator).dx,
            closeTo(tester.getCenter(last).dx, .1),
          );
        } else {
          expect(tester.getCenter(indicator).dx, closeTo(start, .1));
          await tester.pump(const Duration(milliseconds: 50));
          final partial = tester.getCenter(indicator).dx;
          expect(partial, inExclusiveRange(start, tester.getCenter(last).dx));
          expect(
            tester.state(
              find.ancestor(
                of: indicator,
                matching: find.byType(AnimatedPositionedDirectional),
              ),
            ),
            same(state),
          );
          await tester.tap(first);
          await tester.pump();
          expect(tester.getCenter(indicator).dx, closeTo(partial, .1));
          await tester.pump(const Duration(milliseconds: 40));
          expect(
            tester.getCenter(indicator).dx,
            inExclusiveRange(start, partial),
          );
          await tester.pumpAndSettle();
          expect(tester.getCenter(indicator).dx, closeTo(start, .1));
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'detail switches immediately with one scroll position and a stable selector',
    (tester) async {
      c.openCard(c.current);
      await mount(tester);
      final list = find.byKey(
        PageStorageKey('gallery-${c.generation}-detail-${c.current.id}'),
      );
      final scroll = tester.state<ScrollableState>(
        galleryVerticalScroll(within: list),
      );
      final tabs = find.byKey(const ValueKey('segments-detail-tabs-indicator'));
      await tester.ensureVisible(tabs);
      await tester.pumpAndSettle();
      final selectorElement = tester.element(tabs);
      scroll.position.jumpTo(math.min(120, scroll.position.maxScrollExtent));
      await tester.pump();
      final originalOffset = scroll.position.pixels;
      await tester.tap(find.text('卡片信息'));
      await tester.pump();
      final content = find.text('完整卡号');
      expect(content, findsOneWidget);
      expect(find.text('仅展示样例中保留的记录，可能不代表完整历史。'), findsNothing);
      expect(
        scroll.position.pixels,
        closeTo(math.min(originalOffset, scroll.position.maxScrollExtent), .1),
      );
      expect(tester.element(tabs), same(selectorElement));
      expect(
        tester.state<ScrollableState>(galleryVerticalScroll(within: list)),
        same(scroll),
      );
      await tester.pumpAndSettle();
      scroll.position.jumpTo(0);
      await tester.pump();
      c.update(() => c.detailTab = 0);
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, 0);
      expect(find.text('完整卡号'), findsNothing);
      for (final index in [1, 2, 0, 2, 1, 0]) {
        c.update(() => c.detailTab = index);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(tester.element(tabs), same(selectorElement));
        expect(scroll.position.pixels, 0);
      }
      expect(tester.takeException(), isNull);
    },
  );

  for (final acrossDays in [false, true]) {
    testWidgets('long detail ledgers only lay out nearby transactions and ignore horizontal swipes '
        '(${acrossDays ? "150 days" : "same day"})', (tester) async {
      final sample = c.ledger(c.current).first;
      final firstDay = DateTime.utc(2026, 11, 21);
      c.trips
        ..clear()
        ..addAll(
          List.generate(150, (index) {
            final day = firstDay.subtract(
              Duration(days: acrossDays ? index : 0),
            );
            return {
              ...sample,
              'date': '${day.year}年${day.month}月${day.day}日',
              'isoDate': day.toIso8601String().split('T').first,
              'entryStation': '测试站点 $index',
              'exitStation': '终点 $index',
            };
          }),
        );
      c.openCard(c.current);
      await mount(tester);
      expect(find.text('测试站点 0'), findsOneWidget);
      final detail = find.byKey(
        PageStorageKey('gallery-${c.generation}-detail-${c.current.id}'),
      );
      expect(detail, findsOneWidget);
      expect(
        find.descendant(
          of: detail,
          matching: find.text('测试站点 149', skipOffstage: false),
          skipOffstage: false,
        ),
        findsNothing,
      );
      await tester.fling(find.text('测试站点 0'), const Offset(-240, 0), 1200);
      await tester.pumpAndSettle();
      expect(c.detailTab, 0);
      expect(find.text('测试站点 0'), findsOneWidget);
      await tester.tap(find.text('消费统计'));
      await tester.pumpAndSettle();
      expect(c.detailTab, 1);
      expect(find.text('测试站点 0'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('save and rename popup actions share the main button corners', (
    tester,
  ) async {
    await mount(tester);
    ShapeBorder shape(Finder label) => tester
        .widget<Material>(
          find.ancestor(of: label, matching: find.byType(Material)).first,
        )
        .shape!;
    final mainCorners =
        (shape(find.text('开始读取')) as RoundedRectangleBorder).borderRadius;
    for (final overlay in [GalleryOverlay.save, GalleryOverlay.rename]) {
      c.showOverlay(overlay, card: c.current);
      await tester.pumpAndSettle();
      expect(
        (shape(find.text('确认')) as RoundedRectangleBorder).borderRadius,
        mainCorners,
      );
      expect(
        (shape(find.text('取消')) as RoundedRectangleBorder).borderRadius,
        mainCorners,
      );
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认'))
            .onPressed,
        isNull,
      );
      expect(
        (shape(find.text('确认')) as RoundedRectangleBorder).borderRadius,
        mainCorners,
      );
      c.back();
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'conditional settings animate height and disable outgoing actions immediately',
    (tester) async {
      c.navigate(GalleryPage.settings);
      await mount(tester);
      final logs = find.widgetWithText(SwitchListTile, '启用运行日志');
      await tester.scrollUntilVisible(
        logs,
        300,
        scrollable: galleryVerticalScroll(),
      );
      await tester.ensureVisible(logs);
      await tester.pumpAndSettle();
      final tile = tester.getRect(logs);
      final panel = find
          .ancestor(of: logs, matching: find.byType(Material))
          .first;
      final collapsedHeight = tester.getSize(panel).height;
      await tester.tap(logs);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final partialHeight = tester.getSize(panel).height;
      expect(partialHeight, greaterThan(collapsedHeight));
      await tester.pumpAndSettle();
      expect(tester.getSize(panel).height, greaterThan(partialHeight));
      expect(find.text('导出日志').hitTestable(), findsOneWidget);
      await tester.tapAt(tile.center);
      await tester.pump();
      expect(find.text('导出日志'), findsOneWidget);
      expect(find.text('导出日志').hitTestable(), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('导出日志'), findsNothing);
      expect(tester.getSize(panel).height, closeTo(collapsedHeight, .1));
    },
  );

  testWidgets(
    'navigation pixels stay inside palette bounds during every selected-color transition',
    (tester) async {
      await mount(tester);
      for (final theme in [ThemeMode.light, ThemeMode.dark]) {
        for (final docked in [false, true]) {
          c.update(() {
            c.themeMode = theme;
            c.docked = docked;
          });
          await tester.pumpAndSettle();
          final boundaryFinder = find.byKey(
            const ValueKey('gallery-navigation'),
          );
          final tokens = Theme.of(tester.element(boundaryFinder))
              .extension<GalleryTokens>()!;
          final colors = [
            tokens.bg,
            tokens.surface,
            tokens.surface2,
            tokens.tone,
            tokens.muted,
            tokens.onTone,
          ];
          final minR = colors
              .map((v) => (v.r * 255).round())
              .reduce((a, b) => a < b ? a : b);
          final minG = colors
              .map((v) => (v.g * 255).round())
              .reduce((a, b) => a < b ? a : b);
          final minB = colors
              .map((v) => (v.b * 255).round())
              .reduce((a, b) => a < b ? a : b);
          await tester.tap(find.byKey(const ValueKey('nav-cards')));
          await tester.pump();
          for (final elapsed in [0, 45, 45, 90]) {
            await tester.pump(Duration(milliseconds: elapsed));
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              boundaryFinder,
            );
            final pixels = await tester.runAsync(() async {
              final image = await boundary.toImage(pixelRatio: 1);
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              image.dispose();
              return bytes!.buffer.asUint8List();
            });
            var darkPixels = 0;
            for (var i = 0; i < pixels!.length; i += 4) {
              if (pixels[i + 3] > 250 &&
                  (pixels[i] < minR - 2 ||
                      pixels[i + 1] < minG - 2 ||
                      pixels[i + 2] < minB - 2)) {
                darkPixels++;
              }
            }
            expect(
              darkPixels,
              0,
              reason: '$theme docked=$docked: no black glyph shadows',
            );
          }
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const ValueKey('nav-home')));
          await tester.pumpAndSettle();
        }
      }
    },
  );

  test('scene tokens cover swipe, insert, remove and the read curve', () {
    expect(GalleryMotion.swipe, const Duration(milliseconds: 200));
    expect(GalleryMotion.mainTab, GalleryMotion.swipe);
    expect(GalleryMotion.insert, GalleryMotion.expand);
    expect(GalleryMotion.insert, const Duration(milliseconds: 260));
    expect(GalleryMotion.remove, GalleryMotion.collapse);
    expect(GalleryMotion.remove, const Duration(milliseconds: 220));
    expect(GalleryMotion.highlight, const Duration(milliseconds: 180));
    expect(GalleryMotion.readMorph, GalleryMotion.readResult);
    expect(GalleryMotion.readCurve, Curves.easeInOutCubicEmphasized);
  });

  test('gallery widgets take durations and curves from GalleryMotion', () {
    const timers = {
      'gallery_controller.dart': {1600, 700},
      'gallery_knowledge_search.dart': {280},
      // 启动时等待平台系统色的有界 I/O 上限（gallery_theme.dart），
      // 属业务超时而非动效时长。
      'gallery_theme.dart': {400},
    };
    final rawCurves = <String>[];
    final rawDurations = <String>[];
    for (final entity in Directory('lib/gallery').listSync()) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final name = entity.uri.pathSegments.last;
      if (name == 'gallery_motion.dart') continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        final where = '$name:${i + 1}';
        if (line.contains('Curves.')) rawCurves.add(where);
        final match = RegExp(r'Duration\(milliseconds: ([^)]+)\)')
            .firstMatch(line);
        if (match == null) continue;
        final value = match.group(1)!.trim();
        final numeric = int.tryParse(value);
        if (numeric == null) {
          // 由文案长度算出的展示时长（gallery_feedback）属消息调度。
          if (name == 'gallery_feedback.dart') continue;
          rawDurations.add('$where ($value)');
          continue;
        }
        if (timers[name]?.contains(numeric) ?? false) continue;
        rawDurations.add('$where ($value)');
      }
    }
    expect(rawCurves, isEmpty);
    expect(rawDurations, isEmpty);
  });
}
