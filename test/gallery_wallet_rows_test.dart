import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_async.dart';
import 'support/test_database.dart';

class _IndexRow extends SavedCard {
  _IndexRow(int index)
    : super(
        id: 'index-$index',
        cardFingerprint: 'fixture-$index',
        cardType: CardTypes.chinaTunion,
        identificationSource: 'unknown',
        cardNumber: index == 998 ? null : '00 01-ab C7',
        lastReadAt: index == 998
            ? null
            : DateTime(2026, 3, 4, 5, 6).millisecondsSinceEpoch,
        createdAt: 1,
        updatedAt: 1,
      );

  int numberReads = 0;
  int timeReads = 0;

  @override
  String? get cardNumber {
    numberReads++;
    return super.cardNumber;
  }

  @override
  int? get lastReadAt {
    timeReads++;
    return super.lastReadAt;
  }
}

class _IndexRepository extends CardRepository {
  _IndexRepository(super.db);
  final rows = List.generate(1000, _IndexRow.new);

  @override
  Stream<List<SavedCard>> watchWalletIndex() => Stream.value(rows);
}

class _IndexApp extends AppDependencies {
  _IndexApp(this.cardRepository)
    : super(
        database: cardRepository.db,
        bundle: MissingTestAssets(),
        settingsStore: MemorySettingsStore(),
        logger: AppLogger(store: MemoryLogStore()),
      );

  @override
  final _IndexRepository cardRepository;
}

class _EmptyFaces implements GalleryFaceStore {
  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async => null;

  @override
  Future<void> delete(String cardId) async {}

  @override
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot) async {}
}

class _CountedId extends GalleryCard {
  _CountedId(super.json) : super.fromJson();

  int reads = 0;

  @override
  String get id {
    reads++;
    return super.id;
  }
}

void main() {
  testWidgets('卡包收到 1000 行索引时只取一次原始卡号和时间，预览保留显示值', (tester) async {
    final repo = _IndexRepository(testDatabase());
    final app = _IndexApp(repo);
    addTearDown(app.dispose);
    final preferences = GalleryPreferences(faceStore: _EmptyFaces());
    addTearDown(preferences.dispose);
    await tester.runAsync(app.init);
    await tester.pumpWidget(
      GalleryApp(
        liveApp: app,
        preferences: preferences,
        railLineCatalog: GalleryRailLineCatalog.empty(),
      ),
    );
    await tester.pumpAndSettle();
    final controller = await tester
        .widget<FutureBuilder<GalleryController>>(
          find.byType(FutureBuilder<GalleryController>),
        )
        .future!;
    controller.navigate(GalleryPage.cards);
    await pumpUntilGalleryReady(
      tester,
      () => controller.savedCards.length == 1000,
      '卡包索引应完整发布',
    );
    final cards = controller.savedCards;
    expect(repo.rows.map((row) => row.numberReads), everyElement(1));
    expect(repo.rows.map((row) => row.timeReads), everyElement(1));
    final preview = GalleryCard.preview(cards.last);
    expect(preview.pan, '00 01-ab C7');
    expect(preview.tail, 'abC7');
    expect(preview.when, '2026-03-04 05:06');
    expect(preview.readDateLabel, '2026-03-04');
    expect(cards[998].tail, '——');
    expect(cards[998].when, '日期未记录');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('卡包同长度重建只为拖动排序查找一次屏幕外 ID，撤销仍取消移除动画', (tester) async {
    final data = GalleryData.live();
    final cards = List.generate(
      1000,
      (i) => _CountedId({...data.cards.first, 'id': 'test-$i', 'saved': true}),
    );
    final controller = GalleryController(data)
      ..monet = false
      ..cards.addAll(cards)
      ..navigate(GalleryPage.cards);
    addTearDown(controller.dispose);
    final preferences = GalleryPreferences(faceStore: _EmptyFaces());
    addTearDown(preferences.dispose);
    await tester.pumpWidget(
      GalleryApp(controller: controller, preferences: preferences),
    );
    await tester.pumpAndSettle();
    cards.last.reads = 0;
    controller.update(() => cards.first.name = '更新后的卡名');
    await tester.pump();
    expect(find.text('更新后的卡名'), findsOneWidget);
    expect(cards.last.reads, lessThanOrEqualTo(1));

    final departing = find.byKey(const ValueKey('wallet-departure-test-0'));
    controller.update(() => cards.first.saved = false);
    await tester.pump();
    expect(departing, findsOneWidget);
    controller.update(() => cards.first.saved = true);
    await tester.pump();
    expect(departing, findsNothing);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wallet-item-test-0')), findsOneWidget);
  });
}
