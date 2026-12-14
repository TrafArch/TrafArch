import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_transfer_dialogs.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';

import 'support/gallery_capture.dart';

final _panel = find.byType(ArchiveExportDialogContent);
final _surface = find
    .ancestor(
      of: _panel,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Material && widget.shape is RoundedRectangleBorder,
      ),
    )
    .first;
final _save = find.widgetWithText(FilledButton, '选择保存位置');
final _backupMode = find.text('完整备份');
final _fieldsMode = find.text('选择字段');
final _viewport = find.descendant(
  of: _panel,
  matching: find.byType(Scrollable),
);

Rect _expectCentered(WidgetTester tester) {
  // Read the window, not the MediaQuery already inset by the dialog route.
  final window = MediaQueryData.fromView(tester.view);
  final available = (window.padding + window.viewInsets).deflateRect(
    Offset.zero & window.size,
  );
  final panel = tester.getRect(_surface);
  expect(panel.center.dy, closeTo(available.center.dy, 1));
  expect(panel.top, greaterThanOrEqualTo(available.top));
  expect(panel.bottom, lessThanOrEqualTo(available.bottom));
  expect(tester.getRect(_panel), panel);
  return panel;
}

Future<void> _openExport(
  WidgetTester tester, {
  Size size = const Size(400, 700),
  String? cardName,
  GlobalKey? boundary,
  bool reducedMotion = false,
  TextScaler textScaler = TextScaler.noScaling,
  ValueChanged<ArchiveExportOptions?>? onResult,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final app = MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(disableAnimations: reducedMotion, textScaler: textScaler),
      child: child!,
    ),
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            final result = await showArchiveExportDialog(
              context,
              cardName: cardName,
            );
            onResult?.call(result);
          },
          child: const Text('打开导出'),
        ),
      ),
    ),
  );
  await tester.pumpWidget(
    boundary == null ? app : RepaintBoundary(key: boundary, child: app),
  );
  await tester.tap(find.text('打开导出'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('导出模式居中缩放，字段与滚动位置恢复', (tester) async {
    ArchiveExportOptions? result;
    await _openExport(tester, onResult: (value) => result = value);
    await tester.tap(find.text('清空选择'));
    await tester.pumpAndSettle();
    final terminal = find.widgetWithText(CheckboxListTile, '终端编码');
    await tester.ensureVisible(terminal);
    await tester.tap(terminal);
    await tester.pumpAndSettle();

    final position = tester.state<ScrollableState>(_viewport).position;
    final selectedOffset = position.pixels;
    final selectedRect = _expectCentered(tester);
    expect(selectedOffset, greaterThan(0));

    await tester.tap(_backupMode);
    await tester.pump();
    expect(_expectCentered(tester).height, closeTo(selectedRect.height, 1));
    expect(terminal.hitTestable(), findsNothing);
    await tester.pump(GalleryMotion.popupResize * .5);
    final midpoint = _expectCentered(tester);
    expect(midpoint.height, lessThan(selectedRect.height));
    await tester.pumpAndSettle();
    expect(_expectCentered(tester).height, lessThan(midpoint.height));
    expect(_save.hitTestable(), findsOneWidget);
    expect(terminal, findsNothing);
    expect(tester.state<ScrollableState>(_viewport).position.pixels, 0);

    await tester.tap(_fieldsMode);
    await tester.pumpAndSettle();
    expect(_expectCentered(tester), selectedRect);
    expect(
      tester.state<ScrollableState>(_viewport).position.pixels,
      closeTo(selectedOffset, 1),
    );
    expect(tester.widget<CheckboxListTile>(terminal).value, isTrue);
    expect(terminal.hitTestable(), findsOneWidget);
    await tester.tap(_save);
    await tester.pumpAndSettle();
    expect(result?.mode, ArchiveExportMode.selectedRecords);
    expect(result?.fields, {ArchiveExportField.terminal});
  });

  for (final cardName in [null, '通勤卡']) {
    final scope = cardName == null ? 'all' : 'single';
    testWidgets('$scope 导出双向切换在同一路由内居中缩放 280ms', (tester) async {
      const output = String.fromEnvironment('ARCHIVE_EXPORT_CAPTURE_DIR');
      final boundary = output.isEmpty ? null : GlobalKey();
      if (boundary != null) {
        await prepareGalleryCapture(tester, outputDirectory: output);
      }
      tester.view.viewPadding = const FakeViewPadding(top: 40, bottom: 20);
      tester.view.padding = const FakeViewPadding(top: 40, bottom: 20);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetPadding);
      await _openExport(
        tester,
        size: const Size(412, 892),
        cardName: cardName,
        boundary: boundary,
      );
      final route = ModalRoute.of(tester.element(_panel));
      expect(route, isNotNull);
      expect(find.text('导出：${cardName ?? '全部已保存卡片'}'), findsOneWidget);
      final resize = find
          .ancestor(of: _viewport.first, matching: find.byType(AnimatedSize))
          .first;
      const half = Duration(milliseconds: 140);
      expect(tester.widget<AnimatedSize>(resize).duration, half * 2);

      Future<double> sample(String name) async {
        expect(ModalRoute.of(tester.element(_panel)), same(route));
        final panel = _expectCentered(tester);
        final child = tester.widget<AnimatedSize>(resize).child!;
        expect(
          tester.getCenter(find.byWidget(child)).dy,
          closeTo(tester.getCenter(resize).dy, 1),
        );
        if (boundary != null) {
          debugPrint(
            '$scope-$name: center=${panel.center.dy}, height=${panel.height}',
          );
          await captureGalleryFrame(
            tester,
            boundary: boundary,
            name: '$scope-$name',
            outputDirectory: output,
          );
        }
        return panel.height;
      }

      final fields = await sample('01-fields');
      await tester.tap(_backupMode);
      await tester.pump();
      expect(_expectCentered(tester).height, closeTo(fields, 1));
      await tester.pump(half);
      final shrinking = await sample('02-shrink-140ms');
      await tester.pump(half);
      final backup = await sample('03-backup-280ms');
      expect(shrinking, inExclusiveRange(backup, fields));
      await tester.pumpAndSettle();
      expect(_expectCentered(tester).height, closeTo(backup, 1));
      await tester.tap(_fieldsMode);
      await tester.pump();
      expect(_expectCentered(tester).height, closeTo(backup, 1));
      await tester.pump(half);
      expect(await sample('04-expand-140ms'), inExclusiveRange(backup, fields));
      await tester.pump(half);
      expect(await sample('05-return-280ms'), closeTo(fields, 1));
      await tester.pumpAndSettle();
      expect(_expectCentered(tester).height, closeTo(fields, 1));
    });
  }

  testWidgets('快速反向切换时保留同一弹窗，字段操作不重播入场', (tester) async {
    await _openExport(tester);
    final state = tester.state(_panel);
    final panelHeight = tester.getSize(_panel).height;
    final caption = find.text('导出卡片 JSON');
    final titlePosition = tester.getTopLeft(caption);
    await tester.tap(find.text('全选'));
    await tester.pump();
    expect(tester.getTopLeft(caption), titlePosition);
    expect(tester.getSize(_panel).height, panelHeight);
    expect(
      find.text('已选 ${ArchiveExportField.values.length} 项'),
      findsOneWidget,
    );

    for (final mode in [_backupMode, _fieldsMode, _backupMode, _fieldsMode]) {
      final before = _expectCentered(tester);
      await tester.tap(mode);
      await tester.pump();
      expect(_expectCentered(tester).height, closeTo(before.height, 1));
      await tester.pump(const Duration(milliseconds: 40));
      final height = _expectCentered(tester).height;
      expect(
        height,
        mode == _backupMode
            ? lessThan(before.height)
            : greaterThan(before.height),
      );
      expect(tester.state(_panel), same(state));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpAndSettle();
    expect(tester.getSize(_panel).height, panelHeight);
    expect(
      find.byType(CheckboxListTile),
      findsNWidgets(ArchiveExportField.values.length),
    );
  });

  testWidgets('减少动态效果即时切换模式并保留字段', (tester) async {
    await _openExport(tester, reducedMotion: true);
    final selected = _expectCentered(tester);
    await tester.tap(find.text('清空选择'));
    await tester.pump();
    await tester.tap(_backupMode);
    await tester.pump();
    final backup = _expectCentered(tester);
    expect(backup.height, lessThan(selected.height));
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(tester.widget<FilledButton>(_save).onPressed, isNotNull);

    await tester.tap(_fieldsMode);
    await tester.pump();
    expect(_expectCentered(tester), selected);
    expect(tester.widget<FilledButton>(_save).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('向下拖动已滚动的字段列表时不关闭导出弹窗', (tester) async {
    await _openExport(tester);
    final position = tester.state<ScrollableState>(_viewport).position;
    final panel = tester.getRect(_panel);
    position.jumpTo(240);
    await tester.pumpAndSettle();

    final viewportCenter = tester.getCenter(_viewport);
    final drag = await tester.startGesture(viewportCenter);
    await drag.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 50));
    await drag.moveBy(const Offset(0, 120));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.getRect(_panel), panel);
    expect(position.pixels, lessThan(240));
    await drag.up();
    await tester.pumpAndSettle();
    expect(_panel, findsOneWidget);
  });

  testWidgets('拖动导出标题时弹窗表面跟手，取消后回到原位', (tester) async {
    await _openExport(tester);
    final title = find.text('导出卡片 JSON');
    final surface = _surface;
    final surfaceTop = tester.getTopLeft(surface).dy;
    final titleTop = tester.getTopLeft(title).dy;
    final drag = await tester.startGesture(tester.getCenter(title));
    await drag.moveBy(const Offset(0, 35));
    await tester.pump(const Duration(milliseconds: 100));
    await drag.moveBy(const Offset(0, 25));
    await tester.pump();

    final surfaceShift = tester.getTopLeft(surface).dy - surfaceTop;
    expect(surfaceShift, greaterThan(20));
    expect(tester.getTopLeft(title).dy - titleTop, closeTo(surfaceShift, 1));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(surface).dy, closeTo(surfaceTop, 1));
  });

  testWidgets('大字号与键盘同时出现时，导出内容和操作位于安全区内', (tester) async {
    tester.view.viewPadding = const FakeViewPadding(top: 30, bottom: 24);
    tester.view.padding = const FakeViewPadding(top: 30, bottom: 24);
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewInsets);
    await _openExport(
      tester,
      size: const Size(360, 600),
      textScaler: TextScaler.linear(2),
    );
    expect(_expectCentered(tester).bottom, lessThanOrEqualTo(576));
    tester.view.viewInsets = const FakeViewPadding(bottom: 390);
    tester.view.padding = const FakeViewPadding(top: 30);
    await tester.pump();
    expect(_expectCentered(tester).top, greaterThanOrEqualTo(30));
    expect(tester.getRect(_panel).bottom, lessThanOrEqualTo(210));
    await tester.ensureVisible(_backupMode);
    await tester.tap(_backupMode);
    await tester.pump();
    _expectCentered(tester);
    await tester.pump(GalleryMotion.popupResize * .5);
    _expectCentered(tester);
    await tester.pumpAndSettle();
    _expectCentered(tester);
    await tester.ensureVisible(_save);
    expect(_save.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final size in const [
    Size(360, 400),
    Size(320, 480),
    Size(280, 400),
    Size(240, 320),
    Size(600, 320),
  ]) {
    testWidgets('导出弹窗在 $size 可滚动选择末项并保留缩窗状态', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      ArchiveExportOptions? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showArchiveExportDialog(context);
                },
                child: const Text('打开导出'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开导出'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('清空选择'));
      await tester.tap(find.text('清空选择'));
      await tester.pumpAndSettle();
      final lastField = find.widgetWithText(CheckboxListTile, '终端编码');
      await tester.ensureVisible(lastField);
      await tester.pumpAndSettle();
      await tester.tap(lastField);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(lastField).value, isTrue);
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final save = find.widgetWithText(FilledButton, '选择保存位置');
      expect(save.hitTestable(), findsOneWidget);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(result?.fields, {ArchiveExportField.terminal});

      await tester.tap(find.text('打开导出'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('完整备份'));
      _expectCentered(tester);
      await tester.tap(find.text('完整备份'));
      await tester.pump();
      _expectCentered(tester);
      await tester.pump(GalleryMotion.popupResize * .5);
      _expectCentered(tester);
      await tester.pumpAndSettle();
      _expectCentered(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(result?.mode, ArchiveExportMode.fullBackup);
    });
  }

  testWidgets('字段导出至少选择一项，取消选择后不能导出', (tester) async {
    ArchiveExportOptions? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showArchiveExportDialog(context);
              },
              child: const Text('打开导出'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导出'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空选择'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '选择保存位置'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.widgetWithText(CheckboxListTile, '卡片名称'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择保存位置'));
    await tester.pumpAndSettle();
    expect(result?.mode, ArchiveExportMode.selectedRecords);
    expect(result?.fields, {ArchiveExportField.cardName});
  });

  testWidgets('完整备份无需逐字段选择，单卡范围明确显示', (tester) async {
    ArchiveExportOptions? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showArchiveExportDialog(
                  context,
                  cardName: '通勤卡',
                );
              },
              child: const Text('打开导出'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导出'));
    await tester.pumpAndSettle();
    expect(find.text('导出：通勤卡'), findsOneWidget);
    await tester.tap(find.text('清空选择'));
    await tester.tap(find.text('完整备份'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.tap(find.text('选择保存位置'));
    await tester.pumpAndSettle();
    expect(result?.mode, ArchiveExportMode.fullBackup);
  });

  testWidgets('取消导出不产生配置且小屏幕不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var returned = false;
    ArchiveExportOptions? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showArchiveExportDialog(context);
                returned = true;
              },
              child: const Text('打开导出'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开导出'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(returned, isTrue);
    expect(result, isNull);
  });
}
