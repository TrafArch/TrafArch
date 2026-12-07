import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';

import 'support/gallery_scroll.dart';

class _CountedCard extends GalleryCard {
  _CountedCard(int index, this.balances)
    : super.live(
        id: 'large-$index',
        saved: true,
        name: '卡 $index',
        tail: '1234',
        pan: '未提供',
        rawBalance: '¥$index.00',
        city: '城市',
        type: '交通卡',
        valid: '未知',
        when: '未知',
        count: '0',
        face: 'blue',
        applications: const [],
        currencyCode: 'CNY',
      );

  final Set<String> balances;

  @override
  String balance(bool includeOverdraft) {
    balances.add(id);
    return super.balance(includeOverdraft);
  }
}

class _Faces implements GalleryFaceStore {
  final reads = <String>[];
  final saved = <String, GalleryFaceSnapshot>{};

  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async {
    reads.add(cardId);
    return saved[cardId];
  }

  @override
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot) async {
    saved[cardId] = snapshot;
  }

  @override
  Future<void> delete(String cardId) async => saved.remove(cardId);
}

Finder _walletRows() => find.byWidgetPredicate(
  (widget) => switch (widget.key) {
    ValueKey<String>(:final value) => value.startsWith('wallet-item-large-'),
    _ => false,
  },
  skipOffstage: false,
);

void main() {
  for (final count in [301, 1000]) {
    testWidgets('wallet limits layout and face reads with $count cards', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(380, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final balances = <String>{};
      final cards = List.generate(count, (i) => _CountedCard(i, balances));
      final c = GalleryController(GalleryData.live())
        ..monet = false
        ..cards.addAll(cards)
        ..navigate(GalleryPage.cards);
      final faces = _Faces();
      final image = GalleryFaceSnapshot(
        image: File('assets/icon/app_icon.png').readAsBytesSync(),
        width: 512,
        height: 512,
        detail: const GalleryFaceCrop(scale: 1.3),
        list: const GalleryFaceCrop(scale: 1.7),
      );
      faces.saved[cards[8].id] = image;
      faces.saved[cards.last.id] = image;
      final prefs = GalleryPreferences(faceStore: faces);
      addTearDown(prefs.dispose);
      addTearDown(c.dispose);
      await tester.pumpWidget(GalleryApp(controller: c, preferences: prefs));
      await tester.pumpAndSettle();
      final rows = _walletRows();
      final mounted = rows.evaluate().length;
      expect(mounted, inInclusiveRange(1, 15));
      expect(
        balances,
        hasLength(mounted),
        reason: 'only built wallet rows need amounts',
      );
      expect(faces.reads, hasLength(mounted));
      expect(faces.reads, isNot(contains(cards.last.id)));
      final scroll = tester
          .state<ScrollableState>(
            galleryVerticalScroll(within: find.byType(CustomScrollView)),
          )
          .position;
      scroll.jumpTo(700);
      await tester.pumpAndSettle();
      expect(cards[8].image, same(image.image));
      expect(cards[8].listCrop.scale, 1.7);
      final photo = find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is MemoryImage &&
            identical((w.image as MemoryImage).bytes, image.image),
      );
      expect(
        find.descendant(
          of: find.byKey(ValueKey('wallet-card-${cards[8].id}')),
          matching: photo,
        ),
        findsOneWidget,
      );
      expect(faces.reads.where((id) => id == cards[8].id), hasLength(1));
      expect(balances.length, lessThan(25));
      expect(faces.reads, isNot(contains(cards.last.id)));

      // A detail can open directly even when its row has never been built.
      c.openCard(cards.last);
      await tester.pumpAndSettle();
      expect(cards.last.image, same(faces.saved[cards.last.id]!.image));
      expect(cards.last.detailCrop.scale, 1.3);
      expect(photo, findsOneWidget);
      expect(faces.reads.where((id) => id == cards.last.id), hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  for (final count in [301, 1000]) {
    testWidgets(
      'bulk arrival of $count cards lays out just the viewport on its first frame',
      (tester) async {
        tester.view.physicalSize = const Size(380, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final c = GalleryController(GalleryData.live())
          ..monet = false
          ..navigate(GalleryPage.cards);
        addTearDown(c.dispose);
        final prefs = GalleryPreferences(faceStore: _Faces());
        addTearDown(prefs.dispose);
        await tester.pumpWidget(GalleryApp(controller: c, preferences: prefs));
        await tester.pumpAndSettle();
        final balances = <String>{};
        c.update(
          () => c.cards.addAll(
            List.generate(count, (i) => _CountedCard(i, balances)),
          ),
        );
        await tester.pump();
        final rows = _walletRows();
        expect(rows.evaluate().length, inInclusiveRange(1, 15));
        expect(tester.getSize(rows.first).height, greaterThan(0));
        await tester.pumpAndSettle();
      },
    );
  }
}
