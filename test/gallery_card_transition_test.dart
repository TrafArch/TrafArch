import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';

import 'support/gallery_back_gesture.dart';
import 'support/gallery_knowledge_fixture.dart';

class _Faces implements GalleryFaceStore {
  final reads = <String, Future<GalleryFaceSnapshot?>>{};

  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async => reads[cardId];
  @override
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot) async {}
  @override
  Future<void> delete(String cardId) async {}
}

void main() {
  late GalleryController controller;
  late GalleryPreferences preferences;

  setUp(() {
    controller = GalleryController(GalleryData(galleryKnowledgeFixture()));
    preferences = GalleryPreferences(faceStore: _Faces());
    controller.navigate(GalleryPage.cards);
  });
  tearDown(() {
    controller.dispose();
    preferences.dispose();
  });

  Future<void> mount(WidgetTester tester, {bool reduce = false}) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduce);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      GalleryApp(controller: controller, preferences: preferences),
    );
    await tester.pumpAndSettle();
  }

  Finder source(String id) => find.byKey(ValueKey('wallet-card-$id'));
  Finder flight(String id) => find.byKey(ValueKey('wallet-card-flight-$id'));

  testWidgets(
    'wallet card flies between measured endpoints in both directions',
    (tester) async {
      await mount(tester);
      final card = controller.savedCards.first;
      final before = tester.getRect(source(card.id));
      await tester.tap(source(card.id));
      await tester.pump();
      expect(tester.getRect(flight(card.id)), before);
      await tester.pump(const Duration(milliseconds: 60));
      expect(flight(card.id), findsOneWidget);
      final intermediate = tester.getRect(flight(card.id));
      expect(intermediate.height, greaterThan(before.height));
      expect(intermediate.top, lessThan(before.top));
      final row = find.byKey(const ValueKey('wallet-flight-row'));
      final detail = find.byKey(const ValueKey('wallet-flight-detail'));
      expect(tester.widget<Opacity>(row).opacity, inExclusiveRange(0, 1));
      expect(tester.widget<Opacity>(detail).opacity, inExclusiveRange(0, 1));
      expect(intermediate.height, greaterThan(300));
      await tester.pump(const Duration(milliseconds: 155));
      expect(tester.widget<Opacity>(detail).opacity, 1);
      expect(tester.getRect(flight(card.id)).height, greaterThan(800));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(flight(card.id)),
        const Rect.fromLTWH(0, 0, 412, 892),
      );
      expect(row, findsNothing);
      expect(controller.page, GalleryPage.detail);
      controller.back();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(flight(card.id), findsOneWidget);
      await tester.pumpAndSettle();
      expect(controller.page, GalleryPage.cards);
      expect(tester.getRect(source(card.id)), before);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('predictive return cancels then commits a single card flight', (
    tester,
  ) async {
    await mount(tester);
    final card = controller.savedCards.first;
    await tester.tap(source(card.id));
    await tester.pumpAndSettle();
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .4);
    expect(flight(card.id), findsOneWidget);
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.detail);
    expect(
      tester.getRect(flight(card.id)),
      const Rect.fromLTWH(0, 0, 412, 892),
    );
    expect(find.byKey(const ValueKey('wallet-flight-scrim')), findsNothing);
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .6);
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.cards);
    expect(controller.navigationStack.length, 1);
    expect(flight(card.id), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长卡名缩短后，返回卡包的转场使用新卡名和最新行高', (tester) async {
    final card = controller.savedCards.first;
    final oldName = card.name = '工作日早高峰的公交和地铁通勤卡' * 3;
    await mount(tester);
    final before = tester.getRect(source(card.id));
    await tester.tap(source(card.id));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('${card.name} 管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '通勤卡');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(card.name, '通勤卡');
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 230));
    final row = find.byKey(const ValueKey('wallet-flight-row'));
    expect(controller.page, GalleryPage.cards);
    expect(row, findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(
      find.descendant(of: row, matching: find.text(oldName)),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.text('通勤卡')),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(source(card.id)).height, lessThan(before.height));
    expect(tester.takeException(), isNull);
  });

  testWidgets('同卡档案刷新后预测性返回展示最新卡面，取消后继续查看原详情', (tester) async {
    await mount(tester);
    final card = controller.savedCards.first;
    await tester.tap(source(card.id));
    await tester.pumpAndSettle();

    final updated = GalleryCard.preview(card)
      ..name = '地铁换乘公交工作日通勤卡' * 3
      ..rawBalance = '88.01';
    controller.update(() {
      controller.cards[controller.cards.indexOf(card)] = updated;
    });
    await tester.pumpAndSettle();
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .8);
    final row = find.byKey(const ValueKey('wallet-flight-row'));
    for (final text in [updated.name, '88.01']) {
      expect(
        find.descendant(of: row, matching: find.text(text)),
        findsOneWidget,
      );
    }
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.detail);
    expect(controller.selectedCard, same(updated));
    // A live archive update replaces the row object even for the same ID.
    controller.back();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final target = tester.getRect(source(card.id));
    final viewport = tester.getRect(
      find.byKey(const ValueKey('wallet-flight-scrim')),
    );
    final returning = tester.getRect(flight(card.id));
    final progress =
        (returning.width - target.width) / (viewport.width - target.width);
    expect(
      returning.height,
      closeTo(Rect.lerp(target, viewport, progress)!.height, .1),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('预测性返回停在预览期间同卡档案刷新，转场同步最新名称和余额', (tester) async {
    await mount(tester);
    final card = controller.savedCards.first;
    await tester.tap(source(card.id));
    await tester.pumpAndSettle();
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .8);
    final row = find.byKey(const ValueKey('wallet-flight-row'));
    Finder inRow(String value) =>
        find.descendant(of: row, matching: find.text(value));
    expect(inRow(card.name), findsOneWidget);

    final updated = GalleryCard.preview(card)
      ..name = '通勤卡资料已核实'
      ..rawBalance = '88.01';
    controller.update(() {
      controller.cards[controller.cards.indexOf(card)] = updated;
    });
    await tester.pumpAndSettle();
    expect(inRow(updated.name), findsOneWidget);
    expect(inRow('88.01'), findsOneWidget);
    expect(inRow(card.name), findsNothing);
    final name = tester.widget<Text>(inRow(updated.name));
    await sendBackGesture(tester, 'updateBackGestureProgress', .9);
    expect(tester.widget<Text>(inRow(updated.name)), same(name));
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.cards);
    expect(find.text(updated.name), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预测性返回停留期间同卡图片恢复，预览跟随卡面且不重置手势', (tester) async {
    final card = controller.savedCards.first;
    final pending = Completer<GalleryFaceSnapshot?>();
    (preferences.faceStore as _Faces).reads[card.id] = pending.future;
    await mount(tester);
    await tester.tap(source(card.id));
    await tester.pumpAndSettle();
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .8);
    final preview = find.byKey(const ValueKey('wallet-flight-row'));
    final image = find.byKey(const ValueKey('face-source-image'));
    final previewImage = find.descendant(of: preview, matching: image);
    expect(preview, findsOneWidget);
    expect(previewImage, findsNothing);
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jP1sAAAAASUVORK5CYII=',
    );
    pending.complete(
      GalleryFaceSnapshot(
        image: bytes,
        width: 1,
        height: 1,
        detail: const GalleryFaceCrop(),
        list: const GalleryFaceCrop(),
      ),
    );
    await tester.pumpAndSettle();
    expect(card.image, same(bytes));
    expect(previewImage, findsOneWidget);
    final rendered = tester.widget<Image>(previewImage);
    expect((rendered.image as MemoryImage).bytes, same(bytes));
    await sendBackGesture(tester, 'updateBackGestureProgress', .9);
    expect(previewImage, findsOneWidget);
    await sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.detail);
    expect(image, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预测性返回停留时切换窗口，预览按当前卡包位置和手势进度对齐', (tester) async {
    await mount(tester);
    final card = controller.savedCards.first;
    await tester.tap(source(card.id));
    await tester.pumpAndSettle();
    await sendBackGesture(tester, 'startBackGesture');
    await sendBackGesture(tester, 'updateBackGestureProgress', .8);
    final scrim = find.byKey(const ValueKey('wallet-flight-scrim'));
    for (final size in const [Size(1200, 900), Size(412, 892)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      final expected = Rect.lerp(
        tester.getRect(source(card.id)),
        tester.getRect(scrim),
        .2,
      )!;
      final actual = tester.getRect(flight(card.id));
      expect(actual.left, closeTo(expected.left, .1));
      expect(actual.top, closeTo(expected.top, .1));
      expect(actual.width, closeTo(expected.width, .1));
      expect(actual.height, closeTo(expected.height, .1));
    }
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.cards);
    expect(source(card.id).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rapid reverse cleans the flight and allows reopening', (
    tester,
  ) async {
    await mount(tester);
    final card = controller.savedCards.first;
    await tester.tap(source(card.id));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    controller.back();
    await tester.pumpAndSettle();
    expect(flight(card.id), findsNothing);
    await tester.tap(source(card.id));
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.detail);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion opens the detail with no flight', (tester) async {
    await mount(tester, reduce: true);
    final card = controller.savedCards.first;
    await tester.tap(source(card.id));
    await tester.pumpAndSettle();
    expect(flight(card.id), findsNothing);
    expect(controller.page, GalleryPage.detail);
    expect(tester.takeException(), isNull);
  });

  testWidgets('direct navigation from the wallet does not start a flight', (
    tester,
  ) async {
    await mount(tester);
    final card = controller.savedCards.first;
    expect(source(card.id).hitTestable(), findsOneWidget);
    controller.openCard(card);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(flight(card.id), findsNothing);
    await tester.pumpAndSettle();
    expect(controller.page, GalleryPage.detail);
    expect(tester.takeException(), isNull);
  });
}
