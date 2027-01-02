import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/settings/presentation/diagnostic_export_dialog.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/gallery/gallery_feedback.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/platform/storage/log_exporter.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/shared/diagnostics/diagnostic_event.dart';

import 'support/gallery_actions.dart';
import 'support/test_database.dart';

void main() {
  for (final clear in [false, true]) {
    testWidgets('最近日志是扫码时默认操作首条，不误选屏幕外的旧读卡记录 clear=$clear', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 560);
      addTearDown(tester.view.reset);
      var at = DateTime(2026, 12, 15, 10);
      final store = MemoryLogStore();
      final logger = AppLogger(store: store, now: () => at)..enabled = true;
      logger.startSession('older-card').end(DiagnosticOutcome.success);
      for (var i = 1; i <= 8; i++) {
        at = at.add(const Duration(minutes: 1));
        logger
            .startSession('qr-$i', kind: DiagnosticSessionKind.qr)
            .end(DiagnosticOutcome.success);
      }
      final exporter = _Exporter();
      await _mountManager(tester, logger, exporter: exporter, feedback: false);
      final first = find.byType(CheckboxListTile).first;
      expect(tester.widget<CheckboxListTile>(first).value, isTrue);
      if (clear) {
        await tester.tapAndSettle(find.text('清理所选'));
        await tester.tapAndSettle(find.widgetWithText(FilledButton, '清理'));
        expect(store.sessions, contains('older-card'));
        expect(store.sessions, isNot(contains('qr-8')));
        expect(store.sessions, hasLength(8));
      } else {
        await tester.tapAndSettle(find.widgetWithText(FilledButton, '导出'));
        final rows = jsonDecode(exporter.content!)['sessions'] as List;
        expect(rows.single['sessionId'], 'qr-8');
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final size in const [
    Size(360, 400),
    Size(320, 480),
    Size(280, 400),
    Size(240, 320),
    Size(600, 320),
  ]) {
    testWidgets('日志管理器在 $size 可滚动选择并导出，缩窗保留选择', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final logger = _finishedLog();
      final exporter = _Exporter();
      await _mountManager(tester, logger, exporter: exporter, feedback: false);
      expect(tester.takeException(), isNull);
      final row = find.byType(CheckboxListTile);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tapAndSettle(row);
      expect(tester.widget<CheckboxListTile>(row).value, isFalse);
      final export = find.widgetWithText(FilledButton, '导出');
      expect(tester.widget<FilledButton>(export).onPressed, isNull);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(row).value, isFalse);
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tapAndSettle(row);
      expect(tester.takeException(), isNull);
      expect(export.hitTestable(), findsOneWidget);
      await tester.tapAndSettle(export);
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        (jsonDecode(exporter.content!)['sessions'] as List).single['sessionId'],
        'finished',
      );
    });
  }

  testWidgets('日志加载期间连点只打开一个管理器，关闭后可重开', (tester) async {
    final store = _DelayedEntries();
    final logger = AppLogger(store: store)..enabled = true;
    logger.startSession('finished').end(DiagnosticOutcome.success);
    await _mountManager(tester, logger, open: false);
    await tester.tap(find.text('打开日志'));
    await tester.tap(find.text('打开日志'));
    store.gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
    await tester.tapAndSettle(find.text('取消'));
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tapAndSettle(find.text('打开日志'));
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  for (final endsDuringOpen in [false, true]) {
    testWidgets('录制结束后管理器更新记录并启用清理 duringOpen=$endsDuringOpen', (tester) async {
      final store = _DelayedEntries();
      final logger = AppLogger(store: store)..enabled = true;
      final recording = logger.startSession('live');
      await _mountManager(tester, logger, open: false);
      await tester.tap(find.text('打开日志'));
      await tester.pump();
      if (endsDuringOpen) recording.end(DiagnosticOutcome.success);
      store.gate.complete();
      await tester.pumpAndSettle();
      final clear = find.widgetWithText(TextButton, '清理所选');
      if (!endsDuringOpen) {
        expect(tester.widget<TextButton>(clear).onPressed, isNull);
        recording.end(DiagnosticOutcome.success);
        await tester.pumpAndSettle();
      }
      expect(tester.widget<TextButton>(clear).onPressed, isNotNull);
      expect(find.textContaining('读取完成'), findsOneWidget);
      await tester.tapAndSettle(clear);
      await tester.tapAndSettle(find.widgetWithText(FilledButton, '清理'));
      expect(find.text('暂无日志记录'), findsOneWidget);
    });
  }

  testWidgets('录制结束触发保留上限清理后，仅导出仍存在的所选会话', (tester) async {
    final store = MemoryLogStore();
    final logger = AppLogger(store: store, maxSessions: 1)..enabled = true;
    logger.startSession('older').end(DiagnosticOutcome.success);
    await logger.flush();
    final current = logger.startSession('current');
    final exporter = _Exporter();
    await _mountManager(tester, logger, exporter: exporter);
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    await tester.tapAndSettle(find.text('全选记录'));
    current.end(DiagnosticOutcome.success);
    await tester.pumpAndSettle();
    expect(store.sessions.keys, ['current']);
    expect(find.byType(CheckboxListTile), findsOneWidget);
    _expectSelected(tester, isTrue);
    await tester.tapAndSettle(find.widgetWithText(FilledButton, '导出'));
    final sessions = jsonDecode(exporter.content!)['sessions'] as List;
    expect(sessions.single['sessionId'], 'current');
  });

  for (final listFails in [false, true]) {
    testWidgets('自动清理部分分段失败时管理器刷新勾选项 listFails=$listFails', (tester) async {
      final store = _SegmentDeleteFailure(listFails);
      final logger = AppLogger(store: store, maxSessions: 1)..enabled = true;
      logger.startSession('older').end(DiagnosticOutcome.success);
      await logger.flush();
      final current = logger.startSession('current');
      final exporter = _Exporter();
      await _mountManager(tester, logger, exporter: exporter);
      await tester.tapAndSettle(find.text('全选记录'));

      current.end(DiagnosticOutcome.success);
      await tester.pumpAndSettle();
      expect(store.didRemovePrefix, isTrue);
      expect(find.textContaining('读取完成'), findsOneWidget);
      expect(find.text('取消全选'), findsOneWidget);
      final export = find.widgetWithText(FilledButton, '导出');
      if (listFails) {
        expect(tester.widget<FilledButton>(export).onPressed, isNull);
        await tester.tapAndSettle(find.text('重试读取'));
      }
      final remaining = utf8.encode(store.sessions['older']!).length;
      final size = (remaining / 1024).toStringAsFixed(1);
      expect(find.textContaining('日志未完整记录 · $size KiB'), findsOneWidget);
      await tester.tapAndSettle(export);
      final sessions = jsonDecode(exporter.content!)['sessions'] as List;
      expect(sessions, hasLength(2));
      final older = sessions.singleWhere((s) => s['sessionId'] == 'older');
      expect(older['incomplete'], isTrue);
      expect(older['rawJsonl'], store.sessions['older']);
    });

    testWidgets('同一会话清理部分分段失败后按剩余内容刷新，可重试 listFails=$listFails', (
      tester,
    ) async {
      final store = _SegmentDeleteFailure(listFails);
      final logger = AppLogger(store: store)..enabled = true;
      logger.startSession('segmented').end(DiagnosticOutcome.success);
      await logger.flush();
      await _mountManager(tester, logger);
      expect(find.textContaining('读取完成'), findsOneWidget);

      await _removeSelected(tester);
      expect(find.textContaining('读取完成'), findsNothing);
      _expectSelected(tester, isTrue);
      if (listFails) {
        final export = find.widgetWithText(FilledButton, '导出');
        expect(tester.widget<FilledButton>(export).onPressed, isNull);
        await tester.tapAndSettle(find.text('重试读取'));
      } else {
        expect(find.textContaining('部分日志'), findsOneWidget);
      }
      final remaining = utf8.encode(store.sessions.values.single).length;
      final size = (remaining / 1024).toStringAsFixed(1);
      expect(find.textContaining('日志未完整记录 · $size KiB'), findsOneWidget);
      await _removeSelected(tester);
      expect(store.sessions, isEmpty);
      expect(find.byType(CheckboxListTile), findsNothing);
    });
  }

  testWidgets('清理第二条日志失败后仅保留并导出尚未删除的所选会话', (tester) async {
    final store = _PartialDelete();
    final logger = AppLogger(store: store)..enabled = true;
    logger.startSession('first').end(DiagnosticOutcome.success);
    logger.startSession('second').end(DiagnosticOutcome.success);
    await logger.flush();
    final exporter = _Exporter();
    await _mountManager(tester, logger, exporter: exporter);
    await tester.tapAndSettle(find.text('全选记录'));
    await _removeSelected(tester);
    expect(store.sessions, hasLength(1));
    expect(find.byType(CheckboxListTile), findsOneWidget);
    expect(find.textContaining('部分日志'), findsOneWidget);
    _expectSelected(tester, isTrue);
    await tester.tapAndSettle(find.widgetWithText(FilledButton, '导出'));
    final sessions = jsonDecode(exporter.content!)['sessions'] as List;
    expect(sessions.single['sessionId'], store.sessions.keys.single);
  });

  testWidgets('日志已清理但刷新失败时显示实际结果并保留其他记录', (tester) async {
    final store = _RefreshFailure();
    final logger = AppLogger(store: store)..enabled = true;
    logger.startSession('first').end(DiagnosticOutcome.success);
    logger.startSession('second').end(DiagnosticOutcome.success);
    await logger.flush();
    await _mountManager(tester, logger);
    await _removeSelected(tester);
    expect(store.sessions, hasLength(1));
    expect(find.textContaining('所选日志已清理'), findsOneWidget);
    expect(find.textContaining('列表刷新失败'), findsOneWidget);
    _expectSelected(tester, isFalse);
    _expectExportDisabled(tester);
  });

  for (final legacy in [false, true]) {
    testWidgets('单个文件读取失败仍能导出其他会话并在原处重试 legacy=$legacy', (tester) async {
      final store = _UnreadableLog(legacy);
      final logger = AppLogger(store: store)..enabled = true;
      if (legacy) {
        store.legacy = '旧版测试内容';
      } else {
        logger.startSession('blocked').end(DiagnosticOutcome.partial);
      }
      logger.startSession('ready').end(DiagnosticOutcome.success);
      await logger.flush();
      final exporter = _Exporter();
      await _mountManager(tester, logger, exporter: exporter);
      expect(find.byType(CheckboxListTile), findsNWidgets(2));
      expect(find.textContaining('暂时无法读取'), findsOneWidget);
      final export = find.widgetWithText(FilledButton, '导出');
      await tester.tapAndSettle(export);
      final rows = jsonDecode(exporter.content!)['sessions'] as List;
      expect(rows.single['sessionId'], 'ready');

      await tester.tapAndSettle(find.text('打开日志'));
      await tester.tapAndSettle(find.text('全选记录'));
      expect(tester.widget<FilledButton>(export).onPressed, isNull);
      store.blocked = false;
      await tester.tapAndSettle(find.text('重试读取'));
      expect(find.textContaining('暂时无法读取'), findsNothing);
      expect(find.text('取消全选'), findsOneWidget);
      await tester.tapAndSettle(export);
      expect(jsonDecode(exporter.content!)['sessions'], hasLength(2));
    });
  }

  for (final change in ['暂时不可读', '空文件', '已移除']) {
    testWidgets('导出发现所选日志有变化时同步列表，其他记录保留勾选（$change）', (tester) async {
      final store = _UnreadableLog(false)..blocked = false;
      final logger = AppLogger(store: store)..enabled = true;
      logger.startSession('blocked').end(DiagnosticOutcome.partial);
      logger.startSession('ready').end(DiagnosticOutcome.success);
      final exporter = _Exporter();
      await _mountManager(tester, logger, exporter: exporter);
      await tester.tapAndSettle(find.text('全选记录'));
      switch (change) {
        case '暂时不可读':
          store.blocked = true;
        case '空文件':
          store.sessions['blocked'] = '';
        case '已移除':
          store.sessions.remove('blocked');
      }
      final export = find.widgetWithText(FilledButton, '导出');
      final beforeExport = store.listings;
      await tester.tapAndSettle(export);
      expect(store.listings, beforeExport + 1);
      expect(exporter.content, isNull);
      expect(find.textContaining('部分读取'), findsNothing);
      expect(find.text('取消全选'), findsOneWidget);
      switch (change) {
        case '暂时不可读':
          _expectExportDisabled(tester);
          expect(find.textContaining('暂时无法读取'), findsOneWidget);
          store.blocked = false;
          await tester.tapAndSettle(find.text('重试读取'));
          expect(find.textContaining('部分读取'), findsOneWidget);
        case '空文件':
          _expectExportDisabled(tester);
          await tester.tapAndSettle(find.textContaining('没有可导出的内容'));
        case '已移除':
          _expectSelected(tester, isTrue);
      }
      await tester.tapAndSettle(export);
      final exported = jsonDecode(exporter.content!)['sessions'] as List;
      expect(
        exported.map((entry) => entry['sessionId']),
        unorderedEquals(['ready', if (change == '暂时不可读') 'blocked']),
      );
    });
  }

  testWidgets('不可读日志不会自动勾选或导出空内容，用户仍可明确选择清理', (tester) async {
    final store = _UnreadableLog(false);
    final logger = AppLogger(store: store)..enabled = true;
    logger.startSession('blocked').end(DiagnosticOutcome.failed);
    await logger.flush();
    await expectLater(logger.readSessions(), throwsStateError);
    await _mountManager(tester, logger);
    final tile = find.byType(CheckboxListTile);
    expect(tester.widget<CheckboxListTile>(tile).value, isFalse);
    await tester.tapAndSettle(tile);
    _expectExportDisabled(tester);
    await _removeSelected(tester);
    expect(store.sessions, isEmpty);
    expect(find.text('暂无日志记录'), findsOneWidget);
  });

  testWidgets('不可读的活动会话在重试读盘期间结束时自动刷新并可清理', (tester) async {
    final store = _UnreadableLog(false);
    final logger = AppLogger(store: store)..enabled = true;
    final sink = logger.startSession('blocked');
    await _mountManager(tester, logger);
    await tester.tapAndSettle(find.byType(CheckboxListTile));
    store.blocked = false;
    store.retry = Completer<void>();
    await tester.tap(find.text('重试读取'));
    await tester.pump();
    expect(store.retryStarted, isTrue);
    sink.end(DiagnosticOutcome.success);
    store.retry!.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('读取完成'), findsOneWidget);
    final clear = find.widgetWithText(TextButton, '清理所选');
    expect(tester.widget<TextButton>(clear).onPressed, isNotNull);
  });

  testWidgets('空日志不自动勾选，手动勾选可清理且不能导出', (tester) async {
    final store = MemoryLogStore()..sessions['empty'] = '';
    await _mountManager(tester, AppLogger(store: store));
    final tile = find.byType(CheckboxListTile);
    expect(tester.widget<CheckboxListTile>(tile).value, isFalse);
    expect(find.textContaining('没有可导出的内容'), findsOneWidget);
    await tester.tapAndSettle(tile);
    final export = find.widgetWithText(FilledButton, '导出');
    final clear = find.widgetWithText(TextButton, '清理所选');
    expect(tester.widget<FilledButton>(export).onPressed, isNull);
    expect(tester.widget<TextButton>(clear).onPressed, isNotNull);
  });

  for (final path in ['Download/TrafArch/log (1).json', 'Download/']) {
    testWidgets('日志导出关闭后显示系统返回的位置，重新打开后取消不重复提示 $path', (tester) async {
      final logger = _finishedLog();
      final exporter = _Exporter()..path = path;
      await _mountManager(tester, logger, exporter: exporter);
      await tester.tap(find.widgetWithText(FilledButton, '导出'));
      await tester.pump();
      for (
        var i = 0;
        i < 30 && find.byType(AlertDialog).evaluate().isNotEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(AlertDialog), findsNothing);
      final message = find.text('已导出到下载目录：$path');
      expect(message, findsOneWidget);
      await tester.pump(const Duration(seconds: 12));
      await tester.pumpAndSettle();
      expect(message, findsNothing);
      await tester.tapAndSettle(find.text('打开日志'));
      await tester.tapAndSettle(find.text('取消'));
      expect(message, findsNothing);
    });
  }

  for (final deleting in [false, true]) {
    testWidgets('日志列表较长时失败提示直接可见，保留选择供重试 deleting=$deleting', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _PartialDelete();
      final logger = AppLogger(store: store)..enabled = true;
      for (var index = 0; index < 20; index++) {
        logger.startSession('session-$index').end(DiagnosticOutcome.success);
      }
      final exporter = _Exporter()..fail = true;
      await _mountManager(tester, logger, exporter: exporter);
      if (deleting) {
        await tester.tapAndSettle(find.text('全选记录'));
        await _removeSelected(tester);
      } else {
        await tester.tapAndSettle(find.widgetWithText(FilledButton, '导出'));
      }
      final error = find.textContaining(deleting ? '部分日志' : '导出失败');
      expect(error, findsOneWidget);
      expect(error.hitTestable(), findsOneWidget);
      expect(find.byType(CheckboxListTile).first.hitTestable(), findsOneWidget);
      tester.view.physicalSize = const Size(720, 360);
      await tester.pumpAndSettle();
      expect(error.hitTestable(), findsOneWidget);
      final rows = tester.widgetList<CheckboxListTile>(
        find.byType(CheckboxListTile),
      );
      expect(
        rows.where((row) => row.value == true),
        hasLength(deleting ? 19 : 1),
      );
      if (deleting) {
        await _removeSelected(tester);
        expect(find.text('暂无日志记录'), findsOneWidget);
      } else {
        exporter.fail = false;
        await tester.tapAndSettle(find.widgetWithText(FilledButton, '导出'));
        expect(find.byType(AlertDialog), findsNothing);
      }
      expect(error, findsNothing);
    });
  }

  testWidgets('日志保存失败留在管理器，不显示成功，重试后才报告本次位置', (tester) async {
    final logger = _finishedLog();
    final exporter = _Exporter()..fail = true;
    await _mountManager(tester, logger, exporter: exporter);
    final export = find.widgetWithText(FilledButton, '导出');
    await tester.tap(export);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('导出失败'), findsOneWidget);
    expect(find.textContaining('已导出到下载目录'), findsNothing);
    expect(export, findsOneWidget);
    exporter
      ..fail = false
      ..path = 'Download/second.json';
    await tester.tap(export);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('已导出到下载目录：Download/second.json'), findsOneWidget);
  });

  testWidgets('日志保存完成只关闭原管理器，保留后来打开的窗口', (tester) async {
    final logger = _finishedLog();
    final pending = Completer<String>();
    final exporter = _Exporter()..pending = pending;
    await _mountManager(tester, logger, exporter: exporter);
    await tester.tapAndSettle(find.widgetWithText(FilledButton, '导出'));
    expect(exporter.content, isNotNull);
    final context = tester.element(find.byType(AlertDialog));
    final next = showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('后来的窗口'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'closed'),
            child: const Text('我知道了'),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    pending.complete('Download/later.json');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(seconds: 12));
    expect(find.text('后来的窗口'), findsOneWidget);
    await tester.tap(find.text('我知道了'));
    await tester.pump();
    for (
      var i = 0;
      i < 30 && find.byType(AlertDialog).evaluate().isNotEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(await next, 'closed');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('已导出到下载目录：Download/later.json'), findsOneWidget);
  });

  testWidgets('日志管理器全选后导出所有读卡会话', (tester) async {
    final logger = AppLogger(store: MemoryLogStore())..enabled = true;
    logger.startSession('first').end(DiagnosticOutcome.success);
    logger.startSession('second').end(DiagnosticOutcome.success);
    final exporter = _Exporter();
    await _mountManager(tester, logger, exporter: exporter, feedback: false);
    await tester.tapAndSettle(find.text('全选记录'));
    expect(find.text('取消全选'), findsOneWidget);
    await tester.tapAndSettle(find.widgetWithText(FilledButton, '导出'));
    expect(
      (jsonDecode(exporter.content!)['sessions'] as List)
          .map((s) => s['sessionId'])
          .toSet(),
      {'first', 'second'},
    );
  });
}

class _Exporter implements LogExporter {
  String? path;
  bool fail = false;
  Completer<String>? pending;
  String? name;
  String? content;
  @override
  Future<String> saveToDownloads(String fileName, String content) async {
    name = fileName;
    this.content = content;
    if (pending != null) return pending!.future;
    if (fail) throw StateError('无可用空间');
    return path ?? 'Download/$fileName';
  }
}

Future<void> _removeSelected(WidgetTester tester) async {
  await tester.tapAndSettle(find.widgetWithText(TextButton, '清理所选'));
  await tester.tapAndSettle(find.widgetWithText(FilledButton, '清理'));
}

void _expectSelected(WidgetTester tester, Matcher expected) {
  expect(
    tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
    expected,
  );
}

void _expectExportDisabled(WidgetTester tester) {
  expect(
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '导出'))
        .onPressed,
    isNull,
  );
}

AppLogger _finishedLog() {
  final logger = AppLogger(store: MemoryLogStore())..enabled = true;
  logger.startSession('finished').end(DiagnosticOutcome.success);
  return logger;
}

Future<void> _mountManager(
  WidgetTester tester,
  AppLogger logger, {
  _Exporter? exporter,
  bool feedback = true,
  bool open = true,
}) async {
  final app = AppDependencies(
    database: testDatabase(),
    bundle: MissingTestAssets(),
    settingsStore: MemorySettingsStore(),
    logger: logger,
    logExporter: exporter ?? _Exporter(),
  );
  addTearDown(app.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: feedback
          ? GalleryTokens(scheme: ColorScheme.fromSeed(seedColor: Colors.blue))
                .theme()
          : null,
      builder: feedback
          ? (context, child) => GalleryFeedbackHost(
              mainPage: true,
              docked: false,
              child: child!,
            )
          : null,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showDiagnosticExportDialog(context, app),
            child: const Text('打开日志'),
          ),
        ),
      ),
    ),
  );
  if (open) await tester.tapAndSettle(find.text('打开日志'));
}

class _UnreadableLog extends MemoryLogStore {
  _UnreadableLog(this.legacyBlocked);
  final bool legacyBlocked;
  bool blocked = true;
  int listings = 0;
  Completer<void>? retry;
  bool retryStarted = false;

  @override
  Future<List<LogStoreEntry>> entries() {
    listings++;
    return super.entries();
  }

  @override
  Future<String> read(String id) async {
    if (blocked && id == 'blocked') throw StateError('busy');
    if (retry != null) {
      retryStarted = true;
      await retry!.future;
    }
    return super.read(id);
  }

  @override
  Future<String?> readLegacy() async {
    if (blocked && legacyBlocked) throw StateError('busy');
    return super.readLegacy();
  }
}

class _SegmentDeleteFailure extends MemoryLogStore {
  _SegmentDeleteFailure(this.listFails);

  final bool listFails;
  bool didRemovePrefix = false;
  bool failRefresh = false;

  @override
  Future<void> delete(String id) async {
    if (didRemovePrefix) return super.delete(id);
    didRemovePrefix = true;
    final original = sessions[id]!;
    sessions[id] = original.substring(original.indexOf('\n') + 1);
    failRefresh = listFails;
    throw StateError('second segment is busy');
  }

  @override
  Future<List<LogStoreEntry>> entries() async {
    if (failRefresh) {
      failRefresh = false;
      throw StateError('listing failed');
    }
    return super.entries();
  }
}

class _PartialDelete extends MemoryLogStore {
  int calls = 0;

  @override
  Future<void> delete(String id) async {
    if (++calls == 2) throw StateError('temporary error');
    await super.delete(id);
  }
}

class _RefreshFailure extends MemoryLogStore {
  bool fail = false;

  @override
  Future<void> delete(String id) async {
    await super.delete(id);
    fail = true;
  }

  @override
  Future<List<LogStoreEntry>> entries() async {
    if (fail) {
      fail = false;
      throw StateError('list failed after deletion');
    }
    return super.entries();
  }
}

class _DelayedEntries extends MemoryLogStore {
  final gate = Completer<void>();

  @override
  Future<List<LogStoreEntry>> entries() async {
    await gate.future;
    return super.entries();
  }
}
