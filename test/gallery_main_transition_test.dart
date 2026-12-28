import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_async.dart';
import 'support/test_database.dart';

class _WalletRepository extends CardRepository {
  _WalletRepository(super.db);
  int starts = 0;
  int stops = 0;

  @override
  Stream<List<SavedCard>> watchWalletIndex() => Stream.multi((controller) {
    starts++;
    final subscription = super.watchWalletIndex().listen(
      controller.addSync,
      onError: controller.addErrorSync,
      onDone: controller.closeSync,
    );
    controller.onPause = subscription.pause;
    controller.onResume = subscription.resume;
    controller.onCancel = () {
      stops++;
      return subscription.cancel();
    };
  });
}

class _WalletApp extends AppDependencies {
  _WalletApp(this.cardRepository)
    : super(
        database: cardRepository.db,
        bundle: MissingTestAssets(),
        settingsStore: MemorySettingsStore(),
        logger: AppLogger(store: MemoryLogStore()),
      );

  @override
  final _WalletRepository cardRepository;
}

class _EmptyFaces implements GalleryFaceStore {
  @override
  Future<GalleryFaceSnapshot?> read(String cardId) async => null;

  @override
  Future<void> delete(String cardId) async {}

  @override
  Future<void> write(String cardId, GalleryFaceSnapshot snapshot) async {}
}

void main() {
  Future<GalleryController> mount(WidgetTester tester, GalleryPage page) async {
    final c = GalleryController(
      GalleryData(
        jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
            as GalleryRecord,
      ),
    )..navigate(page);
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GalleryApp(controller: c));
    await tester.pumpAndSettle();
    return c;
  }

  Future<List<int>> countRebuilds(
    List<Element> elements,
    Future<void> Function() pump,
  ) async {
    final counts = {for (final element in elements) element: 0};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtBefore) {
      previous?.call(element, builtBefore);
      final count = counts[element];
      if (count != null) counts[element] = count + 1;
    };
    try {
      await pump();
      return counts.values.toList();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
  }

  double opacity(WidgetTester tester, GalleryPage page) =>
      tester.widget<Opacity>(find.byKey(ValueKey(page))).opacity;

  for (final resize in [true, false]) {
    testWidgets('内存档案卡包切回首页途中${resize ? '调整窗口' : '切换主题'}仍保留离场卡片', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 892);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = _WalletRepository(testDatabase());
      final app = _WalletApp(repo);
      addTearDown(app.dispose);
      final preferences = GalleryPreferences(faceStore: _EmptyFaces());
      addTearDown(preferences.dispose);
      await tester.runAsync(() async {
        await app.init();
        await repo.importDocuments([
          CardArchiveDocument(
            card: SavedCard(
              id: 'outgoing',
              cardFingerprint: 'outgoing',
              cardType: CardTypes.chinaTunion,
              officialName: '离场测试卡',
              identificationSource: 'unknown',
              createdAt: 1,
              updatedAt: 1,
            ),
            batches: [],
            fieldObservationTimes: {},
          ),
        ]);
      });
      await tester.pumpWidget(
        GalleryApp(liveApp: app, preferences: preferences),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('nav-cards')));
      final row = find.byKey(const ValueKey('wallet-item-outgoing'));
      await pumpUntilGalleryReady(
        tester,
        () => row.evaluate().isNotEmpty,
        '卡包索引应已挂载',
      );
      await tester.pumpAndSettle();
      final element = tester.element(row);
      expect(repo.starts, 1);
      await tester.tap(find.byKey(const ValueKey('nav-home')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.element(row), same(element));
      expect(repo.stops, 1);
      final width = tester.getSize(row).width;
      final background = Theme.of(element).scaffoldBackgroundColor;
      if (resize) {
        tester.view.physicalSize = const Size(392, 820);
      } else {
        await app.settings.setThemeMode(ThemeMode.dark);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(opacity(tester, GalleryPage.cards), inExclusiveRange(0, 1));
      expect(row, findsOneWidget);
      expect(tester.element(row), same(element));
      if (resize) {
        expect(tester.getSize(row).width, lessThan(width));
      } else {
        expect(Theme.of(element).scaffoldBackgroundColor, isNot(background));
      }
      await tester.pumpAndSettle();
      expect(row, findsNothing);
      expect(repo.starts, 1);
      expect(repo.stops, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('更新行程筛选时不重建仍在离场的卡包和专家列表', (tester) async {
    final c = await mount(tester, GalleryPage.cards);
    final card = c.savedCards.first;
    final bytes = File('assets/icon/app_icon.png').readAsBytesSync();
    c.update(() => card.image = bytes);
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey('wallet-item-${card.id}'));
    final rowElement = tester.element(row);
    final image = find.descendant(
      of: row,
      matching: find.byKey(const ValueKey('face-source-image')),
    );
    final imageElement = tester.element(image);
    final wallet = tester.element(
      find.byKey(PageStorageKey('gallery-${c.generation}-cards')),
    );
    c.navigate(GalleryPage.expert);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));
    final expert = tester.element(
      find.byKey(PageStorageKey('gallery-${c.generation}-expert')),
    );
    c.navigate(GalleryPage.trips);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));

    final rebuilds = await countRebuilds([wallet, expert], () async {
      for (var i = 0; i < 5; i++) {
        final filter = i.isEven ? '公共汽电车' : '全部方式';
        c.update(() => c.mode = filter);
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text(filter), findsOneWidget);
      }
    });
    expect(rebuilds, [0, 0]);
    expect(tester.element(row), same(rowElement));
    expect(tester.element(image), same(imageElement));
    expect(tester.widget<Image>(image).image, MemoryImage(bytes));
    expect(TickerMode.valuesOf(wallet).enabled, isFalse);
    c.update(() => card.name = '更新后的测试卡');
    await tester.pump();
    c.navigate(GalleryPage.cards);
    await tester.pump();
    expect(tester.element(row), same(rowElement));
    expect(tester.element(image), same(imageElement));
    expect(TickerMode.valuesOf(wallet).enabled, isTrue);
    expect(find.text(card.name), findsOneWidget);
    await tester.pumpAndSettle();
    expect(expert.mounted, isFalse);
  });

  testWidgets('转场中的离场页同步主题颜色，开启减少动画后立即移除', (tester) async {
    final c = await mount(tester, GalleryPage.expert);
    final label = find.text('请先在首页读取卡片，再查看技术字段与解析信息');
    Color? color() => tester.widget<Text>(label).style!.color;
    final original = color();
    c.navigate(GalleryPage.cards);
    await tester.pump();
    c.update(() => c.themeMode = ThemeMode.dark);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final tokens = Theme.of(tester.element(label)).extension<GalleryTokens>()!;
    expect(tokens.muted, isNot(original));
    expect(color(), tokens.muted);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pump();
    expect(find.byKey(const ValueKey(GalleryPage.expert)), findsNothing);
    expect(opacity(tester, GalleryPage.cards), 1);
    await tester.pumpAndSettle();
  });

  testWidgets('主页面逐帧移动期间复用输入和无障碍控制组件', (tester) async {
    final c = await mount(tester, GalleryPage.expert);
    c.navigate(GalleryPage.cards);
    await tester.pump();
    final slot = find.byKey(const ValueKey(GalleryPage.expert));
    Finder inSlot(Type type) =>
        find.descendant(of: slot, matching: find.byType(type)).first;
    final ticker = inSlot(TickerMode);
    final rebuilds = await countRebuilds([tester.element(ticker)], () async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    });
    expect(rebuilds.single, 0);
    expect(
      tester.widget<IgnorePointer>(inSlot(IgnorePointer)).ignoring,
      isTrue,
    );
    expect(tester.widget<ExcludeFocus>(inSlot(ExcludeFocus)).excluding, isTrue);
    expect(
      tester.widget<ExcludeSemantics>(inSlot(ExcludeSemantics)).excluding,
      isTrue,
    );
    expect(tester.widget<TickerMode>(ticker).enabled, isFalse);
    expect(opacity(tester, GalleryPage.expert), inExclusiveRange(0, 1));
    await tester.pump(const Duration(milliseconds: 40));
    expect(opacity(tester, GalleryPage.cards), 1);
    // AnimationController reports completion on the first tick past 200 ms.
    await tester.pump(const Duration(milliseconds: 1));
    expect(slot, findsNothing);
  });
}
