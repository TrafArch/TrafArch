import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_info.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/shared/app_support.dart';

import 'support/gallery_scroll.dart';

void main() {
  late GalleryController c;
  setUp(() {
    c = GalleryController(
      GalleryData(
        jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
            as GalleryRecord,
      ),
    );
  });
  tearDown(() => c.dispose());

  testWidgets(
    'settings inlines about, drops sample management and keeps information pages',
    (tester) async {
      tester.view.physicalSize = const Size(412, 892);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      c.navigate(GalleryPage.settings);
      await tester.pumpWidget(GalleryApp(controller: c));
      await tester.pumpAndSettle();
      final version = find.text(
        '版本 ${AppInfo.version} (${AppInfo.displayBuildNumber})',
      );
      await tester.scrollUntilVisible(
        version,
        450,
        scrollable: galleryVerticalScroll(),
      );
      // About is inline: showing the version never opens a secondary page.
      expect(c.page, GalleryPage.settings);
      expect(find.text(AppInfo.appName), findsWidgets);
      expect(find.text('样例管理'), findsNothing);
      expect(find.text('内置场景'), findsNothing);
      expect(find.text('恢复初始样例'), findsNothing);
      await Scrollable.ensureVisible(
        tester.element(version),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('致谢'));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.acknowledgements);
      expect(find.text('读卡识途数据源'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.settings);
      LicenseRegistry.addLicense(
        () => Stream.value(
          const LicenseEntryWithLineBreaks([
            'information-test-package',
          ], 'Sample license terms'),
        ),
      );
      addTearDown(LicenseRegistry.reset);
      await tester.scrollUntilVisible(
        find.text('开放源代码许可'),
        200,
        scrollable: galleryVerticalScroll(),
      );
      await tester.tap(find.text('开放源代码许可'));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.licenses);
      await tester.tap(find.text('information-test-package'));
      await tester.pumpAndSettle();
      expect(c.overlay, GalleryOverlay.licenseDetail);
      expect(find.text('Sample license terms'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(c.overlay, isNull);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.settings);
      await tester.scrollUntilVisible(
        find.text('问题反馈'),
        200,
        scrollable: galleryVerticalScroll(),
      );
      await tester.tap(find.text('问题反馈'));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.feedback);
      expect(c.overlay, isNull);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.settings);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final qqInstalled in [true, false]) {
    testWidgets(
      'feedback opens selected contact without copy buttons, QQ installed=$qqInstalled',
      (tester) async {
        final opened = <String>[];
        final copied = <String>[];
        final launched = <Uri>[];
        const launcherChannel = MethodChannel(
          'plugins.flutter.io/url_launcher',
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          launcherChannel,
          (call) async {
            final url = Uri.parse((call.arguments as Map)['url'] as String);
            launched.add(url);
            return url.scheme == 'https' || qqInstalled;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            launcherChannel,
            null,
          ),
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied.add((call.arguments as Map)['text'] as String);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        c.navigate(GalleryPage.feedback);
        await tester.pumpWidget(
          GalleryApp(
            controller: c,
            openWebLink: (url) async => opened.add(url.toString()),
            openEmail: (email) async {
              opened.add(email);
              return true;
            },
          ),
        );
        await tester.pumpAndSettle();
        expect(opened, isEmpty);
        expect(find.byTooltip('复制群号'), findsNothing);
        expect(find.byTooltip('复制邮箱'), findsNothing);
        expect(find.text('复制问卷链接'), findsNothing);
        await tester.tap(find.text('QQ 群'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('邮箱'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('填写反馈问卷'));
        await tester.pumpAndSettle();
        expect(launched, hasLength(qqInstalled ? 1 : 2));
        if (!qqInstalled) expect(launched.last.toString(), AppSupport.qqJoin);
        expect(launched.first.scheme, 'mqqapi');
        expect(launched.first.queryParameters['uin'], AppSupport.qqGroup);
        expect(opened, [AppSupport.email, AppSupport.survey]);
        expect(copied, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final throws in [false, true]) {
    testWidgets('离开反馈页后 QQ 唤起失败不再打开邀请页 throws=$throws', (tester) async {
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = tester.binding.defaultBinaryMessenger;
      final pending = Completer<void>();
      final launched = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final url = Uri.parse((call.arguments as Map)['url'] as String);
        launched.add(url.scheme);
        if (url.scheme == 'https') return true;
        await pending.future;
        if (throws) throw PlatformException(code: 'unavailable');
        return false;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      c.navigate(GalleryPage.settings);
      c.navigate(GalleryPage.feedback);
      await tester.pumpWidget(GalleryApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.text('QQ 群'));
      await tester.pump();
      expect(launched, ['mqqapi']);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(c.page, GalleryPage.settings);
      pending.complete();
      await tester.pumpAndSettle();
      expect(launched, ['mqqapi']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('failed support links show a recoverable error and allow retry', (
    tester,
  ) async {
    var attempts = 0;
    c.navigate(GalleryPage.feedback);
    await tester.pumpWidget(
      GalleryApp(
        controller: c,
        openWebLink: (_) async {
          attempts++;
          if (attempts == 1) throw StateError('no browser');
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('填写反馈问卷'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('无法打开页面'),
      150,
      scrollable: galleryVerticalScroll(),
    );
    expect(find.textContaining('无法打开页面'), findsOneWidget);
    expect(find.text('复制问卷链接'), findsNothing);
    await tester.tap(find.text('填写反馈问卷'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.textContaining('无法打开页面'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('both legal documents open web links without copy buttons', (
    tester,
  ) async {
    final opened = <String>[];
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    c.navigate(GalleryPage.settings);
    await tester.pumpWidget(
      GalleryApp(
        controller: c,
        // 与 1.x 主界面一致：隐私政策经浏览器层 Custom Tab 打开，
        // 无提供方时回退默认浏览器（Native 层策略，由 feedback_browser 覆盖）。
        openWebLink: (url) async => opened.add(url.toString()),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in ['隐私政策', AppSupport.eulaLabel]) {
      final entry = find.text(label);
      await tester.scrollUntilVisible(
        entry,
        150,
        scrollable: galleryVerticalScroll(),
      );
      await Scrollable.ensureVisible(tester.element(entry), alignment: .5);
      await tester.pumpAndSettle();
      expect(find.byTooltip('复制$label链接'), findsNothing);
      await tester.tap(entry);
      await tester.pumpAndSettle();
    }
    expect(opened, [AppSupport.privacy, AppSupport.eula]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('致谢页剪贴板写入失败有提示且可原地重试', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final copied = <String>[];
    var attempts = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (++attempts == 1) throw PlatformException(code: 'unavailable');
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    c.navigate(GalleryPage.acknowledgements);
    await tester.pumpWidget(GalleryApp(controller: c));
    await tester.pumpAndSettle();
    final button = find.byTooltip('复制社区项目地址');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(copied, isEmpty);
    expect(find.textContaining('复制失败'), findsOneWidget);
    expect(find.textContaining('已复制到剪贴板'), findsNothing);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(copied, [AppSupport.community]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('acknowledgements keep their copy buttons', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    c.navigate(GalleryPage.acknowledgements);
    await tester.pumpWidget(GalleryApp(controller: c));
    await tester.pumpAndSettle();
    expect(find.byTooltip('复制项目地址'), findsOneWidget);
    expect(find.byTooltip('复制社区项目地址'), findsOneWidget);
    await tester.tap(find.byTooltip('复制项目地址'));
    await tester.pumpAndSettle();
    expect(copied, [AppSupport.tripReader]);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
