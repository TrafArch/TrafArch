import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_view.dart';
import 'support/gallery_async.dart';
import 'support/test_database.dart';

void main() {
  testWidgets('手动检查失败后只在主动复制时提供脱敏诊断，复制不重新联网', (tester) async {
    tester.useGallerySize(const Size(412, 892), dimensionsOnly: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var checks = 0;
    final app = AppDependencies(
      database: testDatabase(),
      bundle: MissingTestAssets(),
      settingsStore: MemorySettingsStore(),
      logger: AppLogger(store: MemoryLogStore()),
      updateService: UpdateService(currentBuild: 1, manifestUrl: ''),
      updateReferenceStream: (stream) async {
        checks++;
        if (stream == ReferenceUpdateStream.tu) {
          throw const VisualUpdateException(
            VisualUpdateFailure.gateway,
            stage: ReferenceRequestStage.manifest,
            gateway: ReferenceGatewayException(
              'private-response',
              statusCode: 403,
            ),
          );
        }
        return VisualUpdateResult.upToDate;
      },
    );
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    await tester.mountAndSettle(
      GalleryApp(
        liveApp: app,
        claimStartupUpdatePrompt: () => true,
        railLineCatalog: GalleryRailLineCatalog.empty(),
      ),
    );
    final copied = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tapAndSettle(find.byTooltip('设置'));
    final title = find.text('检查交通资料更新');
    await tester.scrollGalleryTo(title, 250);
    await tester.ensureVisibleAndSettle(title);
    final copy = find.text('复制更新诊断');
    expect(copy, findsNothing);
    await tester.tap(title);
    await tester.waitUntil(
      () => app.referenceUpdates.diagnostics != null,
      '等待检查诊断',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('403'), findsOneWidget);
    expect(copy, findsOneWidget);
    expect(copied, isEmpty);
    await tester.ensureVisibleAndSettle(copy);
    await tester.tap(copy);
    await tester.pumpFromStart(400);
    expect(checks, 4);
    expect(copied.single, isNot(contains('private')));
    final failure = jsonDecode(
      copied.single,
    )['rounds'].single['failures'].single;
    expect(failure['statusCode'], 403);
    expect(failure['stage'], 'manifest');
    expect(find.textContaining('已复制到剪贴板'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final leaveSettings in [false, true]) {
    testWidgets('根弹窗或区域外的手动结果仍待查看，退出设置=$leaveSettings', (tester) async {
      tester.useGallerySize(const Size(412, 892), dimensionsOnly: true);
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
      await tester.mountAndSettle(
        GalleryApp(
          liveApp: app,
          claimStartupUpdatePrompt: () => true,
          railLineCatalog: GalleryRailLineCatalog.empty(),
        ),
      );
      await tester.tapAndSettle(find.byTooltip('设置'));
      final title = find.text('检查交通资料更新');
      await tester.scrollGalleryTo(title, 250);
      await tester.ensureVisibleAndSettle(title);
      final startup = app.checkReferenceUpdatesAtStartup();
      await tester.tap(title);
      await tester.waitUntil(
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
      await tester.pumpFromStart(400);
      if (leaveSettings) {
        expect(tester.getTopLeft(title).dy, greaterThan(892));
      } else {
        expect(find.text('发现新版本'), findsOneWidget);
      }
      gate.complete();
      await tester.waitUntil(
        () => app.referenceUpdates.current == null,
        '等待交通资料检查结束',
      );
      await tester.pumpAndSettle();
      await startup;
      expect(app.referenceUpdates.pendingManualCheck, isNotNull);
      if (leaveSettings) {
        await tester.popAndSettle();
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
