import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/test_database.dart';

class _GlanceRepository extends CardRepository {
  _GlanceRepository(super.db);

  final streams = <StreamController<List<SavedCard>>>[];

  @override
  Stream<List<SavedCard>> watchWalletIndex() {
    final stream = StreamController<List<SavedCard>>();
    streams.add(stream);
    addTearDown(stream.close);
    return stream.stream;
  }
}

class _GlanceApp extends AppDependencies {
  _GlanceApp(this.cardRepository)
    : super(
        database: cardRepository.db,
        bundle: MissingTestAssets(),
        settingsStore: MemorySettingsStore(),
        logger: AppLogger(store: MemoryLogStore()),
      );

  @override
  final _GlanceRepository cardRepository;
}

void main() {
  const wide = Size(1200, 900);
  const count = GalleryGlanceType.cardCount;
  const recent = GalleryGlanceType.recentCard;
  const spending = GalleryGlanceType.todaySpending;

  Finder item(GalleryGlanceType type) =>
      find.byKey(ValueKey('gallery-glance-${type.name}'));

  Finder value(GalleryGlanceType type, String text) =>
      find.descendant(of: item(type), matching: find.text(text));

  GalleryGlanceConfig config(List<GalleryGlanceType> types) =>
      GalleryGlanceConfig(types: types, hideAmounts: true);

  Future<_GlanceRepository> start(
    WidgetTester tester,
    GalleryPreferences preferences,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = wide;
    addTearDown(tester.view.reset);
    addTearDown(preferences.dispose);
    final app = _GlanceApp(_GlanceRepository(testDatabase()));
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    await tester.pumpWidget(GalleryApp(liveApp: app, preferences: preferences));
    await tester.pumpAndSettle();
    return app.cardRepository;
  }

  testWidgets('宽屏速览等偏好恢复后再决定是否订阅卡包，较晚的读取不覆盖新选择', (tester) async {
    final saved = Completer<String?>();
    final preferences = GalleryPreferences(readGlance: () => saved.future);
    final load = preferences.load();
    final repo = await start(tester, preferences);
    expect(value(spending, '•••'), findsOneWidget);
    expect(repo.streams, isEmpty);

    await preferences.setGlance(config([spending]));
    saved.complete(const GalleryGlanceConfig.defaults().encode());
    await load;
    await tester.pumpAndSettle();
    expect(item(count), findsNothing);
    expect(value(spending, '•••'), findsOneWidget);
    expect(repo.streams, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('读取偏好失败后默认速览只订阅一次，卡包数据更新不解除金额隐藏', (tester) async {
    final saved = Completer<String?>();
    final preferences = GalleryPreferences(readGlance: () => saved.future);
    final load = preferences.load();
    final repo = await start(tester, preferences);
    expect(repo.streams, isEmpty);
    saved.completeError(StateError('busy'));
    await load;
    await tester.pumpAndSettle();
    expect(preferences.glanceError, isNotNull);
    final stream = repo.streams.single;
    stream.add([
      SavedCard(
        id: 'sample',
        cardFingerprint: 'sample',
        cardType: 'sample',
        identificationSource: 'unknown',
        lastReadAt: DateTime(2026, 3, 2).millisecondsSinceEpoch,
        createdAt: 1,
        updatedAt: 1,
      ),
    ]);
    await tester.pumpAndSettle();
    expect(value(count, '1'), findsOneWidget);
    expect(value(recent, '3/2'), findsOneWidget);
    expect(value(spending, '•••'), findsOneWidget);
    await preferences.setEnabled(false);
    await tester.pumpAndSettle();
    expect(repo.streams, hasLength(1));
    expect(value(spending, '•••'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('速览卡包项共享订阅，移除最后一项和离开宽屏时释放，恢复后等待新值', (tester) async {
    final preferences = GalleryPreferences();
    await preferences.setGlance(config([spending]));
    final repo = await start(tester, preferences);
    expect(repo.streams, isEmpty);

    await preferences.setGlance(config([count, recent, spending]));
    await tester.pumpAndSettle();
    final first = repo.streams.single;
    expect(first.hasListener, isTrue);
    first.add(const []);
    await tester.pumpAndSettle();
    await tester.tap(item(count));
    await tester.pumpAndSettle();
    await preferences.setGlance(config([spending, recent]));
    await tester.pumpAndSettle();
    expect(value(recent, '暂无记录'), findsOneWidget);
    expect(value(spending, '•••'), findsOneWidget);
    expect(repo.streams, hasLength(1));
    expect(first.hasListener, isTrue);

    first.addError(StateError('busy'));
    await tester.pumpAndSettle();
    expect(value(recent, '加载失败'), findsOneWidget);
    await preferences.setGlance(config([]));
    await tester.pumpAndSettle();
    expect(first.hasListener, isFalse);
    await preferences.setGlance(config([count]));
    await tester.pumpAndSettle();
    expect(repo.streams, hasLength(2));
    expect(value(count, '加载中'), findsOneWidget);
    final second = repo.streams.last;
    second.add(const []);
    await tester.pumpAndSettle();
    expect(value(count, '暂无记录'), findsOneWidget);

    tester.view.physicalSize = const Size(400, 900);
    await tester.pumpAndSettle();
    expect(second.hasListener, isFalse);
    tester.view.physicalSize = wide;
    await tester.pumpAndSettle();
    expect(repo.streams, hasLength(3));
    expect(repo.streams.last.hasListener, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(repo.streams.last.hasListener, isFalse);
  });
}
