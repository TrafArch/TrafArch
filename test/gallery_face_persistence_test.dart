import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';

class _MemoryFaceStore implements GalleryFaceStore {
  final values = <String, GalleryFaceSnapshot>{};
  final reads = <String>[];

  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async {
    reads.add(cardId);
    return values[cardId];
  }

  @override
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot) async {
    values[cardId] = snapshot;
  }

  @override
  Future<void> delete(String cardId) async => values.remove(cardId);
}

class _FailingFaceRead extends _MemoryFaceStore {
  bool fail = true;
  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async {
    if (fail) {
      reads.add(cardId);
      throw StateError('temporarily unavailable');
    }
    return super.read(cardId);
  }
}

class _DelayedFaceStore extends _MemoryFaceStore {
  final writing = Completer<void>();
  final release = Completer<void>();
  bool failWrites = false;

  @override
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot) async {
    if (!writing.isCompleted) writing.complete();
    await release.future;
    if (failWrites) throw StateError('storage unavailable');
    await super.write(cardId, snapshot);
  }
}

GalleryCard _photoCard(String id) => GalleryCard.live(
  id: id,
  saved: true,
  name: id,
  tail: '',
  pan: '',
  rawBalance: '',
  city: '',
  type: '',
  valid: '',
  when: '',
  count: '',
  face: 'blue',
  applications: const [],
  currencyCode: null,
);

class _DeferredFaceRead extends _MemoryFaceStore {
  final pending = Completer<GalleryFaceSnapshot?>();

  @override
  Future<GalleryFaceSnapshot?> read(String cardId) {
    reads.add(cardId);
    return pending.future;
  }
}

GalleryFaceSnapshot _photo(int value) => GalleryFaceSnapshot(
  image: Uint8List.fromList([value]),
  width: 1,
  height: 1,
  detail: const GalleryFaceCrop(),
  list: const GalleryFaceCrop(),
);

void main() {
  test('取消纯预热后不保留迟到的图片或读取结果，下次显示时重新读取', () async {
    final store = _DeferredFaceRead();
    final prefs = GalleryPreferences(faceStore: store);
    addTearDown(prefs.dispose);
    final temporary = _photoCard('a');
    var current = true;
    final warming = prefs.preloadFaceImage(temporary, isCurrent: () => current);
    current = false;
    store.pending.complete(_photo(1));
    await warming;
    expect(temporary.image, isNull);
    expect(prefs.faceError, isNull);
    await prefs.preloadFaceImage(_photoCard('b'), isCurrent: () => false);
    expect(store.reads, ['a']);

    final visible = _photoCard('a');
    final restore = prefs.restoreFaceImage(visible, attempts: Expando<int>());
    expect(visible.image, isNull);
    await restore;
    expect(visible.image, [1]);
    expect(store.reads, ['a', 'a']);
  });

  test('可见卡片接手已取消的预热时只读一次，下一次显示仍命中缓存', () async {
    final store = _DeferredFaceRead();
    final prefs = GalleryPreferences(faceStore: store);
    addTearDown(prefs.dispose);
    final temporary = _photoCard('a');
    var current = true;
    final warming = prefs.preloadFaceImage(temporary, isCurrent: () => current);
    current = false;
    final visible = _photoCard('a');
    final restore = prefs.restoreFaceImage(visible, attempts: Expando<int>());
    final saved = _photo(2);
    store.pending.complete(saved);
    await Future.wait([warming, restore]);
    expect(temporary.image, isNull);
    expect(visible.image, same(saved.image));
    final next = _photoCard('a');
    final done = prefs.restoreFaceImage(next, attempts: Expando<int>());
    expect(next.image, same(saved.image));
    await done;
    expect(store.reads, ['a']);
  });

  test('预热取消不丢失正在保存或保存失败的编辑', () async {
    final store = _DelayedFaceStore()..failWrites = true;
    final prefs = GalleryPreferences(faceStore: store);
    addTearDown(prefs.dispose);
    final replacement = _photo(3);
    final saving = prefs.persistFaceSnapshot('a', replacement);
    await store.writing.future;
    var current = true;
    final temporary = _photoCard('a');
    final warming = prefs.preloadFaceImage(temporary, isCurrent: () => current);
    current = false;
    await warming;
    store.release.complete();
    expect(await saving, isFalse);
    expect(temporary.image, isNull);
    final visible = _photoCard('a');
    await prefs.restoreFaceImage(visible);
    expect(visible.image, same(replacement.image));
    expect(store.reads, isEmpty);
  });

  test('后台卡面读取失败保持安静，打开卡包时可重试', () async {
    final store = _FailingFaceRead()..values['a'] = _photo(1);
    final prefs = GalleryPreferences(faceStore: store);
    addTearDown(prefs.dispose);
    var notifications = 0;
    prefs.addListener(() => notifications++);
    await prefs.preloadFaceImage(_photoCard('a'));
    expect(prefs.faceError, isNull);
    expect(notifications, 0);
    store.fail = false;
    final visible = _photoCard('a');
    await prefs.restoreFaceImage(visible, attempts: Expando<int>());
    expect(visible.image, same(store.values['a']!.image));
    expect(store.reads, ['a', 'a']);
  });

  test('预加载晚于编辑完成，第一帧仍采用刚保存的图片', () async {
    final store = _DeferredFaceRead();
    final prefs = GalleryPreferences(faceStore: store);
    addTearDown(prefs.dispose);
    final warming = prefs.preloadFaceImage(_photoCard('a'));
    final replacement = _photo(2);
    await prefs.persistFaceSnapshot('a', replacement);
    store.pending.complete(_photo(1));
    await warming;
    final visible = _photoCard('a');
    final done = prefs.restoreFaceImage(visible, attempts: Expando<int>());
    expect(visible.image, same(replacement.image));
    await done;
    expect(store.reads, ['a']);
  });

  test('后台读图达到缓存上限时优先保留卡包顶部的图片', () async {
    final store = _MemoryFaceStore();
    final prefs = GalleryPreferences(faceStore: store);
    addTearDown(prefs.dispose);
    for (var i = 0; i < 5; i++) {
      final id = 'card-$i';
      store.values[id] = GalleryFaceSnapshot(
        image: Uint8List(4 * 1024 * 1024),
        width: 1200,
        height: 1200,
        detail: const GalleryFaceCrop(),
        list: const GalleryFaceCrop(),
      );
      await prefs.preloadFaceImage(_photoCard(id));
    }
    final first = _photoCard('card-0');
    final done = prefs.restoreFaceImage(first, attempts: Expando<int>());
    expect(identical(first.image, store.values[first.id]!.image), isTrue);
    await done;
    expect(store.reads.where((id) => id == first.id), hasLength(1));
    final last = _photoCard('card-4');
    await prefs.restoreFaceImage(last, attempts: Expando<int>());
    expect(identical(last.image, store.values[last.id]!.image), isTrue);
    expect(store.reads.where((id) => id == last.id), hasLength(2));
  });

  test(
    'concurrent restores await one read and one apply per projection',
    () async {
      final store = _DeferredFaceRead();
      final prefs = GalleryPreferences(faceStore: store);
      addTearDown(prefs.dispose);
      final card = _photoCard('same');
      final row = _photoCard(card.id);
      final attempts = Expando<int>();
      var notifications = 0;
      prefs.addListener(() => notifications++);
      final first = prefs.restoreFaceImage(card, attempts: attempts);
      final again = prefs
          .restoreFaceImage(card, attempts: attempts)
          .then((_) => card.image);
      final wallet = prefs.restoreFaceImage(row);
      await Future<void>.delayed(Duration.zero);
      final saved = _photo(1);
      store.pending.complete(saved);
      await Future.wait([first, wallet]);
      expect(
        await again,
        same(saved.image),
        reason: 'a joined restore returned before the image was ready',
      );
      expect(row.image, same(card.image));
      expect(notifications, 2);
      for (var frame = 0; frame < 20; frame++) {
        await prefs.restoreFaceImage(card);
        await prefs.restoreFaceImage(row);
      }
      expect(notifications, 2);
      expect(store.reads, ['same']);
    },
  );

  test('restore cache separates source ids for the same card', () async {
    final store = _MemoryFaceStore();
    final prefs = GalleryPreferences(faceStore: store);
    addTearDown(prefs.dispose);
    store.values['saved-a'] = _photo(1);
    store.values['saved-b'] = _photo(2);
    final card = _photoCard('live:fp');
    await prefs.restoreFaceImage(card, sourceId: 'saved-a');
    expect(card.image, [1]);
    await prefs.restoreFaceImage(card, sourceId: 'saved-b');
    expect(card.image, [2]);
  });

  test('late read cannot replace a newer same-id edit or clear', () async {
    for (final clear in [false, true]) {
      final store = _DeferredFaceRead();
      final prefs = GalleryPreferences(faceStore: store);
      addTearDown(prefs.dispose);
      final card = _photoCard('same');
      final old = prefs.restoreFaceImage(card);
      final current = _photo(2);
      await prefs.persistFaceSnapshot(card.id, current);
      await prefs.restoreFaceImage(card);
      expect(card.image, same(current.image));
      if (clear) {
        await prefs.clearFaceImage(card.id);
        await prefs.restoreFaceImage(card);
      }
      store.pending.complete(_photo(1));
      await old;
      await prefs.restoreFaceImage(card);
      expect(card.image, same(clear ? null : current.image));
      expect(store.reads, ['same']);
    }
  });

  testWidgets('theme frames do not retry failed faces until wallet reentry', (
    tester,
  ) async {
    final card = _photoCard('retry-on-return');
    final store = _FailingFaceRead()
      ..values[card.id] = const GalleryFaceSnapshot.preset('teal');
    final prefs = GalleryPreferences(faceStore: store);
    final controller = GalleryController(GalleryData.live())
      ..monet = false
      ..cards.add(card)
      ..navigate(GalleryPage.cards);
    addTearDown(prefs.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      GalleryApp(controller: controller, preferences: prefs),
    );
    await tester.pumpAndSettle();
    expect(store.reads, contains(card.id));

    controller.navigate(GalleryPage.settings);
    await tester.pumpAndSettle();
    store.reads.clear();
    controller.update(() => controller.themeMode = ThemeMode.dark);
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(store.reads, isEmpty);

    controller.back();
    await tester.pumpAndSettle();
    expect(store.reads, [card.id]);
    controller.update(() => controller.themeMode = ThemeMode.light);
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(store.reads, [card.id]);

    controller.navigate(GalleryPage.home);
    await tester.pumpAndSettle();
    store.fail = false;
    controller.navigate(GalleryPage.cards);
    await tester.pumpAndSettle();
    expect(store.reads, [card.id, card.id]);
    expect(card.face, 'teal');
    expect(prefs.faceError, isNull);
  });

  test(
    'scrolled image faces release the byte cache for a new projection',
    () async {
      final store = _MemoryFaceStore();
      final prefs = GalleryPreferences(faceStore: store);
      addTearDown(prefs.dispose);
      for (var i = 0; i < 10; i++) {
        final visible = _photoCard('photo-$i');
        store.values[visible.id] = GalleryFaceSnapshot(
          image: Uint8List(2 * 1024 * 1024),
          width: 1024,
          height: 512,
          detail: const GalleryFaceCrop(),
          list: const GalleryFaceCrop(),
        );
        await prefs.restoreFaceImage(visible);
        expect(visible.image, same(store.values[visible.id]!.image));
      }
      final first = _photoCard('photo-0');
      await prefs.restoreFaceImage(first);
      expect(first.image, same(store.values[first.id]!.image));
      expect(store.reads.where((id) => id == first.id), hasLength(2));
    },
  );

  test(
    'card face restoration retries a temporary failure on the same projection',
    () async {
      final store = _FailingFaceRead();
      final card = _photoCard('retry');
      final prefs = GalleryPreferences(faceStore: store);
      addTearDown(prefs.dispose);
      store.values[card.id] = GalleryFaceSnapshot(
        image: Uint8List.fromList([17]),
        width: 1,
        height: 1,
        detail: const GalleryFaceCrop(),
        list: const GalleryFaceCrop(),
      );
      var notifications = 0;
      prefs.addListener(() => notifications++);
      await prefs.restoreFaceImage(card);
      await prefs.restoreFaceImage(card);
      expect(notifications, 1);
      store.fail = false;
      await prefs.restoreFaceImage(card);
      expect(card.image, [17]);
      expect(prefs.faceError, isNull);
    },
  );

  test('pending and failed face edits survive projection changes', () async {
    final store = _DelayedFaceStore();
    final prefs = GalleryPreferences(faceStore: store);
    addTearDown(prefs.dispose);
    final editor = _photoCard('editing')
      ..image = Uint8List.fromList([17])
      ..imageSize = const Size(1, 1);
    final saving = prefs.saveFaceImage(editor);
    await store.writing.future;
    final row = _photoCard(editor.id);
    await prefs.restoreFaceImage(row);
    expect(row.image, same(editor.image));

    final clearing = prefs.clearFaceImage(editor.id);
    await prefs.restoreFaceImage(row);
    expect(row.image, isNull);
    store.release.complete();
    expect(await saving, isTrue);
    await clearing;
    expect(await store.read(editor.id), isNull);

    store.failWrites = true;
    expect(await prefs.saveFaceImage(editor), isFalse);
    await prefs.restoreFaceImage(row);
    expect(row.image, same(editor.image));
  });

  test('restores, replaces and clears card images with crop geometry', () async {
    final store = _MemoryFaceStore();
    final first = GalleryPreferences(faceStore: store);
    final card = GalleryCard.live(
      id: 'card-a',
      saved: true,
      name: '测试卡',
      tail: '1234',
      pan: '未提供',
      rawBalance: '0',
      city: '测试',
      type: '交通卡',
      valid: '未知',
      when: '未知',
      count: '0',
      face: 'blue',
      applications: const [],
      currencyCode: null,
    );
    card.image = Uint8List.fromList([1, 2, 3, 4]);
    card.imageSize = const Size(1200, 800);
    card.detailCrop = const GalleryFaceCrop(
      scale: 1.7,
      offsetX: .25,
      offsetY: -.4,
      rotation: .1,
    );
    card.listCrop = const GalleryFaceCrop(
      scale: 2.1,
      offsetX: -.3,
      offsetY: .2,
    );
    await first.saveFaceImage(card);
    first.dispose();

    final restored = GalleryCard.live(
      id: 'card-a',
      saved: true,
      name: '测试卡',
      tail: '1234',
      pan: '未提供',
      rawBalance: '0',
      city: '测试',
      type: '交通卡',
      valid: '未知',
      when: '未知',
      count: '0',
      face: 'blue',
      applications: const [],
      currencyCode: null,
    );
    final other = GalleryCard.live(
      id: 'card-b',
      saved: true,
      name: '另一张卡',
      tail: '5678',
      pan: '未提供',
      rawBalance: '0',
      city: '测试',
      type: '交通卡',
      valid: '未知',
      when: '未知',
      count: '0',
      face: 'teal',
      applications: const [],
      currencyCode: null,
    );
    final nextLaunch = GalleryPreferences(faceStore: store);
    await nextLaunch.restoreFaceImages([restored, other]);

    expect(restored.image, [1, 2, 3, 4]);
    expect(restored.imageSize, const Size(1200, 800));
    expect(restored.detailCrop.scale, 1.7);
    expect(restored.detailCrop.offsetX, .25);
    expect(restored.detailCrop.offsetY, -.4);
    expect(restored.detailCrop.rotation, .1);
    expect(restored.listCrop.scale, 2.1);
    expect(restored.listCrop.offsetX, -.3);
    expect(restored.listCrop.offsetY, .2);
    expect(
      other.image,
      isNull,
      reason: 'image must remain associated by card id',
    );

    // A mounted wallet preview and the detail editor can have distinct
    // projections of the same archive while sharing the same chosen face.
    final walletPreview = GalleryCard.preview(restored);
    restored.image = Uint8List.fromList([5, 6, 7, 8]);
    await nextLaunch.saveFaceImage(restored);
    await nextLaunch.restoreFaceImage(walletPreview);
    expect(walletPreview.image, same(restored.image));
    final projected = GalleryCard.preview(restored)..image = null;
    await nextLaunch.restoreFaceImages([projected]);
    expect(projected.image, [5, 6, 7, 8]);

    await nextLaunch.clearFaceImage('card-a');
    await nextLaunch.restoreFaceImage(walletPreview);
    expect(walletPreview.image, isNull);
    projected.image = null;
    await nextLaunch.restoreFaceImages([projected]);
    expect(projected.image, isNull);
    expect(await store.read('card-a'), isNull);
    expect(await store.read('card-b'), isNull);
    nextLaunch.dispose();
  });
}
