import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_async.dart';
import 'support/gallery_scroll.dart';
import 'support/test_database.dart';

void main() {
  for (final leaveSettings in [false, true]) {
    testWidgets('根弹窗或区域外的手动结果仍待查看，退出设置=$leaveSettings', (tester) async {
      tester.view.physicalSize = const Size(412, 892);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final gate = Completer<void>();
      final app = AppDependencies(
        database: testDatabase(),
        bundle: MissingTestAssets(),
        settingsStore: MemorySettingsStore(),
        logger: AppLogger(store: MemoryLogStore()),
        updateService: UpdateService(currentBuild: 1, manifestUrl: ''),
        updateReferenceStream: (_) async {
          await gate.future;
          return VisualUpdateResult.updated;
        },
      );
      addTearDown(app.dispose);
      await tester.runAsync(app.init);
      await tester.pumpWidget(
        GalleryApp(
          liveApp: app,
          claimStartupUpdatePrompt: () => true,
          railLineCatalog: GalleryRailLineCatalog.empty(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      final title = find.text('检查交通资料更新');
      await tester.scrollUntilVisible(
        title,
        250,
        scrollable: galleryVerticalScroll(),
      );
      await tester.ensureVisible(title);
      await tester.pumpAndSettle();
      final startup = app.checkReferenceUpdatesAtStartup();
      await tester.tap(title);
      await pumpUntilGalleryReady(
        tester,
        () => app.referenceUpdates.current != null,
        '手动检查加入启动更新',
      );
      final context = tester.element(title);
      final root = Navigator.of(context, rootNavigator: true);
      expect(root, isNot(same(Navigator.of(context))));
      expect(app.referenceUpdates.pendingManualCheck, isNotNull);
      if (leaveSettings) {
        final position = Scrollable.of(context).position;
        position.jumpTo(position.pixels + tester.getTopLeft(title).dy - 945);
      } else {
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => const Dialog.fullscreen(child: Text('发现新版本')),
          ),
        );
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      if (leaveSettings) {
        expect(tester.getTopLeft(title).dy, greaterThan(892));
      } else {
        expect(find.text('发现新版本'), findsOneWidget);
      }
      gate.complete();
      await pumpUntilGalleryReady(
        tester,
        () => app.referenceUpdates.current == null,
        '等待交通资料检查结束',
      );
      await tester.pumpAndSettle();
      await startup;
      expect(app.referenceUpdates.pendingManualCheck, isNotNull);
      if (leaveSettings) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('交通资料已更新'), findsOneWidget);
        await tester.tap(find.text('知道了'));
      } else {
        root.pop();
        await tester.pumpAndSettle();
        expect(find.textContaining('TU：已更新'), findsOneWidget);
      }
      await tester.pumpAndSettle();
      expect(find.text('交通资料已更新'), findsNothing);
      expect(app.referenceUpdates.pendingManualCheck, isNull);
      expect(app.referenceUpdates.pendingAutomaticReport, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
