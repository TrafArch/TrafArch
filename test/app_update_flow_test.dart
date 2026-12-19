import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/updates/apk_download.dart';
import 'package:transit_card_analyzer/features/updates/cnb_release.dart';
import 'package:transit_card_analyzer/features/updates/cnb_transport.dart';
import 'package:transit_card_analyzer/features/updates/update_controller.dart';
import 'package:transit_card_analyzer/features/updates/update_dialog.dart';
import 'package:transit_card_analyzer/features/updates/update_prompt.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/platform/updates/android_update_platform.dart';

class _Transfer implements ApkDownload {
  final done = Completer<void>();
  late ApkTarget selected;
  @override
  Future<void> start(ApkTarget target, String path, ValueChanged<int> onBytes) {
    selected = target;
    onBytes(target.bytes ~/ 2);
    return done.future;
  }

  @override
  void cancel() {
    if (!done.isCompleted) done.completeError(const UpdateFailure('已取消下载'));
  }
}

void main() {
  Finder inDialog(Finder finder) =>
      find.descendant(of: find.byType(UpdateDialog), matching: finder);
  TestWidgetsFlutterBinding.ensureInitialized();
  final sample = File('test/fixtures/cnb/latest-2338.json').readAsBytesSync();
  const channel = MethodChannel('transit_card_analyzer/updates');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late UpdateController controller;
  late UpdateService service;
  late _Transfer transfer;
  late int installed, sdk, requests;
  late List<String> abis, calls;
  late bool allowed, approved, cached, trusted;
  late String state;
  late Uint8List body;
  late Completer<void> verified;
  late Completer<void> fetch;
  Completer<void>? writing;
  bool settingsUnavailable = false;
  setUp(() {
    writing = null;
    settingsUnavailable = false;
    installed = 2337;
    body = sample;
    sdk = 37;
    state = 'idle';
    requests = 0;
    abis = ['arm64-v8a', 'armeabi-v7a'];
    allowed = false;
    approved = true;
    cached = false;
    trusted = true;
    calls = [];
    transfer = _Transfer();
    fetch = Completer<void>()..complete();
    verified = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'claimColdStart':
          return true;
        case 'device':
          return {
            'build': installed,
            'version': '2.0.0-beta.5',
            'sdk': sdk,
            'trusted': trusted,
            'abis': abis,
          };
        case 'cached':
          return cached;
        case 'prepare':
          return 'private/path.apk';
        case 'inspect':
          await verified.future;
          return true;
        case 'discard':
          cached = false;
          return null;
        case 'cancelDownload':
          return null;
        case 'canInstall':
          return allowed;
        case 'openSettings':
          if (settingsUnavailable) throw PlatformException(code: 'settings');
          return null;
        case 'stageInstall':
          if (writing != null) await writing!.future;
          return 40;
        case 'cancelInstall':
          expect(call.arguments, 40);
          return null;
        case 'submit':
          expect(call.arguments, 40);
          state = 'confirm';
          return 40;
        case 'confirm':
          state = 'waiting';
          return null;
        case 'abandon':
          state = 'idle';
          return null;
        case 'status':
          return {
            'state': state,
            'build': 2338,
            'sessionId': 40,
            'canAbandon': state == 'lost',
          };
        default:
          fail('unexpected ${call.method}');
      }
    });
    service = UpdateService(
      currentBuild: 1,
      manifestUrl: CnbRelease.latest,
      fetch: (uri, limit) async {
        requests++;
        if (!fetch.isCompleted) await fetch.future;
        return body;
      },
    );
    controller = UpdateController(
      service: service,
      platform: AndroidUpdatePlatform(),
      createDownload: () => transfer,
      beforeInstall: () async {
        if (!approved) throw const UpdateFailure('请先处理未保存的读卡结果');
      },
    );
  });
  tearDown(() {
    controller.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Widget app({ValueNotifier<bool>? idle, UpdatePresenter? presenter}) {
    // Create pending work in the widget test's fake asynchronous zone.
    transfer = _Transfer();
    verified = Completer<void>();
    return MaterialApp(
      darkTheme: ThemeData.dark(),
      highContrastDarkTheme: ThemeData.dark(),
      home: UpdatePrompt(
        service: service,
        controller: controller,
        readiness: idle,
        presenter: presenter,
        canPresent: () => idle?.value ?? true,
        child: Scaffold(
          body: UpdateCheckButton(
            service: service,
            controller: controller,
            presenter: presenter,
          ),
        ),
      ),
    );
  }

  testWidgets('首帧和手动共用一次请求，关闭后可以重新检查，回前台不重复', (tester) async {
    fetch = Completer<void>();
    await tester.pumpWidget(app());
    await tester.pump();
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    fetch.complete();
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.text('发现新版本'), findsOneWidget);
    expect(find.textContaining('b85e66b'), findsOneWidget);
    expect(find.textContaining('36.2 MiB'), findsOneWidget);
    expect(calls, isNot(contains('prepare')));
    await tester.tap(find.text('暂不更新'));
    await tester.pumpAndSettle();
    controller.setForeground(false);
    controller.setForeground(true);
    await tester.pumpAndSettle();
    expect(requests, 1);
    installed = 2338;
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(find.text('当前版本已是最新版本'), findsOneWidget);
    expect(find.text('发现新版本'), findsNothing);
  });

  testWidgets('忙碌时延后，恢复后一次弹出；切换通用包并收起、恢复与取消', (tester) async {
    final idle = ValueNotifier(false);
    addTearDown(idle.dispose);
    await tester.pumpWidget(app(idle: idle));
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.text('发现新版本'), findsNothing);
    idle.value = true;
    await tester.pumpAndSettle();
    await tester.tap(find.text('改用通用包'));
    await tester.pumpAndSettle();
    expect(find.textContaining('93.6 MiB'), findsOneWidget);
    await tester.tap(find.text('下载更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(transfer.selected.abi, 'universal');
    expect(inDialog(find.textContaining('50%')), findsOneWidget);
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    expect(transfer.done.isCompleted, isFalse);
    await tester.tap(find.text('查看进度'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消下载'));
    await tester.pumpAndSettle();
    expect(transfer.done.isCompleted, isTrue);
    expect(find.text('下载更新'), findsOneWidget);
    expect(calls, isNot(contains('submit')));
    expect(requests, 1);
  });

  testWidgets('同一弹窗下载、校验、授权，保护未保存数据并等待系统安装回执', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('正在下载更新'), findsOneWidget);
    transfer.done.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.textContaining('正在校验'), findsWidgets);
    expect(calls, isNot(contains('canInstall')));
    verified.complete();
    await tester.pumpAndSettle();
    expect(inDialog(find.text('更新已就绪')), findsOneWidget);
    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去设置'));
    await tester.pumpAndSettle();
    expect(calls.where((m) => m == 'openSettings'), hasLength(1));
    controller.setForeground(false);
    allowed = true;
    approved = false;
    controller.setForeground(true);
    await tester.pumpAndSettle();
    expect(calls, isNot(contains('submit')));
    await tester.tap(inDialog(find.text('继续安装')));
    await tester.pumpAndSettle();
    expect(find.textContaining('未保存'), findsWidgets);
    expect(calls, isNot(contains('submit')));
    approved = true;
    await tester.tap(inDialog(find.text('继续安装')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(calls.where((m) => m == 'submit'), hasLength(1));
    expect(calls.where((m) => m == 'confirm'), hasLength(1));
    expect(requests, 1);
    state = 'aborted';
    await controller.refreshInstall();
    await tester.pumpAndSettle();
    expect(find.textContaining('安装已取消'), findsWidgets);
    expect(calls.where((m) => m == 'prepare'), hasLength(1));
  });

  testWidgets('相同构建号自动检查静默，手动确认最新，网络错误不会报告最新', (tester) async {
    installed = 2338;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('当前版本已是最新版本'), findsNothing);
    expect(find.text('发现新版本'), findsNothing);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('当前版本已是最新版本'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    body = Uint8List.fromList(utf8.encode('<html>bad</html>'));
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('当前版本已是最新版本'), findsNothing);
    expect(find.textContaining('检查更新失败'), findsOneWidget);
  });

  testWidgets('手动检查失败保留重试和固定发布页入口，恢复后清除错误提示', (tester) async {
    body = Uint8List.fromList(utf8.encode('{}'));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('查看发布页'), findsNothing);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('查看发布页'), findsOneWidget);
    installed = 2338;
    body = sample;
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('查看发布页'), findsNothing);
  });

  Uint8List newerRelease() {
    final latest = jsonDecode(utf8.decode(sample).replaceAll('2338', '2339'));
    latest['app']['apks']['arm64-v8a']['sha256'] = 'b' * 64;
    return Uint8List.fromList(utf8.encode(jsonEncode(latest)));
  }

  testWidgets('自动提示还在等被动监听停止时，手动检查仍会显示一次', (tester) async {
    final gate = Completer<void>();
    var attempts = 0;
    await tester.pumpWidget(
      app(
        presenter: (show) async {
          attempts++;
          await gate.future;
          await show();
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(attempts, 1);
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    await tester.pump();
    expect(requests, 2);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsOneWidget);
    expect(find.text('请先完成当前操作，再查看更新'), findsNothing);
  });

  for (final event in ['收起后再次打开', '切后台后再次恢复', '新增未保存记录']) {
    test('系统写入期间$event，撤销尚未提交的会话并保留缓存', () async {
      cached = true;
      allowed = true;
      writing = Completer<void>();
      await controller.check();
      controller.setDialogVisible(true);
      final pending = controller.install();
      await Future<void>.delayed(Duration.zero);
      expect(calls, contains('stageInstall'));
      switch (event) {
        case '收起后再次打开':
          controller.setDialogVisible(false);
          controller.setDialogVisible(true);
        case '切后台后再次恢复':
          controller.setForeground(false);
          controller.setForeground(true);
        default:
          approved = false;
      }
      writing!.complete();
      await pending;
      expect(calls, contains('cancelInstall'));
      expect(calls, isNot(contains('submit')));
      expect(calls, isNot(contains('discard')));
      expect(controller.stage, UpdateStage.ready);
    });
  }

  for (final finish in [true, false]) {
    test('传输期间查到较新发布，${finish ? '保留旧包直到删除' : '主动取消后切换'}', () async {
      await controller.check();
      final pending = controller.startDownload();
      await Future<void>.delayed(Duration.zero);
      body = newerRelease();
      expect(await controller.check(), UpdateCheck.task);
      expect(controller.target!.build, 2338);
      if (finish) {
        transfer.done.complete();
        verified.complete();
        await pending;
        expect(controller.stage, UpdateStage.ready);
        expect(controller.target!.build, 2338);
        expect(controller.message, contains('2339'));
        await controller.discard();
      } else {
        controller.cancelDownload();
        await pending;
      }
      expect(controller.stage, UpdateStage.available);
      expect(controller.target!.build, 2339);
      expect(calls.where((method) => method == 'prepare'), hasLength(1));
    });
  }

  test('只有系统实装版本核对通过才能报告升级完成', () async {
    state = 'success';
    await controller.check();
    expect(controller.stage, UpdateStage.waiting);
    expect(controller.message, isNot('应用已更新'));
    installed = 2338;
    state = 'installed';
    await controller.refreshInstall();
    expect(controller.message, '应用已更新');
    expect(calls, isNot(contains('submit')));
  });

  test('有更新版本时保留已经下载的目标，删除旧包后展示新目标', () async {
    cached = true;
    await controller.check();
    final original = controller.target!;
    body = newerRelease();
    expect(await controller.check(), UpdateCheck.task);
    expect(controller.target, original);
    expect(calls, isNot(contains('discard')));
    await controller.discard();
    expect(controller.stage, UpdateStage.available);
    expect(controller.target?.build, 2339);
    expect(controller.target?.sha256, 'b' * 64);
    expect(calls, isNot(contains('prepare')));
  });

  testWidgets('系统无法打开来源设置，保留官方发布页和重试入口', (tester) async {
    settingsUnavailable = true;
    cached = true;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去设置'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法打开安装来源设置'), findsOneWidget);
    expect(inDialog(find.text('查看发布页')), findsOneWidget);
    expect(find.text('去设置'), findsOneWidget);
    expect(calls, isNot(contains('submit')));
  });

  testWidgets('大字号、深色与长日志下可滚动到下载操作并返回', (tester) async {
    tester.view.physicalSize = const Size(390, 610);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(
          highContrast: true,
          disableAnimations: true,
        );
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final raw = jsonDecode(utf8.decode(sample));
    raw['app']['notes'] = List.generate(
      120,
      (i) => 'beef000 docs: 说明文字第 $i 条',
    ).join('\n');
    body = Uint8List.fromList(utf8.encode(jsonEncode(raw)));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.textContaining('说明文字第 0 条'), findsOneWidget);
    expect(find.textContaining('更多更改'), findsOneWidget);
    await tester.ensureVisible(find.text('下载更新'));
    await tester.pumpAndSettle();
    expect(find.text('下载更新').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('拒绝不兼容 ABI、旧系统及异签名的本机版本', () async {
    abis = ['x86'];
    await expectLater(controller.check(), throwsA(isA<UpdateFailure>()));
    abis = ['armeabi-v7a'];
    sdk = 25;
    await expectLater(controller.check(), throwsA(isA<UpdateFailure>()));
    sdk = 37;
    trusted = false;
    await expectLater(controller.check(), throwsA(isA<UpdateFailure>()));
    expect(calls, isNot(contains('prepare')));
  });

  test('恢复已校验文件，拒绝权限不会自动再次弹设置', () async {
    cached = true;
    await controller.check();
    expect(controller.stage, UpdateStage.ready);
    await controller.install();
    expect(controller.stage, UpdateStage.permission);
    controller.setForeground(false);
    controller.setForeground(true);
    await Future<void>.delayed(Duration.zero);
    expect(calls, isNot(contains('openSettings')));
    expect(calls, isNot(contains('submit')));
    expect(calls, isNot(contains('prepare')));
  });

  test('上次系统确认操作丢失时不重提会话，可以显式取消旧任务', () async {
    state = 'lost';
    await controller.check();
    expect(controller.stage, UpdateStage.lost);
    expect(calls, isNot(contains('submit')));
    await controller.abandon();
    expect(calls, contains('abandon'));
    expect(calls, isNot(contains('submit')));
  });

  test('取消下载只释放本次临时文件，不删除任何已就绪文件', () async {
    await controller.check();
    final pending = controller.startDownload();
    await Future<void>.delayed(Duration.zero);
    controller.cancelDownload();
    await pending;
    expect(calls, contains('cancelDownload'));
    expect(calls, isNot(contains('discard')));
    expect(controller.stage, UpdateStage.available);
  });

  test('校验过程中取消会等待原生复核结束，删除已通过的候选', () async {
    await controller.check();
    final pending = controller.startDownload();
    await Future<void>.delayed(Duration.zero);
    transfer.done.complete();
    await Future<void>.delayed(Duration.zero);
    expect(controller.stage, UpdateStage.verifying);
    controller.cancelDownload();
    verified.complete();
    await pending;
    expect(calls, contains('discard'));
    expect(controller.stage, UpdateStage.available);
    expect(calls, isNot(contains('submit')));
  });

  test('校验失败丢弃文件，无法请求安装', () async {
    await controller.check();
    final download = controller.startDownload();
    await Future<void>.delayed(Duration.zero);
    transfer.done.complete();
    await Future<void>.delayed(Duration.zero);
    verified.completeError(PlatformException(code: 'hash'));
    await download;
    expect(controller.stage, UpdateStage.failed);
    await controller.install();
    expect(calls, isNot(contains('submit')));
    expect(calls, contains('cancelDownload'));
  });
}
