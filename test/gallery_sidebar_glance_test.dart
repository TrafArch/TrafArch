import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/internal_preview_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

void main() {
  Finder glance(GalleryGlanceType type) =>
      find.byKey(ValueKey('gallery-glance-${type.name}'));

  final rail = find.byKey(const ValueKey('gallery-navigation'));
  final toggle = find.byKey(const ValueKey('gallery-rail-toggle'));
  final customize = find.byKey(
    const ValueKey('gallery-sidebar-glance-customize'),
  );
  final editor = find.byKey(const ValueKey('gallery-sidebar-glance-editor'));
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
    await tester.pumpWidget(InternalPreviewApp(previewSettingsStore: store));
    await tester.pumpAndSettle();
  }

  Color? highlight(WidgetTester tester, Finder item) {
    final widget = tester.widget<AnimatedContainer>(
      find.descendant(of: item, matching: find.byType(AnimatedContainer)),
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
    await tester.tap(count);
    await tester.pumpAndSettle();
    await tester.tap(customize);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('移除最近使用'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pump();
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
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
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
      await tester.tap(count);
      await tester.pumpAndSettle();
      Future<void> toggleAndSave() async {
        await tester.tap(customize);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(SwitchListTile, '隐藏金额'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, '保存'));
        await tester.pump();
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
        await tester.tap(find.text('重试保存'));
        await tester.pumpAndSettle();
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
    final hiddenAmount = find.descendant(
      of: amounts,
      matching: find.text('•••'),
    );
    expect(hiddenAmount, findsOneWidget);

    await tester.tap(count);
    await tester.pumpAndSettle();
    expect(tester.getSize(rail).width, greaterThan(compactWidth));
    expect(highlight(tester, count), isNot(Colors.transparent));
    expect(hiddenAmount, findsOneWidget);

    await tester.tap(customize);
    await tester.pumpAndSettle();
    expect(editor, findsOneWidget);
    await tester.tap(find.byTooltip('移除最近使用'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ActionChip, '本月花销'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('上移本月花销'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, '隐藏金额'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(editor, findsNothing);
    expect(recent, findsNothing);
    expect(
      tester.getTopLeft(month).dy,
      lessThan(tester.getTopLeft(amounts).dy),
    );
    expect(hiddenAmount, findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(InternalPreviewApp(previewSettingsStore: store));
    await tester.pumpAndSettle();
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

      await tester.tap(count);
      await tester.pump();
      await tester.pump(partial);
      expect(tester.getSize(rail).width, greaterThan(compactWidth));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.getSize(rail).width, compactWidth);
      expect(highlight(tester, count), Colors.transparent);

      await tester.tap(count);
      await tester.pump();
      await tester.pump(partial);
      await tester.tap(trips);
      await tester.pumpAndSettle();
      expect(highlight(tester, count), Colors.transparent);
      expect(highlight(tester, trips), isNot(Colors.transparent));
      await tester.pump(GalleryMotion.glanceHighlight);
      await tester.pumpAndSettle();
      expect(highlight(tester, trips), Colors.transparent);
    },
  );

  testWidgets('glance scrolls at 480dp without moving rail destinations', (
    tester,
  ) async {
    await start(tester, MemorySettingsStore(), const Size(1200, 480));
    final destination = find.byKey(const ValueKey('nav-cards'));
    final destinationBounds = tester.getRect(destination);
    final scrollable = find.descendant(
      of: rail,
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));

    await tester.drag(scrollable, const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(position.pixels, position.minScrollExtent);

    await tester.drag(scrollable, const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);
    expect(customize.hitTestable(), findsOneWidget);
    expect(tester.getRect(destination), destinationBounds);

    await tester.tap(recent.hitTestable());
    await tester.pumpAndSettle();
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
