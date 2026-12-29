import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';

import 'support/gallery_popup_geometry.dart';
import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_capture.dart';
import 'support/gallery_fixture.dart';

void main() {
  late GalleryController controller;
  final captureDir = Platform.environment['GALLERY_POPUP_CAPTURE_DIR'];
  GlobalKey? captureBoundary;

  final captureFrame = galleryFrameRecorder(captureDir);

  Future<void> capture(WidgetTester tester, String name) async {
    if (captureDir == null) return;
    await prepareGalleryCapture(tester, outputDirectory: captureDir);
    await tester.pump();
    await captureFrame(tester, captureBoundary!, name);
  }

  setUp(() {
    final data = gallerySample();
    for (final card in data['cards'] as List) {
      card['pan'] = '**** **** **** 0000';
      card['tail'] = '0000';
    }
    controller = GalleryController(GalleryData(data));
  });

  tearDown(() => controller.dispose());

  final surface = find.byValueKey('gallery-modal-surface');
  final reveal = find.byValueKey('gallery-popup-reveal');

  Future<void> mountApp(
    WidgetTester tester, {
    GlobalKey? boundary,
    bool reduced = false,
    GalleryPage page = GalleryPage.cards,
  }) async {
    tester.useGallerySize(const Size(412, 892));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    controller.navigate(page);
    final app = GalleryApp(controller: controller);
    captureBoundary = boundary ?? (captureDir == null ? null : GlobalKey());
    await tester.mountAndSettle(
      captureBoundary == null
          ? app
          : RepaintBoundary(key: captureBoundary, child: app),
    );
  }

  Future<void> openCardOverlay(
    WidgetTester tester,
    String action, {
    GlobalKey? boundary,
    bool reduced = false,
  }) async {
    await mountApp(tester, boundary: boundary, reduced: reduced);
    await tester.tapAndSettle(find.byValueKey('wallet-card-suica'));
    await tester.tapAndSettle(find.byTooltip('Suica 管理'));
    await tester.tapAndPump(find.text(action));
  }

  testWidgets('重命名与删除共用居中揭示，菜单与半模态不套用', (tester) async {
    await openCardOverlay(tester, '重命名');
    await tester.pump(const Duration(milliseconds: 0));
    expect(reveal, findsOneWidget);
    // A single clip owns the reveal; the overlay must not wrap it twice.
    expect(find.byValueKey('gallery-confirmation-viewport'), findsNothing);
    final early = tester.getRect(surface).height;
    await tester.pump(const Duration(milliseconds: 90));
    final middle = tester.getRect(surface).height;
    await tester.pumpAndSettle();
    final settled = tester.getRect(surface).height;
    expect(early, lessThan(settled));
    expect(middle, lessThanOrEqualTo(settled));
    controller.back();
    await tester.pumpAndSettle();

    await tester.tapAndSettle(find.byTooltip('Suica 管理'));
    await tester.tapAndPump(find.text('删除本卡'));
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
    await tester.tapAndSettle(find.byTooltip('Suica 管理'));
    expect(reveal, findsNothing);
    controller.back();
    await tester.pumpAndSettle();
  });

  void expectSurfaceClip(WidgetTester tester, Finder panel, double progress) {
    expect(reveal, findsOneWidget);
    final (_, expected) = galleryRevealRects(tester, panel, reveal, progress);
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
    await tester.pumpFromStart(60);
    expect(reveal, findsOneWidget);
    final leaving = tester.getRect(surface);
    expect(tester.getSize(surface), layoutSize);
    expect(leaving.height, lessThan(settled.height));
    expectSurfaceClip(tester, surface, popupExit60ms);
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
    await tester.tapAndPump(find.text('保存卡片'));
    final initialSize = tester.getSize(surface);
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.getSize(surface), initialSize);
    await capture(tester, 'save-enter-90ms');
    expectSurfaceClip(tester, surface, popupEnter90ms);
    await tester.pumpAndSettle();
    await capture(tester, 'save-settled');
    await tester.enterText(find.byType(TextField), '测试保存');
    await tester.tap(find.text('确认'));
    await tester.tap(find.text('确认'), warnIfMissed: false);
    await tester.pumpFromStart(60);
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
    await tester.tapAndPump(find.byValueKey('spending-period-custom'));
    final panel = galleryDialogCard('选择消费日期');
    final size = tester.getSize(panel);
    await tester.pump(const Duration(milliseconds: 90));
    expectSurfaceClip(tester, panel, popupEnter90ms);
    expect(tester.getSize(panel), size);
    await capture(tester, 'date-enter-90ms');
    await tester.pumpAndSettle();
    await capture(tester, 'date-settled');
    await tester.tapAndPump(find.byValueKey('range-day-2026-10-26'));
    await tester.tapAndPump(find.byValueKey('range-day-2026-10-27'));
    await tester.tapAndPump(find.byValueKey('range-confirm'), advanceMs: 60);
    expectSurfaceClip(tester, panel, popupExit60ms);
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
      await captureFrame(tester, boundary, 'rename-enter-0ms');
      await tester.pump(const Duration(milliseconds: 90));
      await captureFrame(tester, boundary, 'rename-enter-90ms');
      await tester.pumpAndSettle();
      await captureFrame(tester, boundary, 'rename-settled');
      controller.back();
      await tester.pumpFromStart(60);
      await captureFrame(tester, boundary, 'rename-exit-60ms');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
