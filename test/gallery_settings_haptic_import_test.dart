import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_fixture.dart';
import 'support/platform_channels.dart';

const _archiveChannel = MethodChannel(
  'transit_card_analyzer/archive_documents',
);

void main() {
  late GalleryController c;
  late GalleryPreferences preferences;

  setUp(() {
    c = sampleGalleryController()..monet = false;
    preferences = GalleryPreferences();
  });

  tearDown(() {
    c.dispose();
    preferences.dispose();
  });

  /// 拦截系统平台通道，收集触感反馈调用。
  Future<void> mount(
    WidgetTester tester, {
    GalleryPage page = GalleryPage.home,
  }) async {
    tester.useGallerySize(const Size(412, 892));
    c.navigate(page);
    await tester.mountAndSettle(
      GalleryApp(controller: c, preferences: preferences),
    );
  }

  Future<void> reveal(WidgetTester tester, String label) async {
    await tester.scrollGalleryTo(find.text(label), 300);
    await tester.pumpAndSettle();
  }

  testWidgets('外观区标题为界面与外观并包含受控的震动开关', (tester) async {
    final haptics = interceptHaptics(tester);
    await mount(tester, page: GalleryPage.settings);

    await reveal(tester, '界面与外观');
    expect(find.text('界面与外观'), findsOneWidget);
    expect(find.text('外观'), findsNothing);
    expect(find.text('外观主题'), findsOneWidget);

    await reveal(tester, '震动');
    expect(
      find.widgetWithText(SwitchListTile, '震动'),
      findsOneWidget,
      reason: '震动开关必须在界面与外观区存在',
    );
    expect(find.text('控制开关点击、底栏切换、选择器、滑到页面末尾与上拉来信的系统触感反馈'), findsOneWidget);
    expect(c.hapticEnabled, isTrue);

    // 点击时仍开启：这一次点击振一次，随后开关关闭。
    await tester.tapAndSettle(find.text('震动'));
    expect(c.hapticEnabled, isFalse);
    expect(haptics, ['HapticFeedbackType.selectionClick']);

    // 从关闭状态重新开启：点击前已关闭，不应振动。
    await tester.tapAndSettle(find.text('震动'));
    expect(c.hapticEnabled, isTrue);
    expect(haptics, hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('底栏切换的震动受震动开关控制', (tester) async {
    final haptics = interceptHaptics(tester);
    await mount(tester);
    expect(c.mainPage, GalleryPage.home);

    c.setHaptic(false);
    await tester.pump();
    await tester.tapAndSettle(find.byValueKey('nav-trips'));
    expect(c.mainPage, GalleryPage.trips);
    expect(haptics, isEmpty, reason: '关闭震动后底栏切换不得振动');

    // 重复点当前页本来就不振，关闭状态同样保持静默。
    await tester.tapAndSettle(find.byValueKey('nav-trips'));
    expect(haptics, isEmpty);

    c.setHaptic(true);
    await tester.pump();
    await tester.tapAndSettle(find.byValueKey('nav-cards'));
    expect(c.mainPage, GalleryPage.cards);
    expect(haptics, ['HapticFeedbackType.selectionClick']);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('选择器切换的震动受震动开关控制', (tester) async {
    final haptics = interceptHaptics(tester);
    await mount(tester, page: GalleryPage.settings);
    await reveal(tester, '外观主题');

    await tester.tapAndSettle(find.text('浅色'));
    expect(c.themeMode, ThemeMode.light);
    expect(haptics, ['HapticFeedbackType.selectionClick']);

    await tester.tapAndSettle(find.text('浅色'));
    expect(haptics, hasLength(1), reason: '点当前选项不得振动');

    c.setHaptic(false);
    await tester.pump();
    await tester.tapAndSettle(find.text('深色'));
    expect(c.themeMode, ThemeMode.dark);
    expect(haptics, hasLength(1), reason: '关闭震动后选择器不得振动');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('卡片详情分段与消费时段选择会触发震动', (tester) async {
    final haptics = interceptHaptics(tester);
    await mount(tester);
    c.openCard(c.current);
    await tester.pumpAndSettle();

    await tester.tapAndSettle(find.text('消费统计'));
    expect(c.detailTab, 1);
    expect(haptics, ['HapticFeedbackType.selectionClick']);

    await tester.tapAndSettle(find.text('本周'));
    expect(haptics, [
      'HapticFeedbackType.selectionClick',
      'HapticFeedbackType.selectionClick',
    ]);

    await tester.tapAndSettle(find.text('本周'));
    expect(haptics, hasLength(2), reason: '点当前时段不得振动');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('样例导入直接预览文件信息，不回显 NFC 帧 JSON', (tester) async {
    final backup = jsonEncode({
      'cards': [
        {
          'name': '上海公共交通卡',
          'number': '1234',
          'rawEvidence': [
            {'kind': 'physical_frame', 'sessionId': 'imported-session'},
          ],
        },
      ],
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _archiveChannel,
      (call) async {
        if (call.method == 'openJson') {
          return {'name': 'backup.json', 'content': backup};
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _archiveChannel,
        null,
      ),
    );
    await mount(tester, page: GalleryPage.settings);
    await reveal(tester, '导入卡片记录');
    await tester.tapAndSettle(find.text('导入卡片记录'));

    expect(find.text('选择导入来源'), findsNothing);
    expect(find.textContaining('读卡识途'), findsNothing);
    expect(c.overlay, GalleryOverlay.importPreview);
    expect(find.text('导入预览'), findsOneWidget);
    expect(find.textContaining('识别到 1 张卡片记录'), findsOneWidget);
    expect(find.textContaining('backup.json'), findsOneWidget);
    expect(find.textContaining('physical_frame'), findsNothing);
    expect(find.textContaining('imported-session'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
