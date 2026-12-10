import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_popup.dart';

void main() {
  testWidgets('popup drag moves the painted panel and fades the route scrim', (
    tester,
  ) async {
    final route = await _openPopup(tester);
    await tester.pumpAndSettle();
    final panel = find
        .ancestor(
          of: find.text('弹窗正文'),
          matching: find.byWidgetPredicate(
            (widget) => widget is Material && widget.type == MaterialType.card,
          ),
        )
        .first;
    final initialY = tester.getTopLeft(panel).dy;
    final scrim = find.byWidgetPredicate(
      (widget) =>
          widget is ModalBarrier && widget.semanticsLabel == route.barrierLabel,
    );
    final initialAlpha = tester.widget<ModalBarrier>(scrim).color!.a;
    final gesture = await tester.startGesture(tester.getCenter(panel));
    await gesture.moveBy(const Offset(0, 24));
    await gesture.moveBy(const Offset(0, 42));
    await tester.pump();
    expect(tester.getTopLeft(panel).dy, greaterThan(initialY));
    expect(tester.widget<ModalBarrier>(scrim).color!.a, lessThan(initialAlpha));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(panel).dy, initialY);
    expect(tester.widget<ModalBarrier>(scrim).color!.a, initialAlpha);
    expect(route.isCurrent, isTrue);
  });

  testWidgets('predictive popup cancel restores and commit resumes position', (
    tester,
  ) async {
    final route = await _openPopup(tester);
    await tester.pumpAndSettle();
    final content = find.text('弹窗正文');
    final initialY = tester.getTopLeft(content).dy;
    route.handleStartBackGesture(progress: 1);
    route.handleUpdateBackGestureProgress(progress: .55);
    await tester.pump();
    expect(tester.getTopLeft(content).dy, greaterThan(initialY));
    route.handleCancelBackGesture();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(content).dy, initialY);
    expect(route.popGestureInProgress, isFalse);

    route.handleStartBackGesture(progress: 1);
    route.handleUpdateBackGestureProgress(progress: .6);
    await tester.pump();
    final previewY = tester.getTopLeft(content).dy;
    route.handleCommitBackGesture();
    await tester.pump();
    expect(tester.getTopLeft(content).dy, closeTo(previewY, .01));
    await tester.pump(GalleryMotion.popupExit);
    await tester.pumpAndSettle();
    expect(content, findsNothing);
  });
}

Future<GalleryDialogRoute<void>> _openPopup(WidgetTester tester) async {
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: navigator,
      home: const Scaffold(body: Text('主页')),
    ),
  );
  final route = GalleryDialogRoute<void>(
    context: navigator.currentContext!,
    useSurfaceTransition: true,
    builder: (context) => const GalleryPanelDialog(
      child: SizedBox(
        width: 280,
        height: 240,
        child: Center(child: Text('弹窗正文')),
      ),
    ),
  );
  navigator.currentState!.push(route);
  await tester.pump();
  return route;
}
