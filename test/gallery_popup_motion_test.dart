import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';

import 'support/gallery_capture.dart';

void main() {
  late GalleryController controller;
  final captureDir = Platform.environment['GALLERY_POPUP_CAPTURE_DIR'];
  GlobalKey? captureBoundary;

  Future<void> capture(WidgetTester tester, String name) async {
    if (captureDir == null) return;
    await prepareGalleryCapture(tester, outputDirectory: captureDir);
    await tester.pump();
    await captureGalleryFrame(
      tester,
      boundary: captureBoundary!,
      name: name,
      outputDirectory: captureDir,
    );
  }

  setUp(() {
    final data = jsonDecode(
      File('assets/gallery/fixtures.json').readAsStringSync(),
    ) as GalleryRecord;
    for (final card in data['cards'] as List) {
      card['pan'] = '**** **** **** 0000';
      card['tail'] = '0000';
    }
    controller = GalleryController(GalleryData(data));
  });

  tearDown(() => controller.dispose());

  final surface = find.byKey(const ValueKey('gallery-modal-surface'));
  final reveal = find.byKey(const ValueKey('gallery-popup-reveal'));

  Future<void> mountApp(
    WidgetTester tester, {
    GlobalKey? boundary,
    bool reduced = false,
    GalleryPage page = GalleryPage.cards,
  }) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    controller.navigate(page);
    final app = GalleryApp(controller: controller);
    captureBoundary = boundary ?? (captureDir == null ? null : GlobalKey());
    await tester.pumpWidget(
      captureBoundary == null
          ? app
          : RepaintBoundary(key: captureBoundary, child: app),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openCardOverlay(
    WidgetTester tester,
    String action, {
    GlobalKey? boundary,
    bool reduced = false,
  }) async {
    await mountApp(tester, boundary: boundary, reduced: reduced);
    await tester.tap(find.byKey(const ValueKey('wallet-card-suica')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Suica 管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await tester.pump();
  }

  testWidgets('重命名与删除共用居中揭示，菜单与半模态不套用', (tester) async {
    await openCardOverlay(tester, '重命名');
    await tester.pump(const Duration(milliseconds: 0));
    expect(reveal, findsOneWidget);
    // A single clip owns the reveal; the overlay must not wrap it twice.
    expect(
      find.byKey(const ValueKey('gallery-confirmation-viewport')),
      findsNothing,
    );
    final early = tester.getRect(surface).height;
    await tester.pump(const Duration(milliseconds: 90));
    final middle = tester.getRect(surface).height;
    await tester.pumpAndSettle();
    final settled = tester.getRect(surface).height;
    expect(early, lessThan(settled));
    expect(middle, lessThanOrEqualTo(settled));
    controller.back();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Suica 管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除本卡'));
    await tester.pump();
    expect(reveal, findsOneWidget);
    final deleteEarly = tester.getRect(surface).height;
    await tester.pump(const Duration(milliseconds: 90));
    await capture(tester, 'delete-enter-90ms');
    await tester.pumpAndSettle();
    await capture(tester, 'delete-settled');
    expect(deleteEarly, lessThan(tester.getRect(surface).height));
    controller.back();
    await tester.pumpAndSettle();

    // 锚点菜单不属于居中弹窗，不套用该揭示。
    await tester.tap(find.byTooltip('Suica 管理'));
    await tester.pumpAndSettle();
    expect(reveal, findsNothing);
    controller.back();
    await tester.pumpAndSettle();
  });

  void expectSurfaceClip(WidgetTester tester, Finder panel, double progress) {
    expect(reveal, findsOneWidget);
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
    final clips = tester.layers.whereType<ClipRectLayer>().where(
      (layer) =>
          (layer.clipRect!.width - expected.width).abs() < .01 &&
          (layer.clipRect!.height - expected.height).abs() < .01,
    );
    expect(clips, hasLength(1));
    expect(clips.single.clipRect!.center, expected.center);
  }

  testWidgets('退出复用同一布局并向中心收起', (tester) async {
    await openCardOverlay(tester, '重命名');
    await tester.pumpAndSettle();
    final settled = tester.getRect(surface);
    final layoutSize = tester.getSize(surface);
    controller.back();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(reveal, findsOneWidget);
    final leaving = tester.getRect(surface);
    expect(tester.getSize(surface), layoutSize);
    expect(leaving.height, lessThan(settled.height));
    expectSurfaceClip(
      tester,
      surface,
      GalleryMotion.popupExitCurve.flipped.transform(1 - 60 / 180),
    );
    await tester.pumpAndSettle();
    expect(reveal, findsNothing);
    expect(surface, findsNothing);
  });

  testWidgets('减少动态效果不裁切也不缩放', (tester) async {
    await openCardOverlay(tester, '重命名', reduced: true);
    expect(reveal, findsNothing);
    final entry = tester.getRect(surface);
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getRect(surface), entry);
    await tester.pumpAndSettle();
    expect(tester.getRect(surface), entry);
  });

  testWidgets('save commits once during route dismissal', (tester) async {
    controller.hasRead = true;
    controller.readState = GalleryReadState.success;
    controller.logsEnabled = true;
    await mountApp(tester, page: GalleryPage.home);
    await tester.tap(find.text('保存卡片'));
    await tester.pump();
    final initialSize = tester.getSize(surface);
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.getSize(surface), initialSize);
    await capture(tester, 'save-enter-90ms');
    expectSurfaceClip(
      tester,
      surface,
      GalleryMotion.popupEnterCurve.transform(90 / 260),
    );
    await tester.pumpAndSettle();
    await capture(tester, 'save-settled');
    await tester.enterText(find.byType(TextField), '测试保存');
    await tester.tap(find.text('确认'));
    await tester.tap(find.text('确认'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await capture(tester, 'save-exit-60ms');
    await tester.pumpAndSettle();
    expect(controller.current.name, '测试保存');
    expect(controller.current.saved, isTrue);
    expect(
      controller.logs.where((log) => log.endsWith('保存模拟卡片')),
      hasLength(1),
    );
  });

  testWidgets('rename predictive cancellation preserves its draft', (
    tester,
  ) async {
    controller.logsEnabled = true;
    await openCardOverlay(tester, '重命名');
    await tester.pumpAndSettle();
    final originalName = controller.selectedCard.name;
    final field = tester.widget<TextField>(find.byType(TextField));
    await tester.enterText(find.byType(TextField), '未提交名称');
    final route = ModalRoute.of(tester.element(surface))!;
    route.handleStartBackGesture(progress: 1);
    route.handleUpdateBackGestureProgress(progress: .55);
    await tester.pump();
    route.handleCancelBackGesture();
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller,
      same(field.controller),
    );
    expect(find.text('未提交名称'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(controller.selectedCard.name, originalName);
    expect(controller.logs.where((log) => log.endsWith('重命名模拟卡片')), isEmpty);
  });

  testWidgets('calendar uses one surface and preserves the chosen range', (
    tester,
  ) async {
    await mountApp(tester);
    controller.openCard(controller.current);
    controller.update(() => controller.detailTab = 1);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('spending-period-custom')));
    await tester.pump();
    final panel = find
        .ancestor(
          of: find.text('选择消费日期'),
          matching: find.byWidgetPredicate(
            (widget) => widget is Material && widget.type == MaterialType.card,
          ),
        )
        .first;
    final size = tester.getSize(panel);
    await tester.pump(const Duration(milliseconds: 90));
    expectSurfaceClip(
      tester,
      panel,
      GalleryMotion.popupEnterCurve.transform(90 / 260),
    );
    expect(tester.getSize(panel), size);
    await capture(tester, 'date-enter-90ms');
    await tester.pumpAndSettle();
    await capture(tester, 'date-settled');
    await tester.tap(find.byKey(const ValueKey('range-day-2026-10-26')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('range-day-2026-10-27')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('range-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expectSurfaceClip(
      tester,
      panel,
      GalleryMotion.popupExitCurve.flipped.transform(1 - 60 / 180),
    );
    await capture(tester, 'date-exit-60ms');
    await tester.pumpAndSettle();
    expect(find.text('2026-10-26 ～ 2026-10-27'), findsOneWidget);
  });

  if (captureDir != null) {
    testWidgets('capture centered popup enter, mid, settled and exit', (
      tester,
    ) async {
      await prepareGalleryCapture(tester, outputDirectory: captureDir);
      final boundary = GlobalKey();
      await openCardOverlay(tester, '重命名', boundary: boundary);
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'rename-enter-0ms',
        outputDirectory: captureDir,
      );
      await tester.pump(const Duration(milliseconds: 90));
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'rename-enter-90ms',
        outputDirectory: captureDir,
      );
      await tester.pumpAndSettle();
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'rename-settled',
        outputDirectory: captureDir,
      );
      controller.back();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'rename-exit-60ms',
        outputDirectory: captureDir,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
