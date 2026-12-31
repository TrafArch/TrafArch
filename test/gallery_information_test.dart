import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_info.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/platform/browser/feedback_browser.dart';
import 'package:transit_card_analyzer/shared/app_support.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_view.dart';
import 'support/gallery_fixture.dart';
import 'support/platform_channels.dart';

void main() {
  late GalleryController c;
  setUp(() {
    c = sampleGalleryController();
  });
  tearDown(() => c.dispose());

  testWidgets(
    'settings inlines about, drops sample management and keeps information pages',
    (tester) async {
      tester.useGallerySize(const Size(412, 892), dimensionsOnly: true);
      c.navigate(GalleryPage.settings);
      await tester.mountAndSettle(GalleryApp(controller: c));
      final version = find.text(
        '版本 ${AppInfo.version} (${AppInfo.displayBuildNumber})',
      );
      await tester.scrollGalleryTo(version, 450);
      // About is inline: showing the version never opens a secondary page.
      expect(c.page, GalleryPage.settings);
      expect(find.text(AppInfo.appName), findsWidgets);
      expect(find.text('样例管理'), findsNothing);
      expect(find.text('内置场景'), findsNothing);
      expect(find.text('恢复初始样例'), findsNothing);
      await Scrollable.ensureVisible(tester.element(version), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.text('致谢'));
      expect(c.page, GalleryPage.acknowledgements);
      expect(find.text('读卡识途数据源'), findsOneWidget);
      await tester.tapAndSettle(find.byTooltip('返回'));
      expect(c.page, GalleryPage.settings);
      LicenseRegistry.addLicense(
        () => Stream.value(
          const LicenseEntryWithLineBreaks([
            'information-test-package',
          ], 'Sample license terms'),
        ),
      );
      addTearDown(LicenseRegistry.reset);
      await tester.scrollGalleryTo(find.text('开放源代码许可'), 200);
      await tester.tapAndSettle(find.text('开放源代码许可'));
      expect(c.page, GalleryPage.licenses);
      await tester.tapAndSettle(find.text('information-test-package'));
      expect(c.overlay, GalleryOverlay.licenseDetail);
      expect(find.text('Sample license terms'), findsOneWidget);
      await tester.tapAndSettle(find.byTooltip('关闭'));
      expect(c.overlay, isNull);
      await tester.tapAndSettle(find.byTooltip('返回'));
      expect(c.page, GalleryPage.settings);
      await tester.scrollGalleryTo(find.text('问题反馈'), 200);
      await tester.tapAndSettle(find.text('问题反馈'));
      expect(c.page, GalleryPage.feedback);
      expect(c.overlay, isNull);
      await tester.tapAndSettle(find.byTooltip('返回'));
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
        final copied = interceptClipboard(tester);
        c.navigate(GalleryPage.feedback);
        await tester.mountAndSettle(
          GalleryApp(
            controller: c,
            openWebLink: (url) async => opened.add(url.toString()),
            openEmail: (email) async {
              opened.add(email);
              return true;
            },
          ),
        );
        expect(opened, isEmpty);
        expect(find.byTooltip('复制群号'), findsNothing);
        expect(find.byTooltip('复制邮箱'), findsNothing);
        expect(find.text('复制问卷链接'), findsNothing);
        await tester.tapAndSettle(find.text('QQ 群'));
        await tester.tapAndSettle(find.text('邮箱'));
        await tester.tapAndSettle(find.text('填写反馈问卷'));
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
      await tester.mountAndSettle(GalleryApp(controller: c));
      await tester.tapAndPump(find.text('QQ 群'));
      expect(launched, ['mqqapi']);
      await tester.tapAndSettle(find.byTooltip('返回'));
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
    await tester.mountAndSettle(
      GalleryApp(
        controller: c,
        openWebLink: (_) async {
          attempts++;
          if (attempts == 1) throw StateError('no browser');
        },
      ),
    );
    await tester.tapAndSettle(find.text('填写反馈问卷'));
    await tester.scrollGalleryTo(find.textContaining('无法打开页面'), 150);
    expect(find.textContaining('无法打开页面'), findsOneWidget);
    expect(find.text('复制问卷链接'), findsNothing);
    await tester.tapAndSettle(find.text('填写反馈问卷'));
    expect(attempts, 2);
    expect(find.textContaining('无法打开页面'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('both legal documents open web links without copy buttons', (
    tester,
  ) async {
    final opened = <String>[];
    tester.useGallerySize(const Size(412, 892), dimensionsOnly: true);
    c.navigate(GalleryPage.settings);
    await tester.mountAndSettle(
      GalleryApp(
        controller: c,
        // 与 1.x 主界面一致：隐私政策经浏览器层 Custom Tab 打开，
        // 无提供方时回退默认浏览器（Native 层策略，由 feedback_browser 覆盖）。
        openWebLink: (url) async => opened.add(url.toString()),
      ),
    );
    for (final label in ['隐私政策', AppSupport.eulaLabel]) {
      final entry = find.text(label);
      await tester.scrollGalleryTo(entry, 150);
      await Scrollable.ensureVisible(tester.element(entry), alignment: .5);
      await tester.pumpAndSettle();
      expect(find.byTooltip('复制$label链接'), findsNothing);
      await tester.tapAndSettle(entry);
    }
    expect(opened, [AppSupport.privacy, AppSupport.eula]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final contributors in [true, false]) {
    testWidgets('设置弹层链接打开和复制都失败时可见提示并允许重试 contributors=$contributors', (
      tester,
    ) async {
      tester.useGallerySize(const Size(412, 892), dimensionsOnly: true);
      const browser = MethodChannel('transit_card_analyzer/browser');
      final messenger = tester.binding.defaultBinaryMessenger;
      final opened = <String>[];
      messenger.setMockMethodCallHandler(browser, (call) async {
        opened.add((call.arguments as Map)['url'] as String);
        return opened.length == 1 ? null : 'default_browser';
      });
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          throw PlatformException(code: 'denied', message: 'private error');
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(browser, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
      c.navigate(GalleryPage.settings);
      await tester.mountAndSettle(
        GalleryApp(
          controller: c,
          openWebLink: const MethodChannelFeedbackBrowser().open,
        ),
      );
      if (contributors) {
        c.showOverlay(GalleryOverlay.contributors);
      } else {
        c.showLicense(
          const LicenseEntryWithLineBreaks([
            'test-package',
          ], 'Permission is hereby granted, free of charge'),
        );
      }
      await tester.pumpAndSettle();
      final link = find.text(contributors ? '主页' : '许可证原文链接').first;
      await tester.tapAndPump(link, advanceMs: 400);
      expect(opened, hasLength(1));
      expect(find.text('无法打开页面，也未能复制链接，请重试。').hitTestable(), findsOneWidget);
      expect(find.textContaining('private error'), findsNothing);
      expect(find.textContaining('已复制'), findsNothing);
      await tester.tapAndSettle(link);
      expect(opened, [opened.first, opened.first]);
      expect(c.overlay, isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('贡献者窗口已关闭时忽略迟到的链接失败', (tester) async {
    final pending = Completer<void>();
    c.navigate(GalleryPage.settings);
    await tester.mountAndSettle(
      GalleryApp(controller: c, openWebLink: (_) => pending.future),
    );
    c.showOverlay(GalleryOverlay.contributors);
    await tester.pumpAndSettle();
    await tester.tapAndPump(find.text('主页').first);
    await tester.tapAndPump(find.byTooltip('关闭'));
    pending.completeError(StateError('late failure'));
    await tester.pumpFromStart(400);
    expect(c.overlay, isNull);
    expect(find.textContaining('无法打开页面'), findsNothing);
    expect(tester.takeException(), isNull);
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
    await tester.mountAndSettle(GalleryApp(controller: c));
    final button = find.byTooltip('复制社区项目地址');
    await tester.ensureVisible(button);
    await tester.tapAndPump(button, advanceMs: 400);
    expect(tester.takeException(), isNull);
    expect(copied, isEmpty);
    expect(find.textContaining('复制失败'), findsOneWidget);
    expect(find.textContaining('已复制到剪贴板'), findsNothing);
    await tester.tapAndSettle(button);
    expect(copied, [AppSupport.community]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('acknowledgements keep their copy buttons', (tester) async {
    final copied = interceptClipboard(tester);
    c.navigate(GalleryPage.acknowledgements);
    await tester.mountAndSettle(GalleryApp(controller: c));
    expect(find.byTooltip('复制项目地址'), findsOneWidget);
    expect(find.byTooltip('复制社区项目地址'), findsOneWidget);
    await tester.tapAndSettle(find.byTooltip('复制项目地址'));
    expect(copied, [AppSupport.tripReader]);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
