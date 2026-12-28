import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_layout.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/test_database.dart';

void main() {
  testWidgets('首页仅在进入贴卡步骤后布局手机和交通卡，取消后恢复静态图标', (tester) async {
    final controller = GalleryController(GalleryData.live());
    addTearDown(controller.dispose);
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pumpAndSettle();
    final prompt = find.byKey(const ValueKey('home-read-prompt'));
    final illustration = find.byKey(const ValueKey('home-read-illustration'));
    final phone = find.byKey(const ValueKey('home-read-phone'));
    final card = find.byKey(const ValueKey('home-read-card-position'));
    final original = tester.element(prompt);
    final bounds = tester.getRect(illustration);
    expect(
      find.descendant(
        of: illustration,
        matching: find.byIcon(Icons.nfc_rounded),
      ),
      findsOneWidget,
    );
    expect(phone, findsNothing);
    expect(card, findsNothing);

    await tester.tap(find.text('开始读取'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.element(prompt), same(original));
    // The stage translates vertically until its entry settles.
    expect(tester.getSize(illustration), bounds.size);
    expect(phone, findsOneWidget);
    expect(card, findsOneWidget);
    controller.update(controller.cancelRead);
    await tester.pumpAndSettle();
    expect(find.text('开始读取'), findsOneWidget);
    expect(tester.getRect(illustration), bounds);
    expect(phone, findsNothing);
    expect(card, findsNothing);
  });

  testWidgets('没有待预渲染的卡面时首页不布局隐藏的卡面容器', (tester) async {
    final app = AppDependencies(
      database: testDatabase(),
      bundle: MissingTestAssets(),
      logger: AppLogger(store: MemoryLogStore()),
      settingsStore: MemorySettingsStore(),
    );
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    await tester.pumpWidget(GalleryApp(liveApp: app));
    await tester.pumpAndSettle();
    expect(find.text('开始读取'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-read-illustration')),
        matching: find.byWidgetPredicate(
          (widget) => widget is Opacity && widget.opacity == 0,
        ),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byWidgetPredicate(
          (widget) => widget is Offstage && widget.offstage,
          skipOffstage: false,
        ),
        matching: find.byType(GalleryReadingSurface, skipOffstage: false),
        skipOffstage: false,
      ),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
