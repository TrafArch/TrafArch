import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_popup_drag.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';

void main() {
  testWidgets('panel and scrim follow the finger and restore together', (
    tester,
  ) async {
    final popup = await _mount(tester);
    final start = tester.getCenter(_panel);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(0, 24));
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump();

    expect(tester.getCenter(_panel), start + const Offset(0, 48));
    expect(popup.progress.value, .5);
    expect(_opacity(tester), closeTo(.89, .001));

    await gesture.up(timeStamp: const Duration(milliseconds: 100));
    await tester.pumpFromStart(80);
    expect(
      tester.getCenter(_panel).dy,
      inExclusiveRange(start.dy, start.dy + 48),
    );
    expect(popup.progress.value, inExclusiveRange(0, .5));

    await tester.pump(
      GalleryMotion.popupRestore - const Duration(milliseconds: 80),
    );
    expect(tester.getCenter(_panel), start);
    expect(popup.progress.value, 0);
    expect(_opacity(tester), 1);
    expect(popup.dismissals, 0);
  });

  for (final (height, threshold) in [
    (300.0, 96.0),
    (600.0, 108.0),
    (900.0, 144.0),
  ]) {
    testWidgets('height $height commits once at $threshold dp', (tester) async {
      final popup = await _mount(tester, height: height);
      final start = tester.getCenter(_panel);
      final drag = await tester.startGesture(start);
      await drag.moveBy(Offset(0, threshold - 1));
      await tester.pump();
      expect(popup.progress.value, closeTo((threshold - 1) / threshold, .001));
      expect(popup.dismissals, 0);
      await drag.moveBy(const Offset(0, 1));
      await drag.up();
      await tester.pump();

      expect(popup.progress.value, 1);
      expect(_opacity(tester), closeTo(.78, .001));
      expect(popup.dismissals, 1);
      expect(tester.getCenter(_panel), start + Offset(0, threshold));

      popup.enabled.value = false;
      await tester.pump();
      expect(tester.getCenter(_panel), start + Offset(0, threshold));
      popup.enabled.value = true;
      await tester.pump();
      await tester.dragFrom(start + Offset(0, threshold), const Offset(0, 160));
      expect(popup.dismissals, 1);
    });
  }

  testWidgets('a deliberate downward fling can commit below the threshold', (
    tester,
  ) async {
    final popup = await _mount(tester);
    final drag = await tester.startGesture(tester.getCenter(_panel));
    for (var sample = 1; sample <= 4; sample++) {
      await drag.moveBy(
        const Offset(0, 9),
        timeStamp: Duration(milliseconds: sample * 7),
      );
    }
    expect(popup.progress.value, .375);
    await drag.up(timeStamp: const Duration(milliseconds: 29));
    expect(popup.dismissals, 1);
  });

  testWidgets('holding a fast short drag clears its release velocity', (
    tester,
  ) async {
    final popup = await _mount(tester);
    final drag = await tester.startGesture(tester.getCenter(_panel));
    for (var sample = 1; sample <= 4; sample++) {
      await drag.moveBy(
        const Offset(0, 9),
        timeStamp: Duration(milliseconds: sample * 7),
      );
    }
    expect(popup.progress.value, .375);
    await drag.up(
      timeStamp:
          const Duration(milliseconds: 29) +
          GalleryMotion.popupFlingSampleMaxAge,
    );
    await tester.pumpAndSettle();
    expect(popup.dismissals, 0);
    expect(popup.progress.value, 0);
  });

  testWidgets('a quick upward release restores a short downward drag', (
    tester,
  ) async {
    final popup = await _mount(tester);
    final drag = await tester.startGesture(tester.getCenter(_panel));
    await drag.moveBy(
      const Offset(0, 65),
      timeStamp: const Duration(milliseconds: 100),
    );
    for (var sample = 1; sample <= 3; sample++) {
      await drag.moveBy(
        const Offset(0, -8),
        timeStamp: Duration(milliseconds: 100 + sample * 5),
      );
    }
    await drag.up(timeStamp: const Duration(milliseconds: 116));
    await tester.pumpAndSettle();
    expect(popup.dismissals, 0);
    expect(popup.progress.value, 0);
  });

  testWidgets(
    'a scroll from inside the list owns the gesture through the top',
    (tester) async {
      final scroll = ScrollController(initialScrollOffset: 80);
      addTearDown(scroll.dispose);
      final popup = await _mount(tester, child: _list(scroll));
      final start = tester.getCenter(_panel);
      final drag = await tester.startGesture(start);
      await drag.moveBy(const Offset(0, 28));
      await drag.moveBy(const Offset(0, 180));
      await tester.pump();

      expect(scroll.offset, 0);
      expect(tester.getCenter(_panel), start);
      expect(popup.progress.value, 0);
      await drag.up();
      expect(popup.dismissals, 0);

      final pull = await tester.startGesture(start);
      // Scrollable's default DragStartBehavior.start consumes the initial slop.
      await pull.moveBy(const Offset(0, 24));
      await pull.moveBy(const Offset(0, 48));
      await tester.pump();
      expect(scroll.offset, 0);
      expect(tester.getCenter(_panel), start + const Offset(0, 48));
      expect(popup.progress.value, .5);

      await pull.moveBy(const Offset(0, -70));
      await tester.pump();
      expect(tester.getCenter(_panel), start);
      expect(scroll.offset, closeTo(22, .5));
      await pull.up();
      expect(popup.dismissals, 0);
    },
  );

  testWidgets('an inner vertical list gets priority while it can scroll back', (
    tester,
  ) async {
    final inner = ScrollController(initialScrollOffset: 60);
    final outer = ScrollController();
    addTearDown(inner.dispose);
    addTearDown(outer.dispose);
    final popup = await _mount(
      tester,
      child: ListView(
        controller: outer,
        children: [
          SizedBox(height: 240, child: _list(inner)),
          const SizedBox(height: 500),
        ],
      ),
    );
    final start = tester.getTopLeft(_panel) + const Offset(100, 100);
    final drag = await tester.startGesture(start);
    await drag.moveBy(const Offset(0, 25));
    await drag.moveBy(const Offset(0, 180));
    await drag.up();
    await tester.pumpAndSettle();
    expect(inner.offset, 0);
    expect(outer.offset, 0);
    expect(popup.dismissals, 0);

    outer.jumpTo(40);
    await tester.pumpAndSettle();
    final scrolledAncestor = await tester.startGesture(start);
    await scrolledAncestor.moveBy(const Offset(0, 25));
    await scrolledAncestor.moveBy(const Offset(0, 120));
    await scrolledAncestor.up();
    await tester.pumpAndSettle();
    expect(popup.progress.value, 0);
    expect(popup.dismissals, 0);

    outer.jumpTo(0);
    await tester.pumpAndSettle();
    final pull = await tester.startGesture(start);
    await pull.moveBy(const Offset(0, 25));
    await pull.moveBy(const Offset(0, 100));
    await pull.up();
    expect(popup.dismissals, 1);
  });

  testWidgets('horizontal scrolling stays with the nested horizontal list', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final popup = await _mount(
      tester,
      child: ListView(
        children: [
          SizedBox(
            height: 160,
            child: ListView.builder(
              controller: scroll,
              scrollDirection: Axis.horizontal,
              itemCount: 12,
              itemExtent: 80,
              itemBuilder: (_, _) => const SizedBox(),
            ),
          ),
          const SizedBox(height: 400),
        ],
      ),
    );
    final start = tester.getTopLeft(_panel) + const Offset(140, 60);
    final drag = await tester.startGesture(start);
    await drag.moveBy(const Offset(-30, 8));
    await drag.moveBy(const Offset(-80, 110));
    await drag.up();
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    expect(popup.progress.value, 0);
    expect(popup.dismissals, 0);
  });

  testWidgets('a short scrollable and its tap targets work inside the panel', (
    tester,
  ) async {
    var taps = 0;
    final popup = await _mount(
      tester,
      child: SingleChildScrollView(
        child: GestureDetector(
          onTap: () => taps++,
          child: const Text('Action'),
        ),
      ),
    );
    await tester.tap(find.text('Action'));
    expect(taps, 1);
    await tester.drag(find.text('Action'), const Offset(0, 115));
    expect(popup.dismissals, 1);
    expect(taps, 1);
  });

  testWidgets('system gesture edges and mouse drags leave the panel at rest', (
    tester,
  ) async {
    final popup = await _mount(
      tester,
      width: 800,
      systemInsets: const EdgeInsets.only(left: 24, right: 32),
    );
    final center = tester.getCenter(_panel);
    for (final x in [10.0, 790.0]) {
      await tester.dragFrom(Offset(x, center.dy), const Offset(0, 160));
    }
    await tester.dragFrom(
      center,
      const Offset(0, 160),
      kind: PointerDeviceKind.mouse,
    );
    expect(popup.dismissals, 0);
    expect(popup.progress.value, 0);
    expect(tester.getCenter(_panel), center);
  });

  testWidgets('侧栏缩小局部 MediaQuery 后仍按完整窗口识别右侧手势区', (tester) async {
    final popup = await _mount(
      tester,
      width: 800,
      railWidth: 208,
      systemInsets: const EdgeInsets.only(right: 32),
    );
    await tester.dragFrom(const Offset(790, 500), const Offset(0, 160));
    expect(popup.dismissals, 0);
    await tester.dragFrom(const Offset(720, 500), const Offset(0, 160));
    expect(popup.dismissals, 1);
  });

  testWidgets('a second touch anywhere cancels an in-progress drag', (
    tester,
  ) async {
    final popup = await _mount(tester);
    final start = tester.getCenter(_panel);
    final primary = await tester.startGesture(start);
    await primary.moveBy(const Offset(0, 105));
    expect(popup.progress.value, 1);
    final secondary = await tester.startGesture(const Offset(20, 20));
    await secondary.up();
    await primary.moveBy(const Offset(0, 30));
    await primary.up();
    await tester.pumpAndSettle();

    expect(popup.dismissals, 0);
    expect(popup.progress.value, 0);
    expect(tester.getCenter(_panel), start);
  });

  testWidgets('route disabling cancels a pull and requires a fresh touch', (
    tester,
  ) async {
    final popup = await _mount(tester);
    final start = tester.getCenter(_panel);
    final drag = await tester.startGesture(start);
    await drag.moveBy(const Offset(0, 105));
    expect(popup.progress.value, 1);

    popup.enabled.value = false;
    await tester.pump();
    expect(popup.progress.value, 0);
    expect(tester.getCenter(_panel), start);

    popup.enabled.value = true;
    await tester.pump();
    await drag.moveBy(const Offset(0, 60));
    await drag.up();
    expect(popup.dismissals, 0);
    await tester.drag(_panel, const Offset(0, 110));
    expect(popup.dismissals, 1);
  });

  testWidgets('reduced motion retains feedback and settles immediately', (
    tester,
  ) async {
    final popup = await _mount(tester, reduceMotion: true);
    final start = tester.getCenter(_panel);
    final drag = await tester.startGesture(start);
    await drag.moveBy(const Offset(0, 48));
    await tester.pump();
    expect(tester.getCenter(_panel), start);
    expect(popup.progress.value, .5);
    expect(_opacity(tester), closeTo(.89, .001));

    await drag.cancel();
    await tester.pump();
    expect(popup.progress.value, 0);
    expect(_opacity(tester), 1);
    expect(popup.dismissals, 0);
    await tester.drag(_panel, const Offset(0, 110));
    expect(popup.dismissals, 1);
  });
}

final _panel = find.byValueKey('popup panel');

double _opacity(WidgetTester tester) =>
    tester.widget<Opacity>(_panel.ancestor(find.byType(Opacity)).first).opacity;

Widget _list(ScrollController controller) => ListView.builder(
  controller: controller,
  itemCount: 30,
  itemExtent: 40,
  itemBuilder: (_, _) => const SizedBox(),
);

class _PopupHarness {
  final enabled = ValueNotifier(true);
  final progress = ValueNotifier(0.0);
  int dismissals = 0;
}

Future<_PopupHarness> _mount(
  WidgetTester tester, {
  double width = 300,
  double height = 400,
  bool reduceMotion = false,
  EdgeInsets systemInsets = EdgeInsets.zero,
  double railWidth = 0,
  Widget? child,
}) async {
  tester.useGallerySize(const Size(800, 1000), dimensionsOnly: true);
  tester.view.systemGestureInsets = FakeViewPadding(
    left: systemInsets.left,
    right: systemInsets.right,
  );
  addTearDown(tester.view.resetSystemGestureInsets);
  final popup = _PopupHarness();
  addTearDown(popup.enabled.dispose);
  addTearDown(popup.progress.dispose);
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(
          size: Size(800 - railWidth, 1000),
          systemGestureInsets: systemInsets,
          disableAnimations: reduceMotion,
        ),
        child: ScrollConfiguration(
          behavior: const ScrollBehavior(),
          child: Stack(
            children: [
              Positioned.fill(
                child: ValueListenableBuilder(
                  valueListenable: popup.progress,
                  builder: (_, progress, child) =>
                      Opacity(opacity: 1 - progress, child: child),
                  child: const ColoredBox(color: Color(0x8a000000)),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(left: railWidth),
                child: Center(
                  child: ValueListenableBuilder(
                    valueListenable: popup.enabled,
                    builder: (_, enabled, child) => GalleryPopupDrag(
                      enabled: enabled,
                      onDismiss: () => popup.dismissals++,
                      onProgressChanged: (value) =>
                          popup.progress.value = value,
                      child: child!,
                    ),
                    child: SizedBox(
                      key: const ValueKey('popup panel'),
                      width: width,
                      height: height,
                      child: ColoredBox(
                        color: const Color(0xffeeeeee),
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  return popup;
}
