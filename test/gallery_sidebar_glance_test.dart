import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/internal_preview_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';

void main() {
  Finder glance(GalleryGlanceType type) =>
      find.byValueKey('gallery-glance-${type.name}');

  final rail = find.byValueKey('gallery-navigation');
  final toggle = find.byValueKey('gallery-rail-toggle');
  final customize = find.byValueKey('gallery-sidebar-glance-customize');
  final editor = find.byValueKey('gallery-sidebar-glance-editor');
  final count = glance(GalleryGlanceType.cardCount);
  final trips = glance(GalleryGlanceType.todayTrips);
  final amounts = glance(GalleryGlanceType.todaySpending);
  final month = glance(GalleryGlanceType.monthSpending);
  final recent = glance(GalleryGlanceType.recentCard);

  Future<void> start(
    WidgetTester tester,
    MemorySettingsStore store,
    Size size,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.mountAndSettle(
      InternalPreviewApp(previewSettingsStore: store),
    );
  }

  Color? highlight(WidgetTester tester, Finder item) {
    final widget = tester.widget<AnimatedContainer>(
      item.descendant(find.byType(AnimatedContainer)),
    );
    return (widget.decoration as BoxDecoration).color;
  }

  test('加载速览和返回手势偏好失败不产生待写入的默认值', () async {
    final writes = <String>[];
    final preferences = GalleryPreferences(
      readGlance: () async => throw StateError('busy'),
      readEnabled: () async => throw StateError('busy'),
      writeGlance: (value) async => writes.add(value),
      writeEnabled: (value) async => writes.add('$value'),
    );
    addTearDown(preferences.dispose);
    await preferences.load();
    expect(preferences.glanceError, isNotNull);
    expect(preferences.error, isNotNull);
    expect(preferences.hasUnsavedPreferences, isFalse);
    await preferences.retryUnsavedPreferences();
    expect(writes, isEmpty);
  });

  testWidgets('速览保存期间返回再打开其他弹窗，迟到的写入不关闭新窗口', (tester) async {
    final store = _DelayedGlanceStore();
    await start(tester, store, const Size(1200, 900));
    await tester.tapAndSettle(count);
    await tester.tapAndSettle(customize);
    await tester.tapAndSettle(find.byTooltip('移除最近使用'));
    await tester.tapAndPump(find.widgetWithText(FilledButton, '保存'));
    expect(store.started.isCompleted, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 25));
    unawaited(
      showDialog<void>(
        context: tester.element(rail),
        builder: (_) => const AlertDialog(title: Text('另一个弹窗')),
      ),
    );
    await tester.pump();
    expect(find.text('另一个弹窗'), findsOneWidget);
    store.release.complete();
    await tester.pumpAndSettle();
    expect(find.text('另一个弹窗'), findsOneWidget);
    expect(editor, findsNothing);
    final saved = GalleryGlanceConfig.decode(
      store.values[SettingsKeys.gallerySidebarGlance],
    );
    expect(saved.types, isNot(contains(GalleryGlanceType.recentCard)));
    await tester.popAndSettle();
    expect(rail, findsOneWidget);
    expect(recent, findsNothing);
  });

  for (final timing in ['退场中', '已关闭', '新选择']) {
    testWidgets('隐藏金额后返回再遇到写入失败，仅可重试最新选择 $timing', (tester) async {
      final newer = timing == '新选择';
      final store = _DelayedGlanceStore()..failFirst = true;
      const key = SettingsKeys.gallerySidebarGlance;
      store.values[key] = GalleryGlanceConfig(
        types: const GalleryGlanceConfig.defaults().types,
        hideAmounts: false,
      ).encode();
      await start(tester, store, const Size(1200, 900));
      await tester.tapAndSettle(count);
      Future<void> toggleAndSave() async {
        await tester.tapAndSettle(customize);
        await tester.tapAndSettle(find.widgetWithText(SwitchListTile, '隐藏金额'));
        await tester.tapAndPump(find.widgetWithText(FilledButton, '保存'));
      }

      await toggleAndSave();
      expect(store.started.isCompleted, isTrue);
      await tester.binding.handlePopRoute();
      if (timing != '退场中') {
        await tester.pumpAndSettle();
        expect(editor, findsNothing);
      }
      if (newer) await toggleAndSave();
      store.release.complete();
      await tester.pumpAndSettle();
      final error = find.textContaining('速览设置未保存');
      expect(editor, findsNothing);
      expect(error, newer ? findsNothing : findsOneWidget);
      if (!newer) {
        expect(
          GalleryGlanceConfig.decode(store.values[key]).hideAmounts,
          isFalse,
        );
        await tester.tapAndSettle(find.text('重试保存'));
        expect(error, findsNothing);
      }
      expect(GalleryGlanceConfig.decode(store.values[key]).hideAmounts, !newer);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('compact glance expands and customization survives restart', (
    tester,
  ) async {
    final store = MemorySettingsStore();
    await start(tester, store, const Size(1200, 900));
    final compactWidth = tester.getSize(rail).width;
    final hiddenAmount = amounts.descendant(find.text('•••'));
    expect(hiddenAmount, findsOneWidget);

    await tester.tapAndSettle(count);
    expect(tester.getSize(rail).width, greaterThan(compactWidth));
    expect(highlight(tester, count), isNot(Colors.transparent));
    expect(hiddenAmount, findsOneWidget);

    await tester.tapAndSettle(customize);
    expect(editor, findsOneWidget);
    await tester.tapAndSettle(find.byTooltip('移除最近使用'));
    await tester.tapAndSettle(find.widgetWithText(ActionChip, '本月花销'));
    await tester.tapAndSettle(find.byTooltip('上移本月花销'));
    await tester.tapAndSettle(find.widgetWithText(SwitchListTile, '隐藏金额'));
    await tester.tapAndSettle(find.widgetWithText(FilledButton, '保存'));
    expect(editor, findsNothing);
    expect(recent, findsNothing);
    expect(
      tester.getTopLeft(month).dy,
      lessThan(tester.getTopLeft(amounts).dy),
    );
    expect(hiddenAmount, findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.mountAndSettle(
      InternalPreviewApp(previewSettingsStore: store),
    );
    expect(tester.getSize(rail).width, compactWidth);
    expect(recent, findsNothing);
    expect(
      tester.getTopLeft(month).dy,
      lessThan(tester.getTopLeft(amounts).dy),
    );
    expect(hiddenAmount, findsNothing);
  });

  testWidgets(
    'rapid reversal clears stale highlights and honors the last tap',
    (tester) async {
      await start(tester, MemorySettingsStore(), const Size(1200, 900));
      final compactWidth = tester.getSize(rail).width;
      final partial = GalleryMotion.railResize ~/ 3;

      await tester.tapAndPump(count);
      await tester.pump(partial);
      expect(tester.getSize(rail).width, greaterThan(compactWidth));
      await tester.tapAndSettle(toggle);
      expect(tester.getSize(rail).width, compactWidth);
      expect(highlight(tester, count), Colors.transparent);

      await tester.tapAndPump(count);
      await tester.pump(partial);
      await tester.tapAndSettle(trips);
      expect(highlight(tester, count), Colors.transparent);
      expect(highlight(tester, trips), isNot(Colors.transparent));
      await tester.pump(GalleryMotion.glanceHighlight);
      await tester.pumpAndSettle();
      expect(highlight(tester, trips), Colors.transparent);
    },
  );

  testWidgets('侧栏只避让一次键盘，极短窗口可滚动到速览和自定义按钮', (tester) async {
    const size = Size(1200, 900);
    tester.view.viewPadding = const FakeViewPadding(bottom: 24);
    tester.view.padding = const FakeViewPadding(bottom: 24);
    await start(tester, MemorySettingsStore(), size);
    final initial = tester.getRect(customize);
    expect(initial.bottom, size.height - 24 - 8);
    tester.view.padding = FakeViewPadding.zero;
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pumpAndSettle();
    expect(tester.getRect(customize).bottom, size.height - 200 - 8);
    expect(customize.hitTestable(), findsOneWidget);

    tester.view.physicalSize = const Size(1200, 560);
    tester.view.viewInsets = const FakeViewPadding(bottom: 360);
    await tester.pumpAndSettle();
    expect(toggle.hitTestable(), findsOneWidget);
    expect(customize.hitTestable(), findsNothing);
    final viewport = rail.descendant(find.byType(Scrollable)).first;
    await tester.dragAndSettle(viewport, const Offset(0, -600));
    expect(customize.hitTestable(), findsOneWidget);
    expect(tester.getRect(customize).bottom, 200 - 8);
    expect(recent.hitTestable(), findsOneWidget);
    await tester.dragAndSettle(viewport, const Offset(0, 600));
    expect(toggle.hitTestable(), findsOneWidget);
    tester.view.physicalSize = size;
    tester.view.viewInsets = FakeViewPadding.zero;
    tester.view.padding = const FakeViewPadding(bottom: 24);
    await tester.pumpAndSettle();
    expect(tester.getRect(customize), initial);
    expect(tester.takeException(), isNull);
  });

  testWidgets('glance scrolls at 480dp without moving rail destinations', (
    tester,
  ) async {
    await start(tester, MemorySettingsStore(), const Size(1200, 480));
    final destination = find.byValueKey('nav-cards');
    final destinationBounds = tester.getRect(destination);
    final scrollable = rail.descendant(find.byType(Scrollable));
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));

    await tester.dragAndSettle(scrollable, const Offset(0, 500));
    expect(position.pixels, position.minScrollExtent);

    await tester.dragAndSettle(scrollable, const Offset(0, -500));
    expect(position.pixels, position.maxScrollExtent);
    expect(customize.hitTestable(), findsOneWidget);
    expect(tester.getRect(destination), destinationBounds);

    await tester.tapAndSettle(recent.hitTestable());
    expect(highlight(tester, recent), isNot(Colors.transparent));
    expect(recent.hitTestable(), findsOneWidget);
    expect(position.outOfRange, isFalse);
    expect(tester.getRect(destination).top, destinationBounds.top);
    await tester.pump(GalleryMotion.glanceHighlight);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

class _DelayedGlanceStore extends MemorySettingsStore {
  bool failFirst = false;
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> write(String key, String value) async {
    if (key == SettingsKeys.gallerySidebarGlance && !started.isCompleted) {
      started.complete();
      await release.future;
      if (failFirst) throw StateError('temporary failure');
    }
    await super.write(key, value);
  }
}
