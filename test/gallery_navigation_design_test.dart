import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_color_engine.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_design.dart';
import 'package:transit_card_analyzer/gallery/gallery_layout.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

import 'support/gallery_back_gesture.dart';
import 'support/gallery_capture.dart';
import 'support/gallery_scroll.dart';
import 'support/gallery_wallpaper.dart';

void main() {
  test('floating navigation blends dual light shadows into a dark border', () {
    for (final palette in GalleryPalette.values) {
      final light = GalleryTokens(scheme: palette.scheme(false));
      final dark = GalleryTokens(scheme: palette.scheme(true));
      expect(light.floatingNavigationBorder, isNull);
      expect(dark.floatingNavigationShadows, isEmpty);
      expect(dark.floatingNavigationBorder!.width, 1);
      expect(
        dark.floatingNavigationBorder!.color,
        Colors.white.withValues(alpha: .24),
      );
      for (final progress in [0.0, .25, .49, .5, .51, .75, .99]) {
        final tokens = light.lerp(dark, progress);
        final shadows = tokens.floatingNavigationShadows;
        expect(shadows, hasLength(2));
        final tint = Color.lerp(
          const Color(0xff14202e),
          const Color(0xff000000),
          progress,
        )!;
        for (var index = 0; index < shadows.length; index++) {
          final shadow = shadows[index];
          expect(shadow.blurRadius, index == 0 ? 10 : 24);
          expect(shadow.offset, Offset(0, index == 0 ? 2 : 8));
          expect(shadow.spreadRadius, 0);
          expect(
            shadow.color,
            tint.withValues(alpha: (index == 0 ? .16 : .14) * (1 - progress)),
          );
          expect(
            dark
                .lerp(light, 1 - progress)
                .floatingNavigationShadows[index]
                .color
                .a,
            closeTo(shadow.color.a, 1e-9),
          );
        }
        if (progress > 0) {
          expect(
            tokens.floatingNavigationBorder!.color.a,
            closeTo(.24 * progress, 1e-9),
          );
        }
      }
    }
  });
  late GalleryController c;
  setUp(() {
    c = GalleryController(
      GalleryData(
        jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
            as GalleryRecord,
      ),
    );
  });
  tearDown(() => c.dispose());
  Future<void> mount(
    WidgetTester tester, {
    double width = 412,
    double height = 892,
    GlobalKey? boundary,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: GalleryApp(controller: c),
      ),
    );
    await tester.pumpAndSettle();
  }

  // The main route remains mounted offstage after an opaque subpage settles.
  // Include it when measuring the retained bar and its interaction guards.
  final navigation = find.byKey(
    const ValueKey('gallery-navigation'),
    skipOffstage: false,
  );
  double navigationTop(WidgetTester tester) => tester.getTopLeft(navigation).dy;
  void expectNavigationBlocked(WidgetTester tester, bool blocked) {
    expect(navigation, findsOneWidget);
    expect(
      tester
          .widget<IgnorePointer>(
            find
                .ancestor(
                  of: navigation,
                  matching: find.byType(IgnorePointer, skipOffstage: false),
                )
                .first,
          )
          .ignoring,
      blocked,
    );
    expect(
      tester
          .widget<ExcludeFocus>(
            find
                .ancestor(
                  of: navigation,
                  matching: find.byType(ExcludeFocus, skipOffstage: false),
                )
                .first,
          )
          .excluding,
      blocked,
    );
    expect(
      tester
          .widget<ExcludeSemantics>(
            find
                .ancestor(
                  of: navigation,
                  matching: find.byType(ExcludeSemantics, skipOffstage: false),
                )
                .first,
          )
          .excluding,
      blocked,
    );
  }

  testWidgets(
    'floating navigation sinks with subpage routes and returns in place',
    (tester) async {
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      await mount(tester);
      final resting = navigationTop(tester);
      expectNavigationBlocked(tester, false);

      await tester.tap(find.byTooltip('设置'));
      await tester.pump();
      expect(navigationTop(tester), closeTo(resting, .1));
      await tester.pump(const Duration(milliseconds: 130));
      final entering = navigationTop(tester);
      expect(entering, greaterThan(resting + 8));
      expect(entering, lessThan(resting + 62 + 24 + 18 + 8));
      final route = ModalRoute.of(tester.element(navigation))!;
      expect(
        entering - resting,
        closeTo(
          (62 + 24 + 18 + GalleryMotion.distance) *
              GalleryMotion.curve.transform(route.secondaryAnimation!.value),
          .1,
        ),
      );
      expectNavigationBlocked(tester, true);
      await tester.pumpAndSettle();
      final sunk = navigationTop(tester);
      expect(sunk - resting, closeTo(62 + 24 + 18 + 8, .1));
      expectNavigationBlocked(tester, true);

      // Use the settings entry to reach the next level of the actual stack.
      await tester.ensureVisible(find.text('知识库'));
      await tester.tap(find.text('知识库'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 130));
      expect(c.page, GalleryPage.knowledge);
      expect(navigationTop(tester), closeTo(sunk, .1));
      await tester.pumpAndSettle();
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .5);
      expect(navigationTop(tester), closeTo(sunk, .1));
      await sendBackGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(navigationTop(tester), closeTo(sunk, .1));

      c.back();
      await tester.pumpAndSettle();
      expect(navigationTop(tester), closeTo(sunk, .1));
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .5);
      final preview = navigationTop(tester);
      expect(preview, closeTo((resting + sunk) / 2, .1));
      expectNavigationBlocked(tester, true);
      await sendBackGesture(tester, 'cancelBackGesture');
      expect(navigationTop(tester), closeTo(preview, .1));
      await tester.pumpAndSettle();
      expect(navigationTop(tester), closeTo(sunk, .1));
      expect(c.page, GalleryPage.settings);

      c.back();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(navigationTop(tester), inExclusiveRange(resting, sunk));
      await tester.pumpAndSettle();
      expect(navigationTop(tester), closeTo(resting, .1));
      expectNavigationBlocked(tester, false);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('main tab switches and popups leave the floating bar in place', (
    tester,
  ) async {
    await mount(tester);
    final resting = navigationTop(tester);
    await tester.tap(find.byKey(const ValueKey('nav-cards')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(navigationTop(tester), closeTo(resting, .1));
    await tester.pumpAndSettle();
    expect(navigationTop(tester), closeTo(resting, .1));

    for (final overlay in [GalleryOverlay.cardMenu, GalleryOverlay.rename]) {
      c.showOverlay(
        overlay,
        card: c.savedCards.first,
        anchor: const Rect.fromLTWH(330, 180, 36, 36),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(navigationTop(tester), closeTo(resting, .1));
      await tester.pumpAndSettle();
      expect(navigationTop(tester), closeTo(resting, .1));
      c.back();
      await tester.pumpAndSettle();
      expect(navigationTop(tester), closeTo(resting, .1));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('docked navigation ignores subpage route progress', (
    tester,
  ) async {
    c.docked = true;
    await mount(tester);
    final resting = navigationTop(tester);
    await tester.tap(find.byTooltip('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    expect(navigationTop(tester), closeTo(resting, .1));
    await tester.pumpAndSettle();
    expect(navigationTop(tester), closeTo(resting, .1));
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .5);
    expect(navigationTop(tester), closeTo(resting, .1));
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    c.back();
    await tester.pumpAndSettle();
    expect(navigationTop(tester), closeTo(resting, .1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion hides the floating bar without a transition', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await mount(tester);
    final resting = navigationTop(tester);
    await tester.tap(find.byTooltip('设置'));
    await tester.pump();
    expect(navigationTop(tester) - resting, closeTo(62 + 18 + 8, .1));
    expectNavigationBlocked(tester, true);
    c.back();
    await tester.pump();
    expect(navigationTop(tester), closeTo(resting, .1));
    expectNavigationBlocked(tester, false);
    expect(tester.takeException(), isNull);
  });

  testWidgets('enabling reduced motion snaps an active navigation transition', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await mount(tester);
    final resting = navigationTop(tester);
    await tester.tap(find.byTooltip('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(navigationTop(tester), inExclusiveRange(resting, resting + 88));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pump();
    expect(navigationTop(tester), closeTo(resting + 88, .1));
    expectNavigationBlocked(tester, true);
    c.back();
    await tester.pump();
    expect(navigationTop(tester), closeTo(resting, .1));
    await tester.pumpAndSettle();
    expectNavigationBlocked(tester, false);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'floating navigation preserves selection and scroll through card detail',
    (tester) async {
      await mount(tester, height: 520);
      await tester.tap(find.byKey(const ValueKey('nav-cards')));
      await tester.pumpAndSettle();
      final wallet = galleryVerticalScroll();
      final position = tester.state<ScrollableState>(wallet).position;
      expect(position.maxScrollExtent, greaterThan(0));
      position.jumpTo(position.maxScrollExtent.clamp(0.0, 120.0));
      await tester.pump();
      final resting = navigationTop(tester);
      final card = c.savedCards[2];
      await tester.ensureVisible(find.text(card.name).first);
      final savedOffset = position.pixels;
      await tester.tap(find.text(card.name).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(c.page, GalleryPage.detail);
      expect(navigationTop(tester), greaterThan(resting));
      await tester.pumpAndSettle();
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .4);
      final preview = navigationTop(tester);
      await sendBackGesture(tester, 'commitBackGesture');
      expect(navigationTop(tester), closeTo(preview, .1));
      await tester.pumpAndSettle();
      expect(c.mainPage, GalleryPage.cards);
      expect(navigationTop(tester), closeTo(resting, .1));
      expect(position.pixels, closeTo(savedOffset, .1));
      expect(savedOffset, greaterThan(0));
      expect(
        tester.state<ScrollableState>(galleryVerticalScroll()).position,
        same(position),
      );

      // Reverse an entry before it completes, then immediately open another.
      await tester.tap(find.byTooltip('设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      final entering = navigationTop(tester);
      c.back();
      await tester.pump();
      expect(navigationTop(tester), closeTo(entering, .1));
      await tester.pump(const Duration(milliseconds: 30));
      final returning = navigationTop(tester);
      expect(returning, lessThan(entering));
      c.navigate(GalleryPage.settings);
      await tester.pump();
      expect(navigationTop(tester), closeTo(returning, .1));
      await tester.pumpAndSettle();
      c.back();
      await tester.pumpAndSettle();
      expect(navigationTop(tester), closeTo(resting, .1));
      expectNavigationBlocked(tester, false);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'hidden floating navigation rejects pointer focus and semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await mount(tester);
      final home = find.byKey(const ValueKey('nav-home'), skipOffstage: false);
      final gesture = find.descendant(
        of: home,
        matching: find.byType(GestureDetector, skipOffstage: false),
      );
      final focus = Focus.of(tester.element(gesture));
      focus.requestFocus();
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      expect(find.semantics.byLabel('首页'), findsOne);
      final oldHit = tester.getCenter(home);
      await tester.tap(find.byTooltip('设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expectNavigationBlocked(tester, true);
      expect(home.hitTestable(), findsNothing);
      expect(focus.canRequestFocus, isFalse);
      expect(focus.hasFocus, isFalse);
      expect(find.semantics.byLabel('首页'), findsNothing);
      await tester.tapAt(oldHit);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(c.page, GalleryPage.settings);
      await tester.pumpAndSettle();
      c.back();
      await tester.pumpAndSettle();
      expectNavigationBlocked(tester, false);
      expect(home.hitTestable(), findsOneWidget);
      focus.requestFocus();
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      expect(find.semantics.byLabel('首页'), findsOne);
      semantics.dispose();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'floating navigation recomputes safe area orientation and keyboard geometry',
    (tester) async {
      await mount(tester);
      for (final size in [const Size(412, 892), const Size(720, 412)]) {
        for (final safe in [0.0, 24.0, 48.0]) {
          tester.view.physicalSize = size;
          tester.view.viewPadding = FakeViewPadding(bottom: safe);
          tester.view.padding = FakeViewPadding(bottom: safe);
          await tester.pumpAndSettle();
          final resting = navigationTop(tester);
          await tester.tap(find.byTooltip('设置'));
          await tester.pumpAndSettle();
          expect(
            navigationTop(tester) - resting,
            closeTo(62 + safe + 18 + 8, .1),
          );
          expect(navigationTop(tester), greaterThan(size.height));
          tester.view.viewInsets = const FakeViewPadding(bottom: 160);
          tester.view.padding = const FakeViewPadding();
          await tester.pumpAndSettle();
          expect(navigationTop(tester), greaterThan(size.height - 160));
          c.back();
          await tester.pumpAndSettle();
          expect(
            navigationTop(tester),
            closeTo(size.height - 160 - 62 - 18, .1),
          );
          expectNavigationBlocked(tester, false);
          tester.view.viewInsets = const FakeViewPadding();
          tester.view.padding = FakeViewPadding(bottom: safe);
          await tester.pumpAndSettle();
          expect(navigationTop(tester), closeTo(resting, .1));
        }
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('side rail ignores subpage route progress', (tester) async {
    await mount(tester, width: 1024);
    final resting = tester.getRect(navigation);
    await tester.tap(find.byTooltip('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    expect(tester.getRect(navigation), resting);
    await tester.pumpAndSettle();
    expect(tester.getRect(navigation), resting);
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .5);
    expect(tester.getRect(navigation), resting);
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    c.back();
    await tester.pumpAndSettle();
    expect(tester.getRect(navigation), resting);
    expect(tester.takeException(), isNull);
  });

  final navCaptureDir = Platform.environment['GALLERY_NAV_CAPTURE_DIR'];
  if (navCaptureDir != null) {
    testWidgets('capture the floating bar sinking into a subpage', (
      tester,
    ) async {
      await prepareGalleryCapture(tester, outputDirectory: navCaptureDir);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      final boundary = GlobalKey();
      await mount(tester, boundary: boundary);
      Future<void> capture(String name) async {
        debugPrint(
          '$name navigationTop=${navigationTop(tester).toStringAsFixed(3)}',
        );
        await captureGalleryFrame(
          tester,
          boundary: boundary,
          name: name,
          outputDirectory: navCaptureDir,
        );
      }

      final resting = navigationTop(tester);
      await capture('nav-rest');
      await tester.tap(find.byTooltip('设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(navigationTop(tester), greaterThan(resting + 8));
      await capture('nav-entering');
      await tester.pumpAndSettle();
      final sunk = navigationTop(tester);
      expect(sunk - resting, closeTo(62 + 24 + 18 + 8, .1));
      await capture('nav-sunk');
      await sendBackGesture(tester, 'startBackGesture');
      await sendBackGesture(tester, 'updateBackGestureProgress', .5);
      await capture('nav-back-preview');
      await sendBackGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(navigationTop(tester), closeTo(sunk, .1));
      await capture('nav-back-cancelled');
      c.back();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(navigationTop(tester), inExclusiveRange(resting, sunk));
      await capture('nav-returning');
      await tester.pumpAndSettle();
      expect(navigationTop(tester), closeTo(resting, .1));
      await capture('nav-restored');
      expect(tester.takeException(), isNull);
    });
  }

  Future<void> swipe(WidgetTester tester, double dx) async {
    await tester.timedDragFrom(
      const Offset(206, 400),
      Offset(dx, 0),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'horizontal drags leave every main destination and its capsule in place',
    (tester) async {
      await mount(tester);
      for (final page in GalleryController.visibleMainPages) {
        c.navigate(page);
        await tester.pumpAndSettle();
        final capsule = find.byKey(const ValueKey('nav-capsule'));
        final origin = tester.getTopLeft(capsule).dx;
        for (final dx in [-170.0, 170.0]) {
          await swipe(tester, dx);
          expect(c.page, page);
          expect(tester.getTopLeft(find.byKey(ValueKey(page))).dx, 0);
          expect(tester.getTopLeft(capsule).dx, closeTo(origin, .1));
        }
      }
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'navigation clicks crossfade in place and can reverse mid transition',
    (tester) async {
      await mount(tester);
      Finder surface(GalleryPage page) => find
          .descendant(
            of: find.byKey(ValueKey(page)),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is ListView ||
                  widget is ReorderableListView ||
                  widget is CustomScrollView,
            ),
          )
          .first;
      final home = surface(GalleryPage.home);
      final cards = surface(GalleryPage.cards);
      double opacity(GalleryPage page) => tester
          .widget<Opacity>(
            find.byWidgetPredicate(
              (widget) => widget is Opacity && widget.key == ValueKey(page),
            ),
          )
          .opacity;
      await tester.tap(find.byKey(const ValueKey('nav-cards')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getTopLeft(home).dx, lessThan(0));
      expect(tester.getTopLeft(cards).dx, greaterThan(0));
      final beforeReverse = opacity(GalleryPage.home);
      expect(beforeReverse, inExclusiveRange(0, 1));
      expect(opacity(GalleryPage.cards), inExclusiveRange(0, 1));
      await tester.tap(find.byKey(const ValueKey('nav-home')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(opacity(GalleryPage.home), greaterThan(beforeReverse));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.home);
      expect(tester.getTopLeft(home).dx, 0);
      expect(find.byKey(const ValueKey(GalleryPage.cards)), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'expert tab strip scrolls but does not swipe its internal selection',
    (tester) async {
      c.hasRead = true;
      c.navigate(GalleryPage.expert);
      await mount(tester, width: 360);
      final strip = find.byKey(
        PageStorageKey('gallery-${c.generation}-expert-tabs'),
      );
      await tester.drag(strip, const Offset(-220, 0));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.expert);
      expect(c.expertTab, 0);
      await tester.tap(find.text('APDU / Raw Data'));
      await tester.pumpAndSettle();
      expect(c.expertTab, 3);
      await swipe(tester, -160);
      expect(c.page, GalleryPage.expert);
      expect(c.expertTab, 3);
      await tester.tap(find.byKey(const ValueKey('nav-cards')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('nav-expert')));
      await tester.pumpAndSettle();
      await swipe(tester, 160);
      expect(c.page, GalleryPage.expert);
      expect(c.expertTab, 3);
    },
  );
  testWidgets('subpages and open menus keep main swipe inactive', (
    tester,
  ) async {
    c.navigate(GalleryPage.settings);
    await mount(tester);
    await swipe(tester, -170);
    expect(c.page, GalleryPage.settings);
    c.back();
    c.navigate(GalleryPage.cards);
    c.showOverlay(
      GalleryOverlay.cardMenu,
      card: c.savedCards.first,
      anchor: const Rect.fromLTWH(330, 180, 36, 36),
    );
    await tester.pumpAndSettle();
    await swipe(tester, -170);
    expect(c.page, GalleryPage.cards);
    expect(c.overlay, GalleryOverlay.cardMenu);
  });
  testWidgets(
    'both bars place all controls above gesture or button system areas',
    (tester) async {
      await mount(tester);
      for (final docked in [false, true]) {
        for (final safe in [0.0, 24.0, 48.0]) {
          tester.view.viewPadding = FakeViewPadding(bottom: safe);
          tester.view.padding = FakeViewPadding(bottom: safe);
          c.update(() => c.docked = docked);
          await tester.pumpAndSettle();
          final layout = GalleryNavigationLayout(
            MediaQueryData(viewPadding: EdgeInsets.only(bottom: safe)),
            docked: docked,
          );
          final nav = find.byKey(const ValueKey('nav-home'));
          final navBottom = tester.getBottomLeft(nav).dy;
          expect(navBottom, lessThanOrEqualTo(892 - layout.bottomSpace + .1));
          final list = tester.widget<ListView>(
            find.byKey(PageStorageKey('gallery-${c.generation}-home-inspect')),
          );
          expect((list.padding! as EdgeInsets).bottom, layout.listBottom);
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          tester.view.padding = const FakeViewPadding();
          await tester.pumpAndSettle();
          expect(
            tester.getBottomLeft(nav).dy,
            closeTo(
              navBottom - 300 + layout.bottomSpace - (docked ? 0 : 18),
              .1,
            ),
          );
          expect(
            tester.getBottomLeft(nav).dy,
            lessThanOrEqualTo(892 - 300 - (docked ? 0 : 18)),
          );
          tester.view.viewInsets = const FakeViewPadding();
          tester.view.padding = FakeViewPadding(bottom: safe);
          await tester.pumpAndSettle();
          expect(tester.getBottomLeft(nav).dy, closeTo(navBottom, .1));
        }
      }
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('wallet aligns currency groups with a tight leading number gap', (
    tester,
  ) async {
    c.navigate(GalleryPage.cards);
    await mount(tester);
    for (final width in [412.0, 360.0, 320.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        tester.view.physicalSize = Size(width, 2400);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        c.update(() {});
        await tester.pumpAndSettle();
        final currencyLeftEdges = <double>[];
        for (final card in c.savedCards) {
          final currencyFinder = find.byKey(
            ValueKey('wallet-currency-${card.id}'),
          );
          final numberFinder = find.byKey(ValueKey('wallet-number-${card.id}'));
          final currency = tester.getRect(currencyFinder);
          final number = tester.getRect(numberFinder);
          final panel = tester.getRect(
            find.byKey(ValueKey('wallet-card-${card.id}')),
          );
          final appliedScale =
              currency.width / tester.getSize(currencyFinder).width;
          currencyLeftEdges.add(currency.left);
          expect(
            number.left - currency.right,
            closeTo(4 * appliedScale, .1),
            reason: '${card.id}, width=$width, scale=$scale',
          );
          expect(tester.widget<Text>(numberFinder).textAlign, TextAlign.left);
          expect(currency.left, greaterThanOrEqualTo(panel.left));
          expect(number.right, lessThanOrEqualTo(panel.right));
        }
        for (final (id, label) in [
          ('shenzhen', 'CNY ¥'),
          ('suica', 'JP￥'),
          ('octopus', r'HK$'),
        ]) {
          expect(
            tester
                .widget<Text>(find.byKey(ValueKey('wallet-currency-$id')))
                .data,
            label,
          );
        }
        expect(
          currencyLeftEdges.reduce((a, b) => a > b ? a : b) -
              currencyLeftEdges.reduce((a, b) => a < b ? a : b),
          lessThan(.1),
        );
        expect(tester.takeException(), isNull);
      }
    }
  });
  testWidgets(
    'landscape bars also respect bottom and side system navigation areas',
    (tester) async {
      await mount(tester);
      tester.view.physicalSize = const Size(892, 412);
      for (final docked in [false, true]) {
        for (final bottom in [0.0, 24.0]) {
          final right = bottom == 0 ? 48.0 : 0.0;
          tester.view.viewPadding = FakeViewPadding(
            bottom: bottom,
            right: right,
          );
          tester.view.padding = FakeViewPadding(bottom: bottom, right: right);
          c.update(() => c.docked = docked);
          await tester.pumpAndSettle();
          final navigation = tester.getRect(
            find.byKey(const ValueKey('gallery-navigation')),
          );
          final home = tester.getRect(find.byKey(const ValueKey('nav-home')));
          expect(navigation.right, lessThanOrEqualTo(892 - right));
          expect(home.bottom, lessThanOrEqualTo(412 - bottom));
          expect(tester.takeException(), isNull);
        }
      }
    },
  );
  testWidgets(
    'upward card menu scales from its trigger edge and cannot be activated while closing',
    (tester) async {
      c.navigate(GalleryPage.cards);
      await mount(tester);
      tester.view.physicalSize = const Size(412, 412);
      const anchor = Rect.fromLTWH(330, 330, 36, 36);
      c.showOverlay(
        GalleryOverlay.cardMenu,
        card: c.savedCards.first,
        anchor: anchor,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
      final menu = find.byKey(const ValueKey('gallery-dropdown'));
      expect(tester.getRect(menu).right, closeTo(anchor.right, .1));
      await tester.pumpAndSettle();
      expect(tester.getRect(menu).bottom, closeTo(anchor.top - 6, .1));
      c.back();
      await tester.pump(const Duration(milliseconds: 30));
      expect(find.text('删除本卡').hitTestable(), findsNothing);
      await tester.pumpAndSettle();
      expect(menu, findsNothing);
    },
  );
  testWidgets(
    'wallpaper Monet colors the unread home and preserves manual choices',
    (tester) async {
      const seed = Color(0xff685391);
      mockGalleryWallpaper(tester, () => seed);
      await mount(tester);
      expect(c.hasRead, isFalse);
      GalleryTokens tokens() => Theme.of(
        tester.element(find.byKey(const ValueKey('gallery-brand-mark'))),
      ).extension<GalleryTokens>()!;
      final initial = tokens().action;
      expect(tokens().dynamic, isTrue);
      expect(initial, GalleryColorEngine.tokens(seed, dark: false).primary);
      final mark = tester.widget<SvgPicture>(
        find.byKey(const ValueKey('gallery-brand-mark')),
      );
      expect(mark.colorFilter, isNotNull);
      expect((mark.bytesLoader as SvgAssetLoader).colorMapper, isNull);
      c.update(() {
        c.monet = false;
        c.palette = 'teal';
      });
      await tester.pumpAndSettle();
      expect(tokens().dynamic, isFalse);
      final manualAction = GalleryThemeSpec.byId('teal').tokens(false).primary;
      expect(tokens().action, manualAction);
      expect(
        tester.widget<SvgPicture>(find.byKey(mark.key!)).colorFilter,
        isNot(mark.colorFilter),
      );
      c.update(() => c.monet = true);
      await tester.pumpAndSettle();
      expect(tokens().action, initial);
      c.setMonet(false);
      await tester.pumpAndSettle();
      expect(tokens().action, manualAction);
    },
  );

  testWidgets(
    'home card places balance and number lower left with brand lower right',
    (tester) async {
      c.hasRead = true;
      c.current.saved = true;
      await mount(tester, width: 320);
      for (final scale in [1.0, 1.5, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        c.update(() {});
        await tester.pumpAndSettle();
        final face = tester.getRect(
          find.byKey(const ValueKey('card-face-shanghai')),
        );
        final title = tester.getRect(
          find.byKey(const ValueKey('face-title-shanghai')),
        );
        final number = tester.getRect(
          find.byKey(const ValueKey('face-card-number-shanghai')),
        );
        expect(
          find.byKey(const ValueKey('face-balance-label-shanghai')),
          findsNothing,
        );
        final currency = tester.getRect(
          find.byKey(const ValueKey('face-currency-shanghai')),
        );
        final balance = tester.getRect(
          find.byKey(const ValueKey('face-number-shanghai')),
        );
        final brand = tester.getRect(
          find.byKey(const ValueKey('face-brand-shanghai')),
        );
        expect(title.left, closeTo(face.left + 20, 1.5));
        expect(title.top, closeTo(face.top + 20, 1.5));
        expect(currency.left, closeTo(title.left, 1.5));
        expect(balance.left, greaterThan(currency.right));
        expect(number.left, closeTo(title.left, 1.5));
        expect(number.bottom, closeTo(face.bottom - 20, 1.5));
        expect(balance.bottom + 4, closeTo(number.top, 1.5));
        expect(brand.left, greaterThan(number.right));
        expect(brand.right, closeTo(face.right - 20, 1.5));
        expect(brand.bottom, closeTo(number.bottom, 1.5));
        expect(brand.size, const Size(64, 86));
        final tunion = tester.getRect(
          find.byKey(const ValueKey('face-tunion-shanghai')),
        );
        final cityUnion = tester.getRect(
          find.byKey(const ValueKey('face-cu-shanghai')),
        );
        expect(tunion.size, const Size(64, 42));
        expect(cityUnion.size, const Size(64, 42));
        expect(tunion.left, closeTo(cityUnion.left, .5));
        expect(tunion.right, closeTo(cityUnion.right, .5));
        expect(cityUnion.top - tunion.bottom, closeTo(2, .5));
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('face-title-shanghai')))
              .style!
              .fontSize,
          20,
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('face-currency-shanghai')),
              )
              .style!
              .fontSize,
          14,
        );
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('face-number-shanghai')))
              .style!
              .fontSize,
          20,
        );
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(const ValueKey('face-card-number-shanghai')),
                  matching: find.byType(Text),
                ),
              )
              .style!
              .fontSize,
          14,
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('single application marks keep the original logo size', (
    tester,
  ) async {
    c.hasRead = true;
    await mount(tester, width: 360);
    final single = GalleryCard.fromJson({
      ...c.data.cards.first,
      'applications': const ['tu'],
    });
    c.update(() {
      final index = c.cards.indexWhere((card) => card.id == single.id);
      c.cards[index] = single;
    });
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(const ValueKey('face-brand-shanghai'))),
      const Size(68, 44),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('face-tunion-shanghai'))),
      const Size(68, 44),
    );
    expect(tester.takeException(), isNull);
  });

  for (final docked in [false, true]) {
    testWidgets(
      'returning from settings paints the current theme (docked=$docked)',
      (tester) async {
        c
          ..monet = false
          ..docked = docked
          ..themeMode = ThemeMode.light;
        await mount(tester);

        final nav = find.byKey(const ValueKey('nav-home'), skipOffstage: false);
        final header = find.byKey(
          const ValueKey('main-action-group'),
          skipOffstage: false,
        );
        final homeLabel = find.descendant(
          of: nav,
          matching: find.text('首页', skipOffstage: false),
          skipOffstage: false,
        );
        final bar = find.byKey(const ValueKey('nav-bar'), skipOffstage: false);

        void expectCurrentChrome() {
          final tokens = Theme.of(tester.element(header))
              .extension<GalleryTokens>()!;
          final headerColor =
              (tester.widget<DecoratedBox>(header).decoration as BoxDecoration)
                  .color;
          expect(headerColor, tokens.surface2);
          final decoration = tester.widget<Container>(bar).decoration!;
          final barColor = docked
              ? (decoration as BoxDecoration).color
              : (decoration as ShapeDecoration).color;
          expect(
            barColor,
            docked
                ? tokens.dockedNavigationSurface
                : tokens.surface.withValues(alpha: .78),
          );
          expect(tester.widget<Text>(homeLabel).style!.color, tokens.onTone);
        }

        for (final (label, targetMode) in [
          ('深色', ThemeMode.dark),
          ('浅色', ThemeMode.light),
        ]) {
          await tester.tap(find.byTooltip('设置'));
          await tester.pumpAndSettle();
          final option = find.text(label);
          await tester.scrollUntilVisible(
            option,
            250,
            scrollable: galleryVerticalScroll(),
          );
          await tester.ensureVisible(option);
          await tester.pumpAndSettle();
          await tester.tap(option);
          await tester.pump();
          expect(c.themeMode, targetMode);
          await tester.pump(
            Duration(milliseconds: targetMode == ThemeMode.dark ? 120 : 300),
          );
          expectCurrentChrome();

          await tester.binding.handlePopRoute();
          await tester.pump();
          for (var frame = 0; frame < 19; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            expectCurrentChrome();
          }
          await tester.pumpAndSettle();
          expectCurrentChrome();
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  testWidgets(
    'theme retargets from the visible palette and obeys reduced motion',
    (tester) async {
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      c.monet = false;
      c.themeMode = ThemeMode.light;
      await mount(tester);
      final mark = find.byKey(const ValueKey('gallery-brand-mark'));
      ThemeData theme() => Theme.of(tester.element(mark));
      GalleryTokens tokens() => theme().extension<GalleryTokens>()!;
      final initial = tokens();
      final originalElement = tester.element(mark);
      c.update(() => c.palette = 'teal');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 130));
      final middle = tokens();
      expect(middle.canvas, isNot(initial.canvas));
      expect(
        middle.canvas,
        isNot(GalleryThemeSpec.byId('teal').tokens(false).canvas),
      );
      expect(theme().colorScheme, middle.scheme);
      expect(
        middle.cardChart.categorical,
        isNot(initial.cardChart.categorical),
      );
      expect(middle.cardChart.surface, middle.surface);

      c.update(() => c.palette = 'rose');
      await tester.pump();
      expect(tokens().canvas, middle.canvas);
      expect(tokens().cardChart.categorical, middle.cardChart.categorical);
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        tokens().canvas,
        isNot(GalleryThemeSpec.byId('rose').tokens(false).canvas),
      );
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        tokens().canvas,
        GalleryThemeSpec.byId('rose').tokens(false).canvas,
      );

      c.update(() => c.palette = 'amber');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await tester.pump();
      final settled = tokens();
      expect(
        settled.canvas,
        GalleryThemeSpec.byId('amber').tokens(false).canvas,
      );
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      await tester.pump();
      expect(tokens(), same(settled));
      expect(tester.element(mark), same(originalElement));
    },
  );

  testWidgets('dark gold wallpaper on home, trip sheet and rename dialog', (
    tester,
  ) async {
    mockGalleryWallpaper(tester, () => const Color(0xfffbc02d));
    c.themeMode = ThemeMode.dark;
    await mount(tester);
    final brand = find.byKey(const ValueKey('gallery-brand-mark'));
    final t = Theme.of(tester.element(brand)).extension<GalleryTokens>()!;
    expect(t.dynamic, isTrue);
    expect(t.surface.toARGB32(), 0xff201c16);
    final read = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '开始读取'),
    );
    expect(read.style!.backgroundColor!.resolve({}), t.action);
    final capsule = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('nav-capsule')),
    );
    expect((capsule.decoration as ShapeDecoration).color, t.tone);

    final panel = find.byKey(const ValueKey('gallery-modal-surface'));
    c.hasRead = true;
    c.showOverlay(GalleryOverlay.trip, trip: c.trips.first);
    await tester.pumpAndSettle();
    expect(tester.widget<Material>(panel).color, t.surface);
    final handle = tester.widget<Container>(
      find.byKey(const ValueKey('gallery-sheet-handle')),
    );
    expect((handle.decoration! as BoxDecoration).color, t.mutedText);
    c.back();
    await tester.pumpAndSettle();
    c.showOverlay(GalleryOverlay.rename, card: c.current);
    await tester.pumpAndSettle();
    expect(tester.widget<Material>(panel).color, t.surface);
    final input = tester.widget<InputDecorator>(
      find.descendant(of: panel, matching: find.byType(InputDecorator)),
    );
    expect(input.decoration.fillColor, t.inputContainer);
    expect(input.decoration.focusedBorder!.borderSide.color, t.action);
  });

  testWidgets(
    'wallpaper drives independent light and dark schemes, not faces',
    (tester) async {
      Color? seed = const Color(0xff803e60);
      mockGalleryWallpaper(tester, () => seed);
      c.themeMode = ThemeMode.light;
      c.hasRead = true;
      await mount(tester);
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      // Gallery interpolates the Material and chart roles in one transition.
      expect(app.themeAnimationDuration, Duration.zero);
      expect(app.themeAnimationCurve, Curves.easeInOutCubic);
      GalleryTokens tokens() => Theme.of(
        tester.element(find.byKey(const ValueKey('gallery-brand-mark'))),
      ).extension<GalleryTokens>()!;
      expect(tokens().dynamic, isTrue);
      expect(
        tokens().action,
        GalleryColorEngine.tokens(seed, dark: false).primary,
      );
      final lightCanvas = tokens().canvas;
      c.update(() => c.themeMode = ThemeMode.dark);
      await tester.pumpAndSettle();
      expect(
        tokens().action,
        GalleryColorEngine.tokens(seed, dark: true).primary,
      );
      expect(tokens().canvas, isNot(lightCanvas));
      final darkTokens = tokens();
      c.update(() => c.current.face = 'teal');
      await tester.pumpAndSettle();
      expect(tokens(), darkTokens);
      final image = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jP1sAAAAASUVORK5CYII=',
      );
      c.update(() {
        c.current.image = image;
        c.current.imageSize = const Size(1, 1);
      });
      await tester.pumpAndSettle();
      expect(tokens(), darkTokens);

      Future<void> resume() async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
      }

      seed = const Color(0xff397057);
      await resume();
      expect(tokens().action, isNot(darkTokens.action));
      expect(
        tokens().action,
        GalleryColorEngine.tokens(seed, dark: true).primary,
      );

      c.update(() => c.palette = 'teal');
      seed = null;
      await resume();
      expect(tokens().dynamic, isFalse);
      expect(tokens().roles, GalleryPalette.byId('blue').tokens(true));
      c.setMonet(false);
      await tester.pumpAndSettle();
      expect(tokens().roles, GalleryPalette.byId('teal').tokens(true));
    },
  );
  testWidgets(
    'all content pages and long balances fit 320dp at twice the font size',
    (tester) async {
      c.hasRead = true;
      c.cards[1].rawBalance = '-123,456.78';
      c.cards[2].rawBalance = '暂不可用';
      c.cards[3].rawBalance = 'HK\$123456.78';
      await mount(tester, width: 320);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      Future<void> auditEntireList(String state) async {
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: state);
        final list = find
            .byWidgetPredicate(
              (widget) => widget is ListView || widget is CustomScrollView,
            )
            .first;
        final scroll = tester.state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        );
        scroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        for (
          var step = 0;
          step < 50 && scroll.position.extentAfter > 1;
          step++
        ) {
          scroll.position.jumpTo(
            (scroll.position.pixels + 400).clamp(
              0.0,
              scroll.position.maxScrollExtent,
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '$state, scroll step $step',
          );
        }
        expect(
          scroll.position.extentAfter,
          lessThanOrEqualTo(1),
          reason: state,
        );
      }

      for (final page in [
        GalleryPage.home,
        GalleryPage.trips,
        GalleryPage.expert,
        GalleryPage.cards,
        GalleryPage.footprints,
        GalleryPage.settings,
        GalleryPage.knowledge,
        GalleryPage.qr,
        GalleryPage.detail,
        GalleryPage.feedback,
        GalleryPage.acknowledgements,
      ]) {
        c.navigate(page);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$page at 320dp / 2x');
        await auditEntireList('$page at 320dp / 2x');
      }
      c.navigate(GalleryPage.detail);
      for (final tab in [1, 2]) {
        c.update(() => c.detailTab = tab);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'detail tab $tab at 2x');
        await auditEntireList('detail tab $tab at 2x');
      }
      c.navigate(GalleryPage.expert);
      for (final tab in [1, 2, 3]) {
        c.update(() => c.expertTab = tab);
        await auditEntireList('expert tab $tab at 2x');
      }
    },
  );
}
