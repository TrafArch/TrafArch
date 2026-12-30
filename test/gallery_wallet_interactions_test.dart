import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_fixture.dart';

void main() {
  late GalleryController c;
  setUp(() {
    c = sampleGalleryController()..monet = false;
  });
  tearDown(() => c.dispose());

  Future<void> mount(WidgetTester tester, {bool reduced = false}) async {
    tester.useGallerySize(const Size(360, 1000));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    c.navigate(GalleryPage.cards);
    await tester.mountAndSettle(GalleryApp(controller: c));
  }

  void expectWalletOrder(List<String> ids) {
    expect(c.savedCards.map((card) => card.id), ids);
  }

  test(
    'reordering only saved slots retains card objects, selection and reset',
    () {
      final original = List.of(c.cards);
      c.selectedCardId = 'suica';
      c.reorderSavedCards(0, 2);
      expectWalletOrder(['suica', 'octopus', 'shenzhen']);
      expect(c.cards.first, same(original.first));
      expect(c.selectedCard, same(original[2]));
      c.reorderSavedCards(2, 0);
      expect(c.cards, original);
      c.reorderSavedCards(-1, 0);
      c.reorderSavedCards(0, 99);
      expect(c.cards, original);
      c.reorderSavedCards(1, 0);
      c.reset();
      expectWalletOrder(['shenzhen', 'suica', 'octopus']);
    },
  );

  testWidgets('drag dots require a long press and animate a real reorder', (
    tester,
  ) async {
    await mount(tester);
    final handle = find.byValueKey('wallet-drag-shenzhen');
    await tester.tapAndSettle(handle);
    expect(c.page, GalleryPage.cards);
    final start = tester.getCenter(handle);
    final targetY =
        tester.getBottomLeft(find.byValueKey('wallet-card-octopus')).dy +
        tester.getSize(find.byValueKey('wallet-card-shenzhen')).height;
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveTo(Offset(start.dx, targetY));
    await tester.pump(const Duration(milliseconds: 300));
    await gesture.moveBy(const Offset(0, 1));
    await tester.pump(const Duration(milliseconds: 300));
    expect(c.page, GalleryPage.cards);
    await gesture.up();
    await tester.pumpAndSettle();
    expectWalletOrder(['suica', 'octopus', 'shenzhen']);
    expect(
      tester.getTopLeft(find.byValueKey('wallet-card-shenzhen')).dy,
      greaterThan(tester.getTopLeft(find.byValueKey('wallet-card-octopus')).dy),
    );
    c.navigate(GalleryPage.home);
    await tester.pumpAndSettle();
    c.navigate(GalleryPage.cards);
    await tester.pumpAndSettle();
    expect(c.savedCards.first.id, 'suica');
    await tester.tapAndSettle(find.byValueKey('wallet-card-suica'));
    expect(c.page, GalleryPage.detail);
    expect(c.selectedCard.id, 'suica');
    expect(find.byTooltip('Suica 管理'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    'undo retains the original object and position and rejects stale removals',
    () {
      c.reorderSavedCards(2, 0);
      final card = c.savedCards[1];
      final image = card.image = File('assets/icon/app_icon.png')
          .readAsBytesSync();
      card.name = '我的通勤卡';
      card.face = 'amber';
      final rawBalance = card.rawBalance;
      final ledger = jsonEncode(c.ledger(card));
      final removed = c.deleteCard(card)!;
      c.reorderSavedCards(0, 1);
      expect(c.restoreCard(removed), isTrue);
      expectWalletOrder(['suica', 'shenzhen', 'octopus']);
      expect(c.savedCards[1], same(card));
      expect(card.image, same(image));
      expect(card.name, '我的通勤卡');
      expect(card.face, 'amber');
      expect(card.rawBalance, rawBalance);
      expect(jsonEncode(c.ledger(card)), ledger);
      expect(c.restoreCard(removed), isFalse);
      final newer = c.deleteCard(card)!;
      expect(c.restoreCard(removed), isFalse);
      expect(c.restoreCard(newer), isTrue);
      final stale = c.deleteCard(card)!;
      c.reset();
      expect(c.restoreCard(stale), isFalse);
      expectWalletOrder(['shenzhen', 'suica', 'octopus']);
    },
  );

  Future<void> reveal(WidgetTester tester, String id) async {
    final row = tester.rectByValueKey('wallet-card-$id');
    await tester.dragFrom(
      Offset(row.center.dx, row.top + 24),
      const Offset(-280, 0),
    );
    await tester.pumpFromStart(400);
    expect(find.byValueKey('wallet-delete-$id').hitTestable(), findsOneWidget);
  }

  testWidgets('卡包只响应从系统手势区内侧开始的左滑', (tester) async {
    tester.view.systemGestureInsets = const FakeViewPadding(right: 64);
    await mount(tester);
    final row = tester.rectByValueKey('wallet-card-shenzhen');
    await tester.dragFrom(
      row.centerRight - const Offset(10, 0),
      const Offset(-220, 0),
    );
    await tester.pumpAndSettle();
    expect(find.byValueKey('wallet-delete-shenzhen'), findsNothing);
    await reveal(tester, 'shenzhen');
  });

  testWidgets('left swipe also reveals 更换卡面 on wallet cards', (tester) async {
    await mount(tester);
    final card = c.savedCards.first;
    await reveal(tester, card.id);
    final face = find.byValueKey('wallet-face-${card.id}');
    expect(face.hitTestable(), findsOneWidget);
    await tester.tapAndSettle(face);
    expect(c.overlay, GalleryOverlay.face);
    expect(c.selectedCard.id, card.id);
    expect(find.byTooltip('关闭'), findsOneWidget);
    await tester.tapAndSettle(find.byTooltip('关闭'));
    expect(c.overlay, isNull);
    expect(c.savedCards, hasLength(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'wallet confirms before removing a row and undo expands the same card',
    (tester) async {
      final card = c.savedCards.first;
      final image = card.image = File('assets/icon/app_icon.png')
          .readAsBytesSync();
      await mount(tester);
      final row = find.byValueKey('wallet-item-${card.id}');
      final originalHeight = tester.getSize(row).height;
      final next = find.byValueKey('wallet-item-suica');
      final nextY = tester.getTopLeft(next).dy;
      await reveal(tester, card.id);
      expect(c.savedCards, hasLength(3));
      expect(find.text('撤回'), findsNothing);
      await tester.tapAndSettle(find.byValueKey('wallet-delete-${card.id}'));
      expect(c.overlay, GalleryOverlay.delete);
      expect(c.savedCards, hasLength(3));
      expect(tester.getSize(row).height, originalHeight);
      expect(tester.getTopLeft(next).dy, nextY);
      await tester.tapAndSettle(find.text('取消'));
      expect(c.savedCards, hasLength(3));
      await reveal(tester, card.id);
      await tester.tapAndPump(
        find.byValueKey('wallet-delete-${card.id}'),
        advanceMs: 70,
      );
      final dialog = find.byValueKey('gallery-modal-surface');
      final popupReveal = find.byValueKey('gallery-popup-reveal');
      final openingSize = tester.getSize(dialog);
      double visibleHeight() {
        final transition = tester.renderObject<RenderProxyBox>(popupReveal);
        final clip = transition.describeApproximatePaintClip(transition.child!);
        return clip?.height ?? tester.getRect(dialog).height;
      }

      final openingHeight = visibleHeight();
      final dialogBody = tester.element(find.textContaining('将删除本卡'));
      final previousRebuildHook = debugOnRebuildDirtyWidget;
      var bodyRebuilds = 0;
      debugOnRebuildDirtyWidget = (element, builtBefore) {
        previousRebuildHook?.call(element, builtBefore);
        if (identical(element, dialogBody)) bodyRebuilds++;
      };
      try {
        await tester.pump(const Duration(milliseconds: 70));
        expect(visibleHeight(), greaterThan(openingHeight));
      } finally {
        debugOnRebuildDirtyWidget = previousRebuildHook;
      }
      expect(bodyRebuilds, 0);
      await tester.pumpAndSettle();
      final openSize = tester.getSize(dialog);
      expect(openingSize, openSize);
      expect(openingHeight, lessThan(openSize.height));
      final deleteButton = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '删除卡片'),
      );
      expect(
        deleteButton.style!.backgroundColor!.resolve({}),
        Theme.of(tester.element(find.text('删除卡片')))
            .extension<GalleryTokens>()!
            .dangerFill,
      );
      expect(
        deleteButton.style!.foregroundColor!.resolve({}),
        Theme.of(tester.element(find.text('删除卡片')))
            .extension<GalleryTokens>()!
            .onDangerFill,
      );
      await tester.tapAndPump(find.text('删除卡片'));
      final departure = find.byValueKey('wallet-departure-${card.id}');
      final neighbor = tester.element(next);
      var neighborRebuilds = 0;
      debugOnRebuildDirtyWidget = (element, builtBefore) {
        previousRebuildHook?.call(element, builtBefore);
        if (identical(element, neighbor)) neighborRebuilds++;
      };
      try {
        await tester.pump(const Duration(milliseconds: 55));
        await tester.pump(const Duration(milliseconds: 55));
      } finally {
        debugOnRebuildDirtyWidget = previousRebuildHook;
      }
      expect(neighborRebuilds, 0);
      expect(visibleHeight(), lessThan(openSize.height));
      expect(
        tester.getSize(departure).height,
        inExclusiveRange(0, originalHeight),
      );
      final fade = tester.widget<FadeTransition>(
        departure.descendant(find.byType(FadeTransition)).first,
      );
      expect(fade.opacity.value, inExclusiveRange(0, 1));
      expect(tester.getTopLeft(next).dy, lessThan(nextY));
      await tester.pump(const Duration(milliseconds: 400));
      expect(departure, findsNothing);
      expect(c.savedCards, hasLength(2));
      expect(find.byValueKey('gallery-feedback'), findsOneWidget);
      expect(find.byIcon(Icons.info_rounded), findsOneWidget);
      expect(find.text('已删除“${card.name}”'), findsOneWidget);
      await tester.tapAndPump(find.text('撤回'), advanceMs: 100);
      expect(c.savedCards.first, same(card));
      expect(tester.getSize(row).height, inExclusiveRange(0, originalHeight));
      await tester.pumpAndSettle();
      expect(tester.getSize(row).height, closeTo(originalHeight, .1));
      expect(card.image, same(image));
      expect(find.byValueKey('wallet-delete-${card.id}'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'closing a reveal keeps the card and deletion can be undone after navigation',
    (tester) async {
      await mount(tester);
      await reveal(tester, 'shenzhen');
      final translated = tester.rectByValueKey('wallet-card-shenzhen');
      await tester.tapAt(Offset(80, translated.top + 24));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.cards);
      expect(c.savedCards, hasLength(3));
      expect(find.byValueKey('wallet-delete-shenzhen'), findsNothing);
      await reveal(tester, 'shenzhen');
      await tester.tapAndSettle(find.byValueKey('wallet-delete-shenzhen'));
      await tester.tapAndPump(find.text('删除卡片'), advanceMs: 400);
      c.navigate(GalleryPage.trips);
      await tester.pumpFromStart(300);
      await tester.tapAndSettle(find.text('撤回'));
      expect(c.savedCards.first.id, 'shenzhen');
      expect(c.page, GalleryPage.trips);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'consecutive same-name deletions each retain their own undo action',
    (tester) async {
      c.savedCards[0].name = c.savedCards[1].name = '通勤卡';
      await mount(tester);
      for (final id in ['shenzhen', 'suica']) {
        await reveal(tester, id);
        await tester.tapAndPump(
          find.byValueKey('wallet-delete-$id'),
          advanceMs: 400,
        );
        await tester.tapAndPump(find.text('删除卡片'), advanceMs: 400);
      }
      expectWalletOrder(['octopus']);
      await tester.tapAndPump(find.text('撤回'), advanceMs: 120);
      await tester.pumpFromStart(240);
      expectWalletOrder(['shenzhen', 'octopus']);
      expect(find.text('撤回'), findsOneWidget);
      await tester.tapAndSettle(find.text('撤回'));
      expectWalletOrder(['shenzhen', 'suica', 'octopus']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wallet card name uses the 18sp list style and wraps long names',
    (tester) async {
      final card = c.current;
      card
        ..name = '我的上海市公共交通卡（通勤专用）'
        ..saved = true;
      c.hasRead = true;
      await mount(tester);
      final walletTitle = find
          .byValueKey('wallet-card-${card.id}')
          .descendant(find.text(card.name));
      final walletStyle = tester.widget<Text>(walletTitle).style!;
      // 卡包列表卡名 18sp / 24 行高，保留 w600 与颜色逻辑。
      expect(walletStyle.fontSize, 18);
      expect(walletStyle.height, 24 / 18);
      expect(walletStyle.fontWeight, FontWeight.w600);
      // 长卡名换行不截断。
      expect(tester.widget<Text>(walletTitle).maxLines, isNull);
      expect(
        tester.widget<Text>(walletTitle).overflow,
        isNot(TextOverflow.ellipsis),
      );
      expect(tester.takeException(), isNull);
      // 卡名与下方余额的间距缩到 1。
      final amount = tester.rectByValueKey('wallet-number-${card.id}');
      expect(amount.top - tester.getRect(walletTitle).bottom, closeTo(1, .5));
      // 系统大字体缩放不影响字号 token，也不产生溢出。
      for (final scale in [1.5, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        c.update(() {});
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(walletTitle).style!.fontSize, 18);
        expect(tester.takeException(), isNull);
      }
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      c.navigate(GalleryPage.home);
      await tester.pumpAndSettle();
      final faceStyle = tester
          .widget<Text>(find.byValueKey('face-title-${card.id}'))
          .style!;
      // 首页卡面标题保持 20sp，列表卡名 18sp 应小于它。
      expect(faceStyle.fontSize, 20);
      expect(walletStyle.fontSize, lessThan(faceStyle.fontSize!));
      expect(walletStyle.fontWeight, faceStyle.fontWeight);
    },
  );

  testWidgets(
    'reduced motion deletes immediately and expired feedback cannot restore a card',
    (tester) async {
      await mount(tester, reduced: true);
      await reveal(tester, 'shenzhen');
      await tester.tapAndSettle(find.byValueKey('wallet-delete-shenzhen'));
      expect(c.savedCards, hasLength(3));
      await tester.tapAndPump(find.text('删除卡片'));
      expect(c.savedCards, hasLength(2));
      expect(find.text('撤回'), findsOneWidget);
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(find.text('撤回'), findsNothing);
      expect(c.savedCards, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );
}
