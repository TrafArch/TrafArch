import 'dart:io';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_transfer_dialogs.dart';
import 'package:transit_card_analyzer/gallery/gallery_popup.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart'
    show showTuReaderCardSelection, TuReaderCardChoices;
import 'package:transit_card_analyzer/features/archive/application/tu_reader_import.dart';
import 'package:transit_card_analyzer/features/archive/data/tu_reader_backup.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/settings/presentation/diagnostic_export_dialog.dart';
import 'package:transit_card_analyzer/features/updates/update_prompt.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';
import 'package:transit_card_analyzer/shared/diagnostics/diagnostic_event.dart';
import 'package:transit_card_analyzer/shared/presentation/application_evidence_panel.dart';

import 'support/gallery_popup_geometry.dart';
import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_capture.dart';
import 'support/test_database.dart';

void main() {
  final reveal = find.byValueKey('gallery-popup-reveal');
  final captureDir = Platform.environment['GALLERY_POPUP_ROUTES_CAPTURE_DIR'];
  late GlobalKey captureBoundary;

  final captureFrame = galleryFrameRecorder(captureDir);

  Future<void> capture(WidgetTester tester, String name) async {
    if (captureDir == null) return;
    await prepareGalleryCapture(tester, outputDirectory: captureDir);
    await tester.pump();
    await captureFrame(tester, captureBoundary, name);
  }

  Future<void> mountHost(
    WidgetTester tester,
    String label,
    Future<void> Function(BuildContext) open, {
    bool reducedMotion = false,
    GlobalKey? boundary,
  }) async {
    tester.useGallerySize(const Size(420, 780));
    captureBoundary = boundary ?? GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: captureBoundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(fontFamily: 'sans-serif'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: reducedMotion),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => open(context),
                  child: Text(label),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tapAndPump(find.text(label));
  }

  Future<void> openAlertDialog(BuildContext context) => showGalleryDialog<void>(
    context: context,
    builder: (_) =>
        const AlertDialog(title: Text('确认操作'), content: Text('对话框正文')),
  );

  Future<void> openExport(BuildContext context) =>
      showArchiveExportDialog(context);

  testWidgets('普通对话框与导出弹窗只套用一层中心揭示', (tester) async {
    await mountHost(tester, '打开确认', openAlertDialog);
    expect(reveal, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 90));
    expect(reveal, findsOneWidget);
    await tester.pumpAndSettle();
    expect(reveal, findsOneWidget);
    Navigator.of(tester.element(find.text('确认操作'))).pop();
    await tester.pumpFromStart(60);
    expect(reveal, findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('确认操作'), findsNothing);

    await mountHost(tester, '打开导出', openExport);
    expect(reveal, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 90));
    expect(reveal, findsOneWidget);
    await tester.pumpAndSettle();
    expect(reveal, findsOneWidget);
    expect(find.text('完整备份'), findsOneWidget);
  });

  testWidgets('减少动态效果时两种路由都不裁切', (tester) async {
    await mountHost(tester, '打开确认', openAlertDialog, reducedMotion: true);
    expect(reveal, findsNothing);
    await tester.pumpAndSettle();
    expect(reveal, findsNothing);
    Navigator.of(tester.element(find.text('确认操作'))).pop();
    await tester.pumpAndSettle();

    await mountHost(tester, '打开导出', openExport, reducedMotion: true);
    expect(reveal, findsNothing);
    await tester.pumpAndSettle();
    expect(reveal, findsNothing);
  });

  void expectSurfaceClip(WidgetTester tester, String title, double progress) {
    final (bounds, expected) = galleryRevealRects(
      tester,
      galleryDialogCard(title),
      reveal,
      progress,
    );
    final clips = tester.layers.whereType<ClipRectLayer>().where(
      (layer) =>
          (layer.clipRect!.width - bounds.width).abs() < .01 &&
          (layer.clipRect!.height - expected.height).abs() < .01,
    );
    expect(clips, hasLength(1), reason: 'Reveal must use the Material bounds');
    expect(clips.single.clipRect!.center.dx, closeTo(expected.center.dx, .01));
    expect(clips.single.clipRect!.center.dy, closeTo(expected.center.dy, .01));
    expect(bounds.height, lessThan(tester.view.physicalSize.height));
  }

  testWidgets('应用证据记录原码沿用同一中心揭示并保留关闭', (tester) async {
    tester.useGallerySize(const Size(420, 780));
    final evidence = ApplicationEvidence(
      appId: 'tu',
      displayName: '测试应用',
      observations: const {'SFI 0x18 · #1': 'A1B2C3D4'},
    );
    final boundary = GlobalKey();
    await prepareGalleryCapture(tester, outputDirectory: captureDir);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(fontFamily: 'sans-serif'),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ApplicationEvidencePanel(applications: [evidence]),
            ),
          ),
        ),
      ),
    );
    await tester.tapAndPump(find.text('查看记录原码'));
    expect(reveal, findsOneWidget);
    if (captureDir != null) {
      await captureFrame(tester, boundary, 'evidence-records-enter-0ms');
      await tester.pump(const Duration(milliseconds: 40));
      await captureFrame(tester, boundary, 'evidence-records-enter-40ms');
      await tester.pump(const Duration(milliseconds: 50));
    } else {
      await tester.pump(const Duration(milliseconds: 90));
    }
    expectSurfaceClip(tester, '测试应用 · 记录原码', popupEnter90ms);
    await tester.pumpAndSettle();
    expect(find.textContaining('A1B2C3D4'), findsOneWidget);
    if (captureDir != null) {
      await captureFrame(tester, boundary, 'evidence-records-settled');
    }
    await tester.tapAndPump(find.text('关闭'), advanceMs: 60);
    expect(reveal, findsOneWidget);
    expectSurfaceClip(tester, '测试应用 · 记录原码', popupExit60ms);
    if (captureDir != null) {
      await captureFrame(tester, boundary, 'evidence-records-exit-60ms');
      await tester.pump(const Duration(milliseconds: 60));
      await captureFrame(tester, boundary, 'evidence-records-exit-120ms');
    }
    await tester.pumpAndSettle();
    expect(reveal, findsNothing);
    expect(find.text('测试应用 · 记录原码'), findsNothing);
    // Only the records dialog closed; the expert panel stays mounted.
    expect(find.text('查看记录原码'), findsOneWidget);
    expect(find.text('逐应用探测'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final export in [false, true]) {
    testWidgets('surface geometry enter and exit export=$export', (
      tester,
    ) async {
      final title = export ? '导出卡片 JSON' : '确认操作';
      await mountHost(tester, '打开', export ? openExport : openAlertDialog);
      await tester.pump(const Duration(milliseconds: 90));
      expectSurfaceClip(tester, title, popupEnter90ms);
      await capture(tester, export ? 'export-enter-90ms' : 'alert-enter-90ms');
      final element = tester.element(find.text(title));
      await tester.pumpAndSettle();
      expect(tester.element(find.text(title)), same(element));
      Navigator.of(element).pop();
      await tester.pumpFromStart(60);
      expectSurfaceClip(tester, title, popupExit60ms);
      await capture(tester, export ? 'export-exit-60ms' : 'alert-exit-60ms');
      await tester.pumpAndSettle();
      expect(find.text(title), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'root SimpleDialog returns one choice and cancels predictive back',
    (tester) async {
      var completions = 0;
      String? result;
      await mountHost(tester, '冲突', (context) async {
        result = await showGalleryDialog<String>(
          context: context,
          builder: (context) => SimpleDialog(
            title: const Text('记录已存在'),
            children: [
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, 'skip'),
                child: const Text('跳过'),
              ),
            ],
          ),
        );
        completions++;
      });
      await tester.pumpAndSettle();
      final route =
          ModalRoute.of(tester.element(find.text('记录已存在')))!
              as GalleryDialogRoute<String>;
      route.handleStartBackGesture(progress: 1);
      route.handleUpdateBackGestureProgress(progress: .55);
      await tester.pump();
      expectSurfaceClip(tester, '记录已存在', .55);
      route.handleCancelBackGesture();
      await tester.pumpAndSettle();
      expect(completions, 0);
      await tester.tap(find.text('跳过'));
      await tester.tap(find.text('跳过'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(result, 'skip');
      expect(completions, 1);
    },
  );

  testWidgets(
    'TU Reader selection uses the root reveal and returns its choices',
    (tester) async {
      final selection = TuReaderImport(const [
        TuReaderCard('test-card', '测试导入卡片', [{}], {}),
      ], const []);
      TuReaderCardChoices? result;
      var completions = 0;
      await mountHost(tester, '导入', (context) async {
        result = await showTuReaderCardSelection(context, selection);
        completions++;
      });
      await tester.pump(const Duration(milliseconds: 90));
      expectSurfaceClip(tester, '选择行旅录卡片', popupEnter90ms);
      await capture(tester, 'import-selection-enter-90ms');
      await tester.pumpAndSettle();
      final checkbox = find.byType(CheckboxListTile);
      await tester.tapAndPump(checkbox);
      final confirm = find.widgetWithText(FilledButton, '匹配并预览');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await tester.tapAndPump(checkbox);
      await capture(tester, 'import-selection-settled');
      await tester.tapAndPump(confirm, advanceMs: 60);
      expectSurfaceClip(tester, '选择行旅录卡片', popupExit60ms);
      await capture(tester, 'import-selection-exit-60ms');
      await tester.pumpAndSettle();
      expect(completions, 1);
      expect(result!.excluded, isEmpty);
      expect(result!.targets, isEmpty);
    },
  );

  testWidgets('root form keeps focus through entry and Escape cancels once', (
    tester,
  ) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var completions = 0;
    await mountHost(tester, '表单', (context) async {
      await showGalleryDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('独立表单'),
          content: TextField(focusNode: focus, autofocus: true),
        ),
      );
      completions++;
    });
    await tester.pump(const Duration(milliseconds: 90));
    await tester.enterText(find.byType(TextField), '测试名称');
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(find.text('测试名称'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(completions, 1);
    expect(focus.hasFocus, isFalse);
  });

  testWidgets('export scroll owns the gesture and a short pull restores', (
    tester,
  ) async {
    await mountHost(tester, '导出', openExport);
    await tester.pumpAndSettle();
    final scrollable = find
        .byType(ArchiveExportDialogContent)
        .descendant(find.byType(Scrollable))
        .first;
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    final initial = tester.getRect(galleryDialogCard('导出卡片 JSON'));
    final scroll = await tester.startGesture(tester.getCenter(scrollable));
    await scroll.moveBy(const Offset(0, 24));
    await scroll.moveBy(const Offset(0, 40));
    await tester.pump();
    expect(position.pixels, lessThan(position.maxScrollExtent));
    expect(tester.getRect(galleryDialogCard('导出卡片 JSON')), initial);
    await scroll.cancel();
    await tester.pumpAndSettle();
    position.jumpTo(0);
    await tester.pump();
    final drag = await tester.startGesture(tester.getCenter(scrollable));
    await drag.moveBy(const Offset(0, 24));
    await drag.moveBy(const Offset(0, 35));
    await tester.pump();
    expect(
      tester.getTopLeft(galleryDialogCard('导出卡片 JSON')).dy,
      greaterThan(initial.top),
    );
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(galleryDialogCard('导出卡片 JSON')), initial);
    await tester.tapAndSettle(find.text('取消'));
  });

  testWidgets('diagnostic cleanup closes only the top dialog', (tester) async {
    final logger = AppLogger(store: MemoryLogStore())..enabled = true;
    logger.startSession('popup-test').end(DiagnosticOutcome.success);
    final app = AppDependencies(
      database: testDatabase(),
      bundle: MissingTestAssets(),
      settingsStore: MemorySettingsStore(),
      logger: logger,
    );
    addTearDown(app.dispose);
    await mountHost(
      tester,
      '日志',
      (context) => showDiagnosticExportDialog(context, app),
    );
    // The manager reads an in-memory snapshot before pushing its route.
    await tester.pumpFromStart(90);
    expect(reveal, findsOneWidget);
    expectSurfaceClip(tester, '日志管理器', popupEnter90ms);
    await tester.pumpAndSettle();
    await tester.tapAndPump(find.text('清理所选'), advanceMs: 90);
    expect(reveal, findsNWidgets(2));
    await capture(tester, 'diagnostic-stacked-enter-90ms');
    await tester.pumpAndSettle();
    await capture(tester, 'diagnostic-stacked-settled');
    await tester.tapAndSettle(find.widgetWithText(TextButton, '取消').last);
    expect(find.text('日志管理器'), findsOneWidget);
    expect(reveal, findsOneWidget);
    expect((await app.diagnostics.sessions()), hasLength(1));
    await tester.tapAndSettle(find.widgetWithText(TextButton, '取消'));
    expect(reveal, findsNothing);
  });

  testWidgets(
    'update prompt uses the common reveal and invokes injected action once',
    (tester) async {
      var calls = 0;
      final opened = Completer<bool>();
      final manifest = UpdateManifest.fromJson({
        'format_version': 1,
        'app': {
          'version': 'test',
          'build': 9999,
          'notes': '本地测试更新说明',
          'download_url': 'https://example.invalid/test',
        },
      });
      await mountHost(
        tester,
        '更新',
        (context) => showUpdateDialog(
          context,
          manifest,
          openUrl: (_) {
            calls++;
            return opened.future;
          },
        ),
      );
      await tester.pump(const Duration(milliseconds: 90));
      expectSurfaceClip(tester, '发现新版本 test', popupEnter90ms);
      await capture(tester, 'update-enter-90ms');
      await tester.pumpAndSettle();
      await capture(tester, 'update-settled');
      await tester.tapAndPump(find.text('前往下载'));
      await tester.tap(find.text('前往下载'));
      expect(calls, 1);
      opened.complete(true);
      await tester.pumpFromStart(60);
      expectSurfaceClip(tester, '发现新版本 test', popupExit60ms);
      await capture(tester, 'update-exit-60ms');
      await tester.pumpAndSettle();
      expect(reveal, findsNothing);
    },
  );

  if (captureDir != null) {
    testWidgets('capture alert and export dialog enter, mid, settled', (
      tester,
    ) async {
      await prepareGalleryCapture(tester, outputDirectory: captureDir);
      final alertBoundary = GlobalKey();
      await mountHost(tester, '打开确认', openAlertDialog, boundary: alertBoundary);
      await captureFrame(tester, alertBoundary, 'alert-enter-0ms');
      await tester.pump(const Duration(milliseconds: 90));
      await captureFrame(tester, alertBoundary, 'alert-enter-90ms');
      await tester.pumpAndSettle();
      await captureFrame(tester, alertBoundary, 'alert-settled');

      final exportBoundary = GlobalKey();
      await mountHost(tester, '打开导出', openExport, boundary: exportBoundary);
      await captureFrame(tester, exportBoundary, 'export-enter-0ms');
      await tester.pump(const Duration(milliseconds: 120));
      await captureFrame(tester, exportBoundary, 'export-enter-120ms');
      await tester.pumpAndSettle();
      await captureFrame(tester, exportBoundary, 'export-settled');
      expect(tester.takeException(), isNull);
    });
  }
}
