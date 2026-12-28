import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/archive_document_store.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_async.dart';
import 'support/test_database.dart';
import 'support/gallery_scroll.dart';

void main() {
  AppDependencies appFor(_Documents documents) {
    final app = AppDependencies(
      database: testDatabase(),
      archiveDocumentStore: documents,
      settingsStore: MemorySettingsStore(),
      logger: AppLogger(store: MemoryLogStore()),
    );
    addTearDown(() async {
      app.dispose();
      await app.archiveTransfer.finishWrites();
    });
    return app;
  }

  Future<void> mount(WidgetTester tester, AppDependencies app) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 892);
    addTearDown(tester.view.reset);
    await tester.runAsync(app.init);
    await tester.pumpWidget(GalleryApp(liveApp: app));
    await tester.pumpAndSettle();
    await tester.runAsync(() => app.cardRepository.getAllCards());
    await tester.pumpAndSettle();
  }

  for (final (back, invalid) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets('导入准备期间离开设置后不再弹旧预览或报错 返回=$back 损坏=$invalid', (tester) async {
      final documents = _Documents();
      final gate = documents.opening = Completer<PickedArchiveDocument?>();
      final app = appFor(documents);
      await mount(tester, app);
      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      final import = find.text('导入卡片记录');
      await tester.scrollUntilVisible(
        import,
        150,
        scrollable: galleryVerticalScroll(),
      );
      await tester.tap(import);
      await tester.pump();
      expect(app.archiveTransfer.busy, isTrue);
      final feedback = find.text('问题反馈');
      await tester.scrollUntilVisible(
        feedback,
        200,
        scrollable: galleryVerticalScroll(),
      );
      await tester.ensureVisible(feedback);
      await tester.pumpAndSettle();
      await tester.tap(feedback);
      await tester.pumpAndSettle();
      if (back) {
        expect(await tester.binding.handlePopRoute(), isTrue);
        await tester.pumpAndSettle();
      }
      if (invalid) {
        gate.completeError(const FormatException('已离开的导入错误'));
      } else {
        gate.complete(_file());
      }
      await tester.pumpAndSettle();
      expect(app.archiveTransfer.busy, isFalse);
      expect(find.text('导入卡片 JSON'), findsNothing);
      expect(find.text('已离开的导入错误'), findsNothing);
      expect(app.archiveTransfer.hasPendingImport, isFalse);
      expect(await tester.runAsync(app.cardRepository.getAllCards), isEmpty);
      if (back) {
        documents
          ..opening = null
          ..next = _file();
        await tester.scrollUntilVisible(
          import,
          -200,
          scrollable: galleryVerticalScroll(),
        );
        await tester.ensureVisible(import);
        await tester.pumpAndSettle();
        await tester.tap(import);
        await tester.pumpAndSettle();
        expect(find.text('导入卡片 JSON'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, '导入'));
        await tester.pumpAndSettle();
        // The dialog can finish animating while the import worker is still
        // preparing the transaction. Let its real event queue make progress.
        await pumpUntilGalleryReady(
          tester,
          () => !app.archiveTransfer.busy,
          '重新选择文件后应完成导入',
        );
        await tester.pumpAndSettle();
        expect(
          await tester.runAsync(app.cardRepository.getAllCards),
          hasLength(1),
        );
        expect(app.archiveTransfer.hasPendingImport, isFalse);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  testWidgets('文件选择取消与预览取消都不写入卡片', (tester) async {
    final documents = _Documents();
    final app = appFor(documents);
    await mount(tester, app);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    final import = find.text('导入卡片记录');
    await tester.scrollUntilVisible(
      import,
      150,
      scrollable: galleryVerticalScroll(),
    );
    await tester.tap(import);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('导入失败'), findsNothing);
    documents.next = _file();
    await tester.tap(import);
    await tester.pumpAndSettle();
    expect(app.archiveTransfer.hasPendingImport, isTrue);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(app.archiveTransfer.hasPendingImport, isFalse);
    await tester.tap(import);
    await tester.pumpAndSettle();
    expect(app.archiveTransfer.hasPendingImport, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(app.archiveTransfer.hasPendingImport, isFalse);
    expect(await tester.runAsync(app.cardRepository.getAllCards), isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('nav-cards')));
    await tester.pumpAndSettle();
    expect(find.text('还没有保存的卡片'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('备份准备期间离开设置又返回不再弹旧保存窗口，新导出仍可用', (tester) async {
    final documents = _Documents()..next = _file();
    final app = appFor(documents);
    await tester.runAsync(
      () async => app.archiveTransfer.confirmImport(
        (await app.archiveTransfer.pickImport())!,
      ),
    );
    await mount(tester, app);
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    Future<void> startExport({bool scrollBack = false}) async {
      final export = find.text('导出卡片记录');
      await tester.scrollUntilVisible(
        export,
        scrollBack ? -150 : 150,
        scrollable: galleryVerticalScroll(),
      );
      await tester.ensureVisible(export);
      await tester.pumpAndSettle();
      await tester.tap(export);
      await tester.pumpAndSettle();
      await tester.tap(find.text('完整备份'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('选择保存位置'));
      await tester.pumpAndSettle();
    }

    // Hold the archive read behind a transaction until navigation completes.
    final gate = Completer<void>();
    final lock = app.cardRepository.db.transaction(() => gate.future);
    try {
      await startExport();
      expect(app.archiveTransfer.busy, isTrue);
      final feedback = find.text('问题反馈');
      await tester.scrollUntilVisible(
        feedback,
        200,
        scrollable: galleryVerticalScroll(),
      );
      await tester.ensureVisible(feedback);
      await tester.pumpAndSettle();
      await tester.tap(feedback);
      await tester.pumpAndSettle();
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
    } finally {
      gate.complete();
      await tester.pump();
      await lock;
    }
    await pumpUntilGalleryReady(
      tester,
      () => !app.archiveTransfer.busy,
      '离开后应释放导出操作',
    );
    expect(documents.saved, isNull);
    expect(find.textContaining('已保存：'), findsNothing);
    await startExport(scrollBack: true);
    await pumpUntilGalleryReady(
      tester,
      () => documents.saved != null,
      '用户重新选择保存位置后可以保存',
    );
    expect(documents.saved, contains('trafarch.archive'));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('单卡菜单导出限制卡片范围并遵守字段选择', (tester) async {
    final documents = _Documents()..next = _file(twoCards: true);
    final app = appFor(documents);
    await tester.runAsync(
      () async => app.archiveTransfer.confirmImport(
        (await app.archiveTransfer.pickImport())!,
      ),
    );
    await mount(tester, app);
    await tester.tap(find.byKey(const ValueKey('nav-cards')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('示例通勤卡'));
    await pumpUntilGalleryReady(
      tester,
      () => find.byTooltip('导出本卡记录').evaluate().isNotEmpty,
      '选择的卡片加载后应可导出本卡记录',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('导出本卡记录'));
    await tester.pumpAndSettle();
    expect(find.text('导出：示例通勤卡'), findsOneWidget);
    await tester.tap(find.text('清空选择'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxListTile, '卡片名称'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '选择保存位置'))
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.text('选择保存位置'));
    await tester.pumpAndSettle();
    await tester.runAsync(app.archiveTransfer.finishWrites);
    await tester.pumpAndSettle();
    expect(
      documents.saved,
      isNotNull,
      reason: tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .join(' | '),
    );
    final output = jsonDecode(documents.saved!) as Map<String, dynamic>;
    expect(output['fields'], ['card_name']);
    expect(output['records'], [
      {'card_name': '示例通勤卡'},
    ]);
    expect(documents.saved, isNot(contains('0000123')));
    expect(documents.saved, isNot(contains('第二张卡')));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

PickedArchiveDocument _file({bool twoCards = false}) => PickedArchiveDocument(
  name: '通勤记录.json',
  content: jsonEncode({
    'format': 'trafarch.records',
    'version': 1,
    'exportedAt': '2026-10-26T12:00:00Z',
    'fields': ['card_name', 'card_number', 'entry_station', 'amount'],
    'records': [
      {
        'card_name': '示例通勤卡',
        'card_number': '0000123',
        'entry_station': '001号站',
        'amount': '2.50',
      },
      if (twoCards)
        {
          'card_name': '第二张卡',
          'card_number': '0000456',
          'entry_station': '002号站',
          'amount': '3.00',
        },
    ],
  }),
);

class _Documents implements ArchiveDocumentStore {
  PickedArchiveDocument? next;
  Completer<PickedArchiveDocument?>? opening;
  String? saved;
  @override
  Future<PickedArchiveDocument?> openJson() async => opening?.future ?? next;
  @override
  Future<String?> saveJson(String fileName, String content) async {
    saved = content;
    return fileName;
  }
}
