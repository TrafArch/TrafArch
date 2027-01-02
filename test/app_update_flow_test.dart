import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/features/updates/apk_download.dart';
import 'package:transit_card_analyzer/features/updates/cnb_release.dart';
import 'package:transit_card_analyzer/features/updates/cnb_transport.dart';
import 'package:transit_card_analyzer/features/updates/update_controller.dart';
import 'package:transit_card_analyzer/features/updates/update_dialog.dart';
import 'package:transit_card_analyzer/features/updates/update_prompt.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/platform/updates/android_update_platform.dart';

import 'support/gallery_actions.dart';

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
  String? distributionChannel;
  late String state;
  late Uint8List body;
  late Completer<void> verified;
  late Completer<void> fetch;
  Completer<void>? deviceRead;
  Completer<bool>? permissionResponse;
  Completer<void>? writing;
  Completer<String>? installer;
  String? installerError;
  String? confirmationError;
  String? stateAfterSubmitError;
  bool deviceUnavailable = false;
  bool statusUnavailable = false;
  bool cancelFails = false;
  String? verificationError;
  String? cacheError;
  bool discardFails = false;
  bool verifiedUniversal = false;
  late String outcome;
  bool settingsUnavailable = false;
  bool firstEngine = true;
  setUp(() {
    firstEngine = true;
    deviceRead = null;
    permissionResponse = null;
    writing = null;
    installer = null;
    installerError = null;
    confirmationError = null;
    stateAfterSubmitError = null;
    deviceUnavailable = false;
    statusUnavailable = false;
    cancelFails = false;
    verificationError = null;
    cacheError = null;
    discardFails = false;
    verifiedUniversal = false;
    outcome = 'cancelled';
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
    distributionChannel = 'direct';
    calls = [];
    transfer = _Transfer();
    fetch = Completer<void>()..complete();
    verified = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'claimColdStart':
          return firstEngine;
        case 'openPlayStoreDetails':
          return 'store';
        case 'device':
          if (deviceRead != null) await deviceRead!.future;
          if (deviceUnavailable) throw PlatformException(code: 'busy');
          return {
            'build': installed,
            'version': '2.0.0-beta.5',
            'sdk': sdk,
            'distributionChannel': distributionChannel,
            'trusted': trusted,
            'abis': abis,
          };
        case 'cached':
          if (verifiedUniversal &&
              (call.arguments as Map)['abi'] == 'universal') {
            return true;
          }
          if (cacheError case final code?) {
            cached = false;
            throw PlatformException(code: code);
          }
          return cached;
        case 'prepare':
          return 'private/path.apk';
        case 'inspect':
          await verified.future;
          return true;
        case 'discard':
          if (discardFails) throw PlatformException(code: 'storage');
          cached = false;
          return null;
        case 'cancelDownload':
          return null;
        case 'prepareInstaller':
          final args = call.arguments as Map;
          expect(args['build'], 2338);
          expect(args['abi'], 'arm64-v8a');
          expect(args.containsKey('path'), isFalse);
          if (writing != null) await writing!.future;
          if (verificationError case final code?) {
            throw PlatformException(code: code);
          }
          return 'verified-2338';
        case 'openInstaller':
          expect(call.arguments, 'verified-2338');
          if (installerError case final code?) {
            throw PlatformException(code: code);
          }
          if (installer != null) return installer!.future;
          return outcome;
        case 'cancelInstaller':
          expect(call.arguments, 'verified-2338');
          return null;
        case 'canInstall':
          if (permissionResponse case final response?) return response.future;
          return allowed;
        case 'openSettings':
          if (settingsUnavailable) throw PlatformException(code: 'settings');
          return null;
        case 'stageInstall':
          if (writing != null) await writing!.future;
          return 40;
        case 'cancelInstall':
          expect(call.arguments, 40);
          if (cancelFails) {
            state = 'incomplete';
            throw PlatformException(code: 'busy');
          }
          return null;
        case 'submit':
          expect(call.arguments, 40);
          if (stateAfterSubmitError case final recorded?) {
            state = recorded;
            throw PlatformException(code: 'failed');
          }
          state = 'confirm';
          return 40;
        case 'confirm':
          if (confirmationError case final code?) {
            throw PlatformException(code: code);
          }
          state = 'waiting';
          return null;
        case 'abandon':
          expect(call.arguments, 40);
          state = 'idle';
          return null;
        case 'status':
          if (statusUnavailable) throw PlatformException(code: 'busy');
          final recorded = state;
          if (recorded == 'incomplete') state = 'idle';
          return {
            'state': recorded,
            'build': 2338,
            'sessionId': 40,
            'canAbandon': state == 'lost' || state == 'confirm',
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

  Widget app({
    ValueNotifier<bool>? idle,
    UpdatePresenter? presenter,
    ReferenceUpdateCoordinator? references,
  }) {
    // Create pending work in the widget test's fake asynchronous zone.
    transfer = _Transfer();
    verified = Completer<void>();
    return MaterialApp(
      darkTheme: ThemeData.dark(),
      highContrastDarkTheme: ThemeData.dark(),
      home: UpdatePrompt(
        service: service,
        resolver: controller.resolver,
        controller: controller,
        readiness: idle,
        referenceUpdates: references,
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

  void expectNoCalls(List<String> methods) {
    for (final method in methods) {
      expect(calls, isNot(contains(method)));
    }
  }

  testWidgets('交通资料结果等待业务空闲和软件弹窗，合并展示一次', (tester) async {
    final idle = ValueNotifier(false);
    final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
      if (stream == ReferenceUpdateStream.cu) {
        throw const VisualUpdateException(VisualUpdateFailure.invalidDownload);
      }
      return (
        result: VisualUpdateResult.updated,
        revision: 3,
        releaseNotes: stream == ReferenceUpdateStream.visuals
            ? ReferenceReleaseNotes(summary: '更新线路图标', items: ['补充深色图标'])
            : null,
      );
    });
    addTearDown(idle.dispose);
    addTearDown(updates.dispose);
    fetch = Completer<void>();
    await tester.pumpWidget(app(idle: idle, references: updates));
    await updates.checkAtStartup();
    await tester.pumpAndSettle();
    expect(find.text('交通资料已更新'), findsNothing);
    fetch.complete();
    await tester.pumpAndSettle();
    expect(find.text('发现新版本'), findsNothing);
    expect(find.text('交通资料已更新'), findsNothing);

    idle.value = true;
    await tester.pumpAndSettle();
    expect(find.text('发现新版本'), findsOneWidget);
    expect(find.text('交通资料已更新'), findsNothing);
    expect(inDialog(find.byTooltip('关闭')), findsNothing);
    await tester.tapAt(const Offset(4, 4));
    await tester.binding.handlePopRoute();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.drag(find.text('发现新版本'), const Offset(0, 240));
    await tester.pumpAndSettle();
    expect(find.text('发现新版本'), findsOneWidget);
    await tester.tapAndSettle(inDialog(find.text('暂不更新')));
    expect(find.text('交通资料已更新'), findsOneWidget);
    expect(find.text('本次已自动更新 3 项资料。'), findsOneWidget);
    expect(find.text('此版本未提供更新说明'), findsNWidgets(2));
    expect(find.text('视觉库 · 发布序号 3'), findsOneWidget);
    expect(find.text('公交库 · 发布序号 3'), findsOneWidget);
    expect(find.text('更新线路图标'), findsOneWidget);
    expect(find.text('• 补充深色图标'), findsOneWidget);
    expect(find.text('CU未更新，继续使用原有资料。'), findsOneWidget);
    expect(find.byTooltip('关闭'), findsNothing);
    await tester.tapAt(const Offset(4, 4));
    await tester.binding.handlePopRoute();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('交通资料已更新'), findsOneWidget);
    await tester.tapAndSettle(find.text('知道了'));
    idle.value = false;
    idle.value = true;
    await tester.pumpAndSettle();
    expect(find.text('交通资料已更新'), findsNothing);
  });

  for (final replace in [true, false]) {
    testWidgets('资料弹窗准备期间手动复查，校正后的启动报告仍显示一次，另有更新=$replace', (tester) async {
      installed = 2338;
      final idle = ValueNotifier(true);
      final waiting = Completer<void>();
      var manual = false;
      var attempts = 0;
      final updates = ReferenceUpdateCoordinator((stream) async {
        if (stream == ReferenceUpdateStream.cu && !replace && !manual) {
          throw const VisualUpdateException(VisualUpdateFailure.gateway);
        }
        if (stream == ReferenceUpdateStream.tu && !manual ||
            stream == ReferenceUpdateStream.cu && replace) {
          return VisualUpdateResult.updated;
        }
        return VisualUpdateResult.upToDate;
      });
      addTearDown(idle.dispose);
      addTearDown(updates.dispose);
      await tester.pumpWidget(
        app(
          references: updates,
          idle: idle,
          presenter: (show) async {
            attempts++;
            await waiting.future;
            await show();
            return true;
          },
        ),
      );
      await updates.checkAtStartup();
      await tester.pumpAndSettle();
      expect(attempts, 1);
      final original = updates.pendingAutomaticReport;
      expect(original, isNotNull);
      manual = true;
      final owner = Object();
      updates.beginManualPresentation(owner);
      final report = await updates.checkManually();
      updates.endManualPresentation(owner, displayed: report);
      await tester.pumpAndSettle();
      expect(updates.pendingAutomaticReport, isNot(same(original)));
      waiting.complete();
      await tester.pumpAndSettle();
      expect(find.text('交通资料已更新'), findsOneWidget);
      expect(find.text('本次已自动更新 1 项资料。'), findsOneWidget);
      expect(find.textContaining('CU未更新'), findsNothing);
      await tester.tapAndSettle(find.text('知道了'));
      idle.value = false;
      idle.value = true;
      await tester.pumpAndSettle();
      expect(find.text('交通资料已更新'), findsNothing);
      expect(updates.pendingAutomaticReport, isNull);
    });
  }

  testWidgets('手动补查期间退出设置，启动弹窗等补查结束再展示校正结果', (tester) async {
    installed = 2338;
    final idle = ValueNotifier(false);
    var tu = 0;
    var cu = 0;
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (stream == ReferenceUpdateStream.tu && ++tu == 1) {
        return VisualUpdateResult.updated;
      }
      if (stream == ReferenceUpdateStream.cu && ++cu <= 2) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException('temporary', statusCode: 502),
        );
      }
      return VisualUpdateResult.upToDate;
    });
    addTearDown(idle.dispose);
    addTearDown(updates.dispose);
    await tester.pumpWidget(app(idle: idle, references: updates));
    await updates.checkAtStartup();
    await tester.pumpAndSettle();
    expect(updates.pendingAutomaticReport, isNotNull);

    final owner = Object();
    updates.beginManualPresentation(owner);
    final manual = updates.checkManually();
    await tester.pump();
    expect(updates.retrying, isTrue);
    updates.endManualPresentation(owner);
    idle.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('交通资料已更新'), findsNothing);

    await tester.pump(const Duration(seconds: 1));
    await manual;
    await tester.pumpAndSettle();
    expect(cu, 3);
    expect(find.text('本次已自动更新 1 项资料。'), findsOneWidget);
    expect(find.textContaining('CU未更新'), findsNothing);
    await tester.tapAndSettle(find.text('知道了'));
    expect(updates.pendingAutomaticReport, isNull);
  });

  testWidgets('资料没有成功启用时只完成检查，不弹结果', (tester) async {
    installed = 2338;
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (stream == ReferenceUpdateStream.cu) {
        throw const VisualUpdateException(VisualUpdateFailure.gateway);
      }
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    await tester.pumpWidget(app(references: updates));
    await updates.checkAtStartup();
    await tester.pumpAndSettle();
    expect(find.text('交通资料已更新'), findsNothing);
    expect(find.text('发现新版本'), findsNothing);
  });

  testWidgets('手动复查在旧展示器退出期间完成，延期的资料弹窗仍只出现一次', (tester) async {
    installed = 2338;
    var startup = true;
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (startup && stream == ReferenceUpdateStream.tu) {
        return VisualUpdateResult.updated;
      }
      if (startup && stream == ReferenceUpdateStream.cu) {
        throw const VisualUpdateException(VisualUpdateFailure.gateway);
      }
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    final beforeShow = Completer<void>();
    final afterShow = Completer<void>();
    var presentations = 0;
    await tester.pumpWidget(
      app(
        references: updates,
        presenter: (show) async {
          presentations++;
          await beforeShow.future;
          await show();
          await afterShow.future;
          return true;
        },
      ),
    );
    await updates.checkAtStartup();
    await tester.pumpAndSettle();
    expect(presentations, 1);
    final owner = Object();
    updates.beginManualPresentation(owner);
    beforeShow.complete();
    await tester.pumpAndSettle();
    expect(find.text('交通资料已更新'), findsNothing);
    startup = false;
    final report = await updates.checkManually();
    updates.endManualPresentation(owner, displayed: report);
    await tester.pumpAndSettle();
    expect(updates.pendingAutomaticReport, isNotNull);
    afterShow.complete();
    await tester.pumpAndSettle();
    expect(find.text('本次已自动更新 1 项资料。'), findsOneWidget);
    expect(find.textContaining('CU未更新'), findsNothing);
    await tester.tapAndSettle(find.text('知道了'));
    expect(presentations, 2);
    expect(updates.pendingAutomaticReport, isNull);
  });

  testWidgets('展示器拒绝资料弹窗时不会以重排为由逐帧重试', (tester) async {
    installed = 2338;
    final updates = ReferenceUpdateCoordinator(
      (_) async => VisualUpdateResult.updated,
    );
    addTearDown(updates.dispose);
    var calls = 0;
    await tester.pumpWidget(
      app(
        references: updates,
        presenter: (_) async {
          calls++;
          return false;
        },
      ),
    );
    await updates.checkAtStartup();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(calls, 1);
    expect(updates.pendingAutomaticReport, isNotNull);
  });

  testWidgets('资料弹窗展示时转忙，展示器退出后不会反复申请同一份报告', (tester) async {
    installed = 2338;
    final idle = ValueNotifier(true);
    final updates = ReferenceUpdateCoordinator(
      (_) async => VisualUpdateResult.updated,
    );
    addTearDown(idle.dispose);
    addTearDown(updates.dispose);
    var block = true;
    var attempts = 0;
    await tester.pumpWidget(
      app(
        idle: idle,
        references: updates,
        presenter: (show) async {
          attempts++;
          if (block) idle.value = false;
          await show();
          idle.value = true;
          return !block;
        },
      ),
    );
    await updates.checkAtStartup();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(attempts, 1);
    expect(updates.pendingAutomaticReport, isNotNull);
    block = false;
    idle.value = false;
    idle.value = true;
    await tester.pumpAndSettle();
    expect(find.text('本次已自动更新 4 项资料。'), findsOneWidget);
    await tester.tapAndSettle(find.text('知道了'));
    expect(attempts, 2);
  });

  for (final recorded in ['confirm', 'lost']) {
    testWidgets('同进程界面重建后只恢复系统安装任务，不重复联网或自动确认 $recorded', (tester) async {
      firstEngine = false;
      state = recorded;
      await tester.mountAndSettle(app());
      expect(requests, 0);
      expect(find.byType(UpdateDialog), findsNothing);
      expect(find.text('查看状态'), findsOneWidget);
      await tester.tapAndSettle(find.text('查看状态'));
      expect(inDialog(find.textContaining('构建 2338')), findsOneWidget);
      expect(calls.where((method) => method == 'status'), hasLength(1));
      expectNoCalls(['confirm', 'submit']);
      if (recorded == 'confirm') {
        expect(inDialog(find.text('继续安装')), findsOneWidget);
      }
      await tester.tapAndSettle(inDialog(find.text('取消本次安装')));
      expect(calls.where((method) => method == 'abandon'), hasLength(1));
      expect(requests, 0);
      expect(controller.hasSession, isFalse);
    });
  }

  testWidgets('默认 CNB 配置下 Play 版只在点击时拉起商店', (tester) async {
    distributionChannel = 'googlePlay';
    trusted = false;
    state = 'confirm';
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(calls, ['device']);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(calls, ['device', 'openPlayStoreDetails']);
    expect(requests, 0);
    expect(find.text('继续安装'), findsNothing);
  });

  for (final identity in ['googlePlay', 'unknown', 'invalid', null, 'direct']) {
    test('渠道 $identity 未获 APK 授权时不请求更新、不恢复安装或处理回调', () async {
      distributionChannel = identity;
      // Even inconsistent native responses must fail closed.
      trusted = identity != 'direct' && identity != 'googlePlay';
      state = 'confirm';
      await controller.coldStart();
      await expectLater(controller.check(), throwsA(isA<UpdateFailure>()));
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('installChanged')),
        (_) {},
      );
      controller.setForeground(false);
      controller.setForeground(true);
      await controller.refreshInstall();
      expect(calls, ['device']);
      expect(requests, 0);
      expect(controller.hasTask, isFalse);
      expect(controller.automaticPending, isFalse);
    });
  }

  test('同进程界面重建时本机身份核验未通过，不提供旧安装任务', () async {
    firstEngine = false;
    trusted = false;
    state = 'confirm';
    await controller.coldStart();
    expect(requests, 0);
    expect(calls, isNot(contains('status')));
    expect(controller.hasTask, isFalse);
  });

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
    await tester.tapAndSettle(find.text('暂不更新'));
    controller.setForeground(false);
    controller.setForeground(true);
    await tester.pumpAndSettle();
    expect(requests, 1);
    installed = 2338;
    await tester.tapAndSettle(find.text('检查更新'));
    expect(requests, 2);
    expect(find.text('当前版本已是最新版本'), findsOneWidget);
    expect(find.text('发现新版本'), findsNothing);
  });

  testWidgets('忙碌时延后，恢复后一次弹出；切换通用包并收起、恢复与取消', (tester) async {
    final idle = ValueNotifier(false);
    addTearDown(idle.dispose);
    await tester.mountAndSettle(app(idle: idle));
    expect(requests, 1);
    expect(find.text('发现新版本'), findsNothing);
    idle.value = true;
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text('改用通用包'));
    expect(find.textContaining('93.6 MiB'), findsOneWidget);
    await tester.tap(find.text('下载更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(transfer.selected.abi, 'universal');
    expect(inDialog(find.textContaining('50%')), findsOneWidget);
    await tester.tapAndSettle(find.text('收起'));
    expect(transfer.done.isCompleted, isFalse);
    await tester.tapAndSettle(find.text('查看进度'));
    await tester.tapAndSettle(find.text('取消下载'));
    expect(transfer.done.isCompleted, isTrue);
    expect(find.text('下载更新'), findsOneWidget);
    expect(calls, isNot(contains('submit')));
    expect(requests, 1);
  });

  Future<void> startDownload(WidgetTester tester) async {
    await tester.mountAndSettle(app());
    await tester.tap(find.text('下载更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets('更新遮罩只收起已开始的任务，下载不中断且可重新查看进度', (tester) async {
    await tester.mountAndSettle(app());
    const outside = Offset(4, 4);
    await tester.tapAt(outside);
    await tester.pumpAndSettle();
    expect(find.text('发现新版本'), findsOneWidget);
    await tester.tap(find.text('下载更新'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(inDialog(find.textContaining('50%')), findsOneWidget);
    await tester.tapAt(outside);
    await tester.pumpAndSettle();
    expect(find.text('取消下载'), findsNothing);
    expect(transfer.done.isCompleted, isFalse);
    await tester.tapAndSettle(find.text('查看进度'));
    expect(inDialog(find.textContaining('50%')), findsOneWidget);
    await tester.tapAndSettle(find.text('取消下载'));
    expect(transfer.done.isCompleted, isTrue);
    await tester.tapAt(outside);
    await tester.pumpAndSettle();
    expect(find.text('下载更新'), findsOneWidget);
    await tester.tapAndSettle(find.text('暂不更新'));
    expect(requests, 1);
  });

  testWidgets('设备查询失败后仍能查看和取消收起的下载', (tester) async {
    await startDownload(tester);
    await tester.tapAndSettle(inDialog(find.text('收起')));
    deviceUnavailable = true;
    await tester.tapAndSettle(find.text('检查更新'));
    expect(controller.device, isNull);
    expect(controller.transferring, isTrue);
    expect(find.text('查看进度'), findsOneWidget);
    expect(find.textContaining('50%'), findsOneWidget);
    await tester.tapAndSettle(find.text('查看进度'));
    expect(inDialog(find.text('50%')), findsOneWidget);
    await tester.tapAndSettle(inDialog(find.text('取消下载')));
    expect(controller.transferring, isFalse);
    expect(calls.where((call) => call == 'cancelDownload'), hasLength(1));
    expect(calls.where((call) => call == 'device'), hasLength(2));
    expect(requests, 1);
  });

  Future<void> failDeviceReadWithProgressOpen(WidgetTester tester) async {
    await startDownload(tester);
    await tester.tapAndSettle(inDialog(find.text('收起')));
    deviceRead = Completer<void>();
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    expect(controller.checking, isTrue);
    await tester.tap(find.text('查看进度'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    deviceUnavailable = true;
    deviceRead!.complete();
    await tester.pumpAndSettle();
    expect(controller.device, isNull);
    expect(inDialog(find.text('取消下载')), findsOneWidget);
  }

  testWidgets('设备查询失败前已打开进度，取消后可重试识别渠道，成功后再主动下载', (tester) async {
    await failDeviceReadWithProgressOpen(tester);
    await tester.tapAndSettle(inDialog(find.text('取消下载')));
    expect(inDialog(find.text('下载更新')), findsNothing);
    expect(inDialog(find.text('查看发布页')), findsNothing);
    expect(inDialog(find.textContaining('无法识别发行渠道')), findsOneWidget);
    final retry = inDialog(find.text('重试识别'));
    await tester.tapAndSettle(retry);
    expect(controller.device, isNull);
    expect(retry, findsOneWidget);
    expect(calls.where((call) => call == 'device'), hasLength(3));
    deviceUnavailable = false;
    deviceRead = Completer<void>();
    await tester.tap(retry);
    await tester.pump();
    final busy = find.widgetWithText(FilledButton, '正在识别…');
    expect(tester.widget<FilledButton>(busy).onPressed, isNull);
    deviceRead!.complete();
    await tester.pumpAndSettle();
    expect(inDialog(find.text('下载更新')), findsOneWidget);
    expect(calls.where((call) => call == 'prepare'), hasLength(1));
    expect(requests, 1);
    transfer = _Transfer();
    await tester.tapAndSettle(inDialog(find.text('下载更新')));
    expect(controller.transferring, isTrue);
    expect(calls.where((call) => call == 'prepare'), hasLength(2));
    await tester.tapAndSettle(inDialog(find.text('取消下载')));
  });

  for (final channel in ['googlePlay', 'unknown']) {
    testWidgets('设备查询失败后下载完成，重试识别为 $channel 时不恢复安装或发布页', (tester) async {
      await failDeviceReadWithProgressOpen(tester);
      transfer.done.complete();
      verified.complete();
      await tester.pumpAndSettle();
      expect(controller.stage, UpdateStage.ready);
      expect(inDialog(find.text('安装')), findsNothing);
      deviceUnavailable = false;
      distributionChannel = channel;
      await tester.tapAndSettle(inDialog(find.text('重试识别')));
      expect(inDialog(find.text('重试识别')), findsNothing);
      expect(inDialog(find.text('安装')), findsNothing);
      expect(inDialog(find.text('查看发布页')), findsNothing);
      await tester.tapAndSettle(inDialog(find.text('关闭')));
      expect(find.text('继续安装'), findsNothing);
      expect(find.text('查看进度'), findsNothing);
      expectNoCalls([
        'prepareInstaller',
        'openInstaller',
        'openPlayStoreDetails',
      ]);
      expect(requests, 1);
    });
  }

  for (final cancel in [true, false]) {
    testWidgets('检查新发布期间仍能查看和取消下载，关闭后迟到的检查不重开弹窗 cancel=$cancel', (
      tester,
    ) async {
      await startDownload(tester);
      await tester.tapAndSettle(find.text('收起'));
      fetch = Completer<void>();
      await tester.tap(find.text('检查更新'));
      await tester.pump();
      expect(requests, 2);
      expect(controller.checking, isTrue);
      final progress = find.widgetWithText(TextButton, '查看进度');
      expect(tester.widget<TextButton>(progress).onPressed, isNotNull);
      await tester.tap(progress);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final stop = find.widgetWithText(TextButton, '取消下载');
      expect(tester.widget<TextButton>(stop).onPressed, isNotNull);
      if (cancel) {
        await tester.tap(stop);
        await tester.pump();
        expect(transfer.done.isCompleted, isTrue);
        expect(controller.stage, UpdateStage.available);
        expect(calls, contains('cancelDownload'));
      }
      await tester.tap(find.text(cancel ? '暂不更新' : '收起'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(UpdateDialog), findsNothing);
      fetch.complete();
      await tester.pumpAndSettle();
      expect(find.byType(UpdateDialog), findsNothing);
      expect(transfer.done.isCompleted, cancel);
      expect(controller.checking, isFalse);
      if (!cancel) {
        controller.cancelDownload();
        await tester.pumpAndSettle();
      }
    });
  }

  testWidgets('取消下载并选择暂不更新后，旧检查失败不再提示下载或跳转发布页', (tester) async {
    await startDownload(tester);
    await tester.tapAndSettle(inDialog(find.text('收起')));
    fetch = Completer<void>();
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    await tester.tap(find.text('查看进度'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(inDialog(find.text('取消下载')));
    await tester.pump();
    await tester.tap(inDialog(find.text('暂不更新')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(UpdateDialog), findsNothing);
    body = Uint8List.fromList(utf8.encode('{}'));
    fetch.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('检查更新失败'), findsNothing);
    expect(find.text('查看发布页'), findsNothing);
    expect(find.text('检查更新'), findsOneWidget);
    expect(calls.where((call) => call == 'cancelDownload'), hasLength(1));
    await tester.tapAndSettle(find.text('检查更新'));
    expect(find.textContaining('检查更新失败'), findsOneWidget);
    expect(find.text('查看发布页'), findsOneWidget);
  });

  testWidgets('下载校验后优先交给外部安装器，取消后保留安装包且不申请权限', (tester) async {
    await startDownload(tester);
    expect(find.text('正在下载更新'), findsOneWidget);
    transfer.done.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.textContaining('正在校验'), findsWidgets);
    expect(calls, isNot(contains('canInstall')));
    verified.complete();
    await tester.pumpAndSettle();
    expect(inDialog(find.text('更新已就绪')), findsOneWidget);
    approved = false;
    await tester.tapAndSettle(find.text('安装'));
    expect(find.textContaining('未保存'), findsWidgets);
    expect(calls, isNot(contains('openInstaller')));
    approved = true;
    await tester.tapAndSettle(find.text('安装'));
    expect(
      calls,
      containsAllInOrder(['prepareInstaller', 'openInstaller', 'device']),
    );
    expectNoCalls(['canInstall', 'openSettings', 'stageInstall', 'discard']);
    expect(find.text('使用备用安装'), findsNothing);
    expect(find.text('安装'), findsOneWidget);
    expect(requests, 1);
  });

  testWidgets('外部安装器不可用，明确选择备用安装后才允许授权和提交原生会话', (tester) async {
    cached = true;
    installerError = 'installer_unavailable';
    await tester.mountAndSettle(app());
    await tester.tapAndSettle(find.text('安装'));
    expect(calls, contains('openInstaller'));
    expect(calls, isNot(contains('canInstall')));
    expect(find.text('去设置'), findsNothing);
    await tester.tapAndSettle(find.text('使用备用安装'));
    expect(calls, contains('canInstall'));
    await tester.tapAndSettle(find.text('去设置'));
    expect(calls.where((m) => m == 'openSettings'), hasLength(1));
    controller.setForeground(false);
    allowed = true;
    approved = false;
    controller.setForeground(true);
    await tester.pumpAndSettle();
    expect(calls, isNot(contains('submit')));
    await tester.tapAndSettle(inDialog(find.text('继续安装')));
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
    expect(calls, isNot(contains('prepare')));
    expect(calls.where((m) => m == 'openInstaller'), hasLength(1));
  });

  testWidgets('相同构建号自动检查静默，手动确认最新，网络错误不会报告最新', (tester) async {
    installed = 2338;
    await tester.mountAndSettle(app());
    expect(find.text('当前版本已是最新版本'), findsNothing);
    expect(find.text('发现新版本'), findsNothing);
    await tester.tapAndSettle(find.text('检查更新'));
    expect(find.text('当前版本已是最新版本'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    body = Uint8List.fromList(utf8.encode('<html lang="en">bad</html>'));
    await tester.tapAndSettle(find.text('检查更新'));
    expect(find.text('当前版本已是最新版本'), findsNothing);
    expect(find.textContaining('检查更新失败'), findsOneWidget);
  });

  testWidgets('手动检查失败保留重试和固定发布页入口，恢复后清除错误提示', (tester) async {
    body = Uint8List.fromList(utf8.encode('{}'));
    await tester.mountAndSettle(app());
    expect(find.text('查看发布页'), findsNothing);
    await tester.tapAndSettle(find.text('检查更新'));
    expect(find.text('查看发布页'), findsOneWidget);
    installed = 2338;
    body = sample;
    await tester.tapAndSettle(find.text('检查更新'));
    expect(find.text('查看发布页'), findsNothing);
  });

  testWidgets('检查失败后连续点发布页只打开一次，重新检查后忽略旧打开失败', (tester) async {
    body = Uint8List.fromList(utf8.encode('{}'));
    final opened = Completer<bool>();
    final pages = <Uri>[];
    final messages = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateCheckButton(
            controller: controller,
            service: service,
            openUrl: (page) {
              pages.add(page);
              return opened.future;
            },
            onFeedback: (message, _) => messages.add(message),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text('检查更新'));
    final link = find.widgetWithText(TextButton, '查看发布页');
    await tester.tap(link);
    await tester.tap(link);
    await tester.pump();
    expect(pages, [Uri.parse(CnbRelease.root)]);
    expect(tester.widget<TextButton>(link).onPressed, isNull);
    body = sample;
    installed = 2338;
    await tester.tapAndSettle(find.text('检查更新'));
    expect(link, findsNothing);
    opened.complete(false);
    await tester.pumpAndSettle();
    expect(messages, [contains('检查更新失败'), latestVersionMessage]);
    body = Uint8List.fromList(utf8.encode('{}'));
    await tester.tapAndSettle(find.text('检查更新'));
    await tester.tapAndSettle(link);
    expect(messages.last, contains('无法打开 CNB 发布页'));
    expect(tester.widget<TextButton>(link).onPressed, isNotNull);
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

  void interruptInstall(String event) {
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
  }

  for (final event in ['收起后再次打开', '切后台后再次恢复', '新增未保存记录']) {
    test('复核安装包期间$event，撤销外部交接并保留缓存', () async {
      cached = true;
      allowed = true;
      writing = Completer<void>();
      await controller.check();
      controller.setDialogVisible(true);
      final pending = controller.install();
      await Future<void>.delayed(Duration.zero);
      expect(calls, contains('prepareInstaller'));
      interruptInstall(event);
      writing!.complete();
      await pending;
      expect(calls, contains('cancelInstaller'));
      expectNoCalls(['openInstaller', 'canInstall', 'submit', 'discard']);
      expect(controller.stage, UpdateStage.ready);
    });
  }

  Future<void> checkAndInstall() async {
    await controller.check();
    controller.setDialogVisible(true);
    await controller.install();
  }

  void prepareAuthorizedFallback() {
    cached = true;
    allowed = true;
    installerError = 'installer_unavailable';
  }

  test('提交回执和状态查询同时失败时，只允许重新核对，不重发安装请求', () async {
    prepareAuthorizedFallback();
    stateAfterSubmitError = 'confirm';
    await checkAndInstall();
    statusUnavailable = true;
    await controller.installFallback();
    expect(controller.taskLabel, '待核对安装状态');
    expect(controller.message, contains('暂时无法查询'));
    await controller.installFallback();
    await controller.install();
    await controller.discard();
    expect(calls.where((call) => call == 'submit'), hasLength(1));
    expect(calls, isNot(contains('discard')));
    statusUnavailable = false;
    await controller.refreshInstall();
    expect(controller.stage, UpdateStage.confirm);
    expect(controller.submissionUncertain, isFalse);
    expect(calls, isNot(contains('confirm')));
  });

  for (final (recorded, expected) in [
    ('confirm', UpdateStage.confirm),
    ('waiting', UpdateStage.waiting),
    ('lost', UpdateStage.lost),
    ('idle', UpdateStage.fallback),
  ]) {
    test('备用安装提交回执丢失后核对系统状态 $recorded，不自动确认', () async {
      prepareAuthorizedFallback();
      stateAfterSubmitError = recorded;
      await checkAndInstall();
      calls.clear();
      await controller.installFallback();
      expect(calls, containsAllInOrder(['submit', 'cancelInstall', 'status']));
      expect(controller.stage, expected);
      expectNoCalls(['confirm', 'discard']);
      if (recorded == 'idle') {
        expect(controller.message, isNotEmpty);
        stateAfterSubmitError = null;
        await controller.installFallback();
        expect(calls.where((call) => call == 'submit'), hasLength(2));
      } else {
        await controller.installFallback();
        await controller.refreshInstall();
        expect(calls.where((call) => call == 'submit'), hasLength(1));
        expect(calls, isNot(contains('confirm')));
      }
    });
  }

  for (final dismiss in [true, false]) {
    test('备用安装复制期间中断后撤销失败，立即核对并释放未提交会话 dismiss=$dismiss', () async {
      prepareAuthorizedFallback();
      await checkAndInstall();
      calls.clear();
      cancelFails = true;
      writing = Completer<void>();
      final pending = controller.installFallback();
      await Future<void>.delayed(Duration.zero);
      expect(calls, contains('stageInstall'));
      if (dismiss) {
        controller.setDialogVisible(false);
      } else {
        controller.setForeground(false);
      }
      writing!.complete();
      await pending;
      expect(
        calls,
        containsAllInOrder(['stageInstall', 'cancelInstall', 'status']),
      );
      expect(state, 'idle');
      expect(controller.stage, UpdateStage.ready);
      expect(controller.message, isNull);
      expect(controller.working, isFalse);
      expectNoCalls(['submit', 'discard']);
    });
  }

  for (final event in ['收起后再次打开', '切后台后再次恢复', '新增未保存记录']) {
    test('备用会话写入期间$event，撤销未提交会话并保留缓存', () async {
      prepareAuthorizedFallback();
      await controller.check();
      controller.setDialogVisible(true);
      await controller.installFallback();
      expect(calls, isNot(contains('canInstall')));
      await controller.install();
      expect(calls, isNot(contains('canInstall')));
      writing = Completer<void>();
      final pending = controller.installFallback();
      await Future<void>.delayed(Duration.zero);
      expect(calls, contains('stageInstall'));
      interruptInstall(event);
      writing!.complete();
      await pending;
      expect(calls, contains('cancelInstall'));
      expectNoCalls(['submit', 'discard']);
    });
  }

  for (final cancel in [true, false]) {
    test('查到新版后设备查询失败，旧包${cancel ? '取消' : '中断'}仍能结束并在恢复后重试', () async {
      abis = ['x86_64'];
      await controller.check();
      controller.toggleUniversal();
      final pending = controller.startDownload();
      await Future<void>.delayed(Duration.zero);
      expect(transfer.selected.abi, 'universal');
      body = newerRelease();
      expect(await controller.check(), UpdateCheck.task);
      deviceUnavailable = true;
      await expectLater(controller.check(), throwsA(isA<UpdateFailure>()));
      expect(controller.device, isNull);
      expect(requests, 2);

      if (cancel) {
        controller.cancelDownload();
      } else {
        transfer.done.completeError(const UpdateFailure('下载中断'));
      }
      await pending;
      expect(
        controller.stage,
        cancel ? UpdateStage.available : UpdateStage.failed,
      );
      expect(controller.working, isFalse);
      expect(controller.received, 0);
      expect(controller.manifest!.build, 2339);
      expect(controller.target!.build, 2339);
      expect(controller.target!.abi, 'x86_64');
      expect(controller.recommended, same(controller.target));
      if (!cancel) expect(controller.message, contains('2339'));
      expect(calls.where((call) => call == 'cancelDownload'), hasLength(1));

      await controller.startDownload();
      expect(calls.where((call) => call == 'prepare'), hasLength(1));
      deviceUnavailable = false;
      expect(await controller.check(), UpdateCheck.available);
      transfer = _Transfer();
      final retry = controller.startDownload();
      await Future<void>.delayed(Duration.zero);
      expect(transfer.selected.build, 2339);
      expect(transfer.selected.abi, 'x86_64');
      controller.cancelDownload();
      await retry;
    });
  }

  for (final duringVerification in [false, true]) {
    test('已查到新版本，旧包${duringVerification ? '校验' : '下载'}失败后重试使用新目标', () async {
      await controller.check();
      final pending = controller.startDownload();
      await Future<void>.delayed(Duration.zero);
      if (duringVerification) {
        transfer.done.complete();
        await Future<void>.delayed(Duration.zero);
        expect(controller.stage, UpdateStage.verifying);
      }
      body = newerRelease();
      expect(await controller.check(), UpdateCheck.task);
      expect(transfer.selected.build, 2338);
      if (duringVerification) {
        verified.completeError(PlatformException(code: 'hash'));
      } else {
        transfer.done.completeError(const UpdateFailure('下载中断'));
      }
      await pending;
      expect(controller.stage, UpdateStage.failed);
      expect(controller.message, isNotEmpty);
      expect(calls.where((call) => call == 'cancelDownload'), hasLength(1));
      expect(calls, isNot(contains('discard')));
      expect(controller.target!.build, 2339);
      expect(controller.manifest!.build, 2339);
      expect(controller.message, contains('2339'));
      expect(controller.received, 0);
      expect(calls.where((call) => call == 'prepare'), hasLength(1));

      transfer = _Transfer();
      final retry = controller.startDownload();
      await Future<void>.delayed(Duration.zero);
      expect(transfer.selected.build, 2339);
      controller.cancelDownload();
      await retry;
    });
  }

  for (final atHandoff in [true, false]) {
    test('旧包在${atHandoff ? '交接前' : '系统安装时'}失效后，重试切换到已查到的新版本', () async {
      cached = true;
      await controller.check();
      body = newerRelease();
      expect(await controller.check(), UpdateCheck.task);
      expect(controller.target!.build, 2338);
      if (atHandoff) {
        verificationError = 'hash';
        controller.setDialogVisible(true);
        await controller.install();
      } else {
        state = 'invalid';
        await controller.refreshInstall();
      }
      expect(controller.stage, UpdateStage.failed);
      expect(controller.target!.build, 2339);
      expect(controller.message, contains('2339'));
      expect(controller.received, 0);
      expect(calls.where((call) => call == 'discard'), hasLength(1));
      expect(calls, isNot(contains('prepare')));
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

  test('安装器返回、切回前台或重复点击都不能冒充更新成功或触发第二次安装', () async {
    cached = true;
    installer = Completer<String>();
    await controller.check();
    controller.setDialogVisible(true);
    final first = controller.install();
    await Future<void>.delayed(Duration.zero);
    expect(calls, contains('openInstaller'));
    await controller.install();
    controller.setForeground(false);
    controller.setForeground(true);
    installer!.complete('returned');
    await first;
    expect(controller.stage, UpdateStage.ready);
    expect(controller.message, isNot('应用已更新'));
    expect(calls.where((m) => m == 'openInstaller'), hasLength(1));
    expectNoCalls(['canInstall', 'submit', 'discard']);
    expect(requests, 1);
  });

  test('外部安装返回后复查本机签名和版本，确认升级才清除缓存', () async {
    cached = true;
    installer = Completer<String>();
    await controller.check();
    controller.setDialogVisible(true);
    final first = controller.install();
    await Future<void>.delayed(Duration.zero);
    installed = 2338;
    installer!.complete('returned');
    await first;
    expect(controller.message, '应用已更新');
    expect(controller.stage, UpdateStage.idle);
    expect(controller.device?.build, 2338);
    expect(calls, containsAllInOrder(['openInstaller', 'device', 'discard']));
    expect(calls, isNot(contains('canInstall')));
  });

  test('外部安装器报错后重试系统安装器，成功调起后不再展示备用授权', () async {
    cached = true;
    outcome = 'failed';
    await checkAndInstall();
    expect(calls, contains('openInstaller'));
    outcome = 'cancelled';
    await controller.install();
    expect(calls.where((m) => m == 'openInstaller'), hasLength(2));
    expect(calls, isNot(contains('canInstall')));
    expect(controller.stage, UpdateStage.ready);
  });

  test('已授权仍先用外部安装器，签名异常时不把更高版本报告为已安装', () async {
    allowed = true;
    cached = true;
    installer = Completer<String>();
    await controller.check();
    controller.setDialogVisible(true);
    final pending = controller.install();
    await Future<void>.delayed(Duration.zero);
    installed = 2339;
    trusted = false;
    installer!.complete('returned');
    await pending;
    expect(calls, contains('openInstaller'));
    expect(calls, isNot(contains('canInstall')));
    expect(controller.stage, UpdateStage.failed);
    expect(controller.message, contains('签名'));
  });

  test('外部安装交接因失去前台失败，不允许通过备用安装申请权限', () async {
    installerError = 'foreground';
    cached = true;
    await checkAndInstall();
    await controller.installFallback();
    expect(controller.stage, UpdateStage.ready);
    expectNoCalls(['canInstall', 'openSettings', 'stageInstall']);
  });

  test('交给安装器前发现安装包被改动，禁止转入备用安装', () async {
    cached = true;
    verificationError = 'hash';
    await checkAndInstall();
    expect(controller.stage, UpdateStage.failed);
    expect(calls, contains('discard'));
    expectNoCalls(['openInstaller', 'canInstall', 'stageInstall']);
  });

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

  for (final code in ['storage', 'invalid']) {
    test('同版安装包复核出错后不再报告已就绪，可重新下载 $code', () async {
      cached = true;
      await controller.check();
      expect(controller.stage, UpdateStage.ready);
      final build = controller.target!.build;
      cacheError = code;
      expect(await controller.check(), UpdateCheck.task);
      expect(controller.stage, UpdateStage.failed);
      expect(controller.received, 0);
      expect(controller.target?.build, build);
      expect(controller.resumedPermission, isFalse);
      controller.setDialogVisible(true);
      await controller.install();
      expect(calls, isNot(contains('prepareInstaller')));
      final pending = controller.startDownload();
      await Future<void>.delayed(Duration.zero);
      expect(controller.stage, UpdateStage.downloading);
      controller.cancelDownload();
      await pending;
    });
  }

  test('复核失败后仍可使用本次独立校验通过的通用包', () async {
    cached = true;
    await controller.check();
    expect(controller.target!.abi, 'arm64-v8a');
    cacheError = 'invalid';
    verifiedUniversal = true;
    await controller.check();
    expect(controller.stage, UpdateStage.ready);
    expect(controller.target!.abi, 'universal');
    expect(controller.received, controller.target!.bytes);
    expect(calls, isNot(contains('prepare')));
  });

  test('仅清单请求失败时保留原来已核验的安装包', () async {
    cached = true;
    await controller.check();
    final original = controller.target!;
    body = Uint8List.fromList(utf8.encode('{}'));
    await expectLater(controller.check(), throwsFormatException);
    expect(controller.stage, UpdateStage.ready);
    expect(controller.received, original.bytes);
    expect(controller.target, original);
    expect(cached, isTrue);
  });

  Future<void> deferAndCheckNewRelease(WidgetTester tester) async {
    await tester.mountAndSettle(app());
    await tester.tapAndSettle(inDialog(find.text('稍后安装')));
    body = newerRelease();
    await tester.tapAndSettle(find.text('检查更新'));
  }

  for (final result in ['cancelled', 'returned']) {
    testWidgets('旧安装包交给系统后返回，仍提示已查到的更高版本 $result', (tester) async {
      cached = true;
      outcome = result;
      await deferAndCheckNewRelease(tester);
      final notice = inDialog(find.textContaining('发现更新的构建 2339'));
      expect(notice, findsOneWidget);
      await tester.tapAndSettle(inDialog(find.text('安装')));
      expect(controller.target?.build, 2338);
      expect(calls, isNot(contains('discard')));
      expect(notice, findsOneWidget);
      if (result == 'returned') {
        expect(inDialog(find.textContaining('尚未检测到新版本安装完成')), findsOneWidget);
      }
      await tester.tapAndSettle(inDialog(find.text('删除安装包')));
      expect(controller.target?.build, 2339);
      expect(notice, findsNothing);
      expect(inDialog(find.text('下载更新')), findsOneWidget);
      expect(calls, isNot(contains('prepare')));
    });
  }

  for (final step in ['failed', 'installer_unavailable', 'permission']) {
    testWidgets('旧包进入备用安装或授权页仍能主动改选新版 $step', (tester) async {
      cached = true;
      outcome = 'failed';
      if (step == 'installer_unavailable') installerError = step;
      await deferAndCheckNewRelease(tester);
      await tester.tapAndSettle(inDialog(find.text('安装')));
      expect(controller.stage, UpdateStage.fallback);
      if (step == 'permission') {
        await tester.tapAndSettle(inDialog(find.text('使用备用安装')));
        expect(controller.stage, UpdateStage.permission);
        expect(calls, isNot(contains('openSettings')));
        settingsUnavailable = true;
        await tester.tapAndSettle(inDialog(find.text('去设置')));
        expect(inDialog(find.textContaining('无法打开安装来源设置')), findsOneWidget);
      } else {
        expect(calls, isNot(contains('canInstall')));
      }
      final notice = inDialog(find.textContaining('发现更新的构建 2339'));
      expect(notice, findsOneWidget);
      expect(controller.target?.build, 2338);
      expect(calls, isNot(contains('discard')));
      expect(requests, 2);
      final remove = inDialog(find.widgetWithText(TextButton, '删除安装包'));
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      calls.clear();
      await tester.tapAndSettle(remove);
      expect(calls, ['discard']);
      expect(requests, 2);
      expect(controller.target?.build, 2339);
      expect(notice, findsNothing);
      expect(inDialog(find.text('下载更新')), findsOneWidget);
    });
  }

  testWidgets('旧包进入系统安装会话后不能用先前的删除操作切换新版', (tester) async {
    cached = true;
    allowed = true;
    outcome = 'failed';
    confirmationError = 'permission';
    await deferAndCheckNewRelease(tester);
    final remove = inDialog(find.widgetWithText(TextButton, '删除安装包'));
    expect(remove, findsOneWidget);
    final oldAction = tester.widget<TextButton>(remove).onPressed!;
    await tester.tapAndSettle(inDialog(find.text('安装')));
    expect(remove, findsOneWidget);
    writing = Completer<void>();
    await tester.tap(inDialog(find.text('使用备用安装')));
    await tester.pump();
    expect(controller.stage, UpdateStage.preparing);
    expect(remove, findsNothing);
    oldAction();
    writing!.complete();
    await tester.pumpAndSettle();
    expect(controller.stage, UpdateStage.confirm);
    expect(remove, findsNothing);
    expect(inDialog(find.textContaining('发现更新的构建')), findsNothing);
    oldAction();
    await tester.pumpAndSettle();
    state = 'waiting';
    await controller.refreshInstall();
    await tester.pump();
    expect(controller.stage, UpdateStage.waiting);
    expect(controller.canAbandon, isFalse);
    expect(remove, findsNothing);
    oldAction();
    controller.setForeground(false);
    await tester.pump();
    expect(controller.target?.build, 2338);
    expectNoCalls(['discard', 'abandon']);
    expect(calls.where((call) => call == 'submit'), hasLength(1));
    expect(requests, 2);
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

  Future<void> openFallback(WidgetTester tester) async {
    await tester.mountAndSettle(app());
    await tester.tapAndSettle(find.text('安装'));
    await tester.tapAndSettle(find.text('使用备用安装'));
  }

  testWidgets('系统无法打开来源设置，保留官方发布页和重试入口', (tester) async {
    settingsUnavailable = true;
    cached = true;
    outcome = 'failed';
    await openFallback(tester);
    await tester.tapAndSettle(find.text('去设置'));
    expect(find.textContaining('无法打开安装来源设置'), findsOneWidget);
    expect(inDialog(find.text('查看发布页')), findsOneWidget);
    expect(find.text('去设置'), findsOneWidget);
    expect(calls, isNot(contains('submit')));
  });

  testWidgets('大字号、深色与长日志下可滚动到更新选项并明确退出', (tester) async {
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
    await tester.mountAndSettle(app());
    expect(find.textContaining('说明文字第 0 条'), findsOneWidget);
    expect(find.textContaining('更多更改'), findsOneWidget);
    await tester.ensureVisible(find.text('下载更新'));
    await tester.pumpAndSettle();
    expect(find.text('下载更新').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsOneWidget);
    await tester.ensureVisible(find.text('暂不更新'));
    await tester.tapAndSettle(find.text('暂不更新'));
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

  testWidgets('备用安装授权被撤回后返回应用，撤下已允许提示并保留安装包', (tester) async {
    cached = true;
    installerError = 'installer_unavailable';
    await openFallback(tester);
    controller.setForeground(false);
    allowed = true;
    controller.setForeground(true);
    await tester.pumpAndSettle();
    expect(find.textContaining('已允许此来源'), findsOneWidget);
    controller.setForeground(false);
    allowed = false;
    controller.setForeground(true);
    await tester.pumpAndSettle();
    expect(find.textContaining('已允许此来源'), findsNothing);
    expect(find.text('去设置'), findsOneWidget);
    expect(controller.resumedPermission, isFalse);
    expect(cached, isTrue);
    expectNoCalls(['openSettings', 'stageInstall', 'submit']);
  });

  Future<void> grantFallbackPermission() async {
    await controller.installFallback();
    controller.setForeground(false);
    allowed = true;
    controller.setForeground(true);
    await Future<void>.delayed(Duration.zero);
    expect(controller.resumedPermission, isTrue);
  }

  test('继续备用安装时授权查询失败，撤下已授权提示并可重试', () async {
    cached = true;
    installerError = 'installer_unavailable';
    await checkAndInstall();
    await grantFallbackPermission();
    final query = permissionResponse = Completer<bool>();
    final install = controller.installFallback();
    await Future<void>.delayed(Duration.zero);
    query.completeError(PlatformException(code: 'unavailable'));
    await install;
    expect(controller.stage, UpdateStage.fallback);
    expect(controller.resumedPermission, isFalse);
    expect(controller.message, contains('暂时无法核对'));
    expectNoCalls(['stageInstall', 'submit']);
    expect(cached, isTrue);
    permissionResponse = null;
    allowed = false;
    await controller.installFallback();
    expect(controller.stage, UpdateStage.permission);
  });

  test('备用安装重新核对来源授权失败，不宣称仍已授权或自动提交', () async {
    cached = true;
    installerError = 'installer_unavailable';
    await checkAndInstall();
    await grantFallbackPermission();
    controller.setForeground(false);
    final failed = permissionResponse = Completer<bool>();
    controller.setForeground(true);
    await Future<void>.delayed(Duration.zero);
    failed.completeError(PlatformException(code: 'unavailable'));
    await Future<void>.delayed(Duration.zero);
    expect(controller.stage, UpdateStage.fallback);
    expect(controller.resumedPermission, isFalse);
    expect(controller.message, contains('暂时无法核对'));
    expect(cached, isTrue);
    expectNoCalls(['stageInstall', 'submit']);
  });

  for (final lateError in [false, true]) {
    test('再次回前台后，先前的安装授权回包不覆盖较新的状态 lateError=$lateError', () async {
      cached = true;
      installerError = 'installer_unavailable';
      await checkAndInstall();
      await controller.installFallback();
      expect(controller.stage, UpdateStage.permission);
      controller.setForeground(false);
      final earlier = permissionResponse = Completer<bool>();
      controller.setForeground(true);
      await Future<void>.delayed(Duration.zero);
      controller.setForeground(false);
      permissionResponse = null;
      allowed = false;
      controller.setForeground(true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.message, contains('尚未允许'));
      if (lateError) {
        earlier.completeError(PlatformException(code: 'permission'));
      } else {
        earlier.complete(true);
      }
      await Future<void>.delayed(Duration.zero);
      expect(controller.stage, UpdateStage.permission);
      expect(controller.resumedPermission, isFalse);
      expect(controller.message, contains('尚未允许'));
      expectNoCalls(['stageInstall', 'submit']);
    });
  }

  testWidgets('首次从来源设置返回却无法核对权限时，可在应用内重试核对', (tester) async {
    cached = true;
    installerError = 'installer_unavailable';
    await openFallback(tester);
    await tester.tapAndSettle(find.text('去设置'));
    controller.setForeground(false);
    final unavailable = permissionResponse = Completer<bool>();
    controller.setForeground(true);
    await tester.pump();
    unavailable.completeError(PlatformException(code: 'unavailable'));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂时无法核对安装来源权限'), findsOneWidget);
    expect(find.text('去设置'), findsNothing);
    expect(find.textContaining('已允许此来源'), findsNothing);
    expect(cached, isTrue);
    permissionResponse = null;
    allowed = false;
    await tester.tapAndSettle(inDialog(find.text('使用备用安装')));
    expect(find.text('去设置'), findsOneWidget);
    expect(calls.where((call) => call == 'canInstall'), hasLength(3));
    expect(calls.where((call) => call == 'openSettings'), hasLength(1));
    expectNoCalls(['stageInstall', 'submit']);
  });

  testWidgets('拒绝备用安装授权后不自动再次弹设置', (tester) async {
    cached = true;
    installerError = 'installer_unavailable';
    await openFallback(tester);
    expect(controller.stage, UpdateStage.permission);
    controller.setForeground(false);
    controller.setForeground(true);
    await tester.pumpAndSettle();
    expectNoCalls(['openSettings', 'submit', 'prepare']);
  });

  for (final failure in ['permission', 'session']) {
    testWidgets('备用安装确认页无法打开时可取消原会话，不会重复提交 $failure', (tester) async {
      prepareAuthorizedFallback();
      confirmationError = failure;
      await openFallback(tester);
      expect(controller.stage, UpdateStage.confirm);
      expect(calls.where((m) => m == 'confirm'), hasLength(1));
      expect(calls, isNot(contains('abandon')));
      expect(inDialog(find.text('继续安装')), findsOneWidget);
      final cancel = inDialog(find.text('取消本次安装'));
      expect(cancel, findsOneWidget);
      await tester.tapAndSettle(cancel);
      expect(controller.stage, UpdateStage.idle);
      expect(controller.hasSession, isFalse);
      expect(calls.where((m) => m == 'abandon'), hasLength(1));
      expect(calls.where((m) => m == 'submit'), hasLength(1));
      expectNoCalls(['openSettings', 'discard']);
    });
  }

  testWidgets('已有未结束的系统安装任务时，离线点检查更新也能处理原会话', (tester) async {
    state = 'lost';
    body = Uint8List.fromList(utf8.encode('<html lang="en">offline</html>'));
    await tester.mountAndSettle(app());
    expect(find.text('查看状态'), findsOneWidget);
    await tester.tapAndSettle(find.text('检查更新'));
    expect(inDialog(find.text('取消本次安装')), findsOneWidget);
    expect(find.textContaining('检查更新失败'), findsNothing);
    expect(requests, 0);
    expectNoCalls(['submit', 'confirm']);
    await tester.tapAndSettle(inDialog(find.text('取消本次安装')));
    expect(controller.hasSession, isFalse);
    expect(calls.where((call) => call == 'abandon'), hasLength(1));
    await tester.tapAndSettle(inDialog(find.text('关闭')));
    body = sample;
    await tester.tapAndSettle(find.text('检查更新'));
    expect(inDialog(find.text('下载更新')), findsOneWidget);
    expect(requests, 1);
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

  testWidgets('手动删除就绪安装包失败后保留删除选择并支持重试', (tester) async {
    cached = true;
    discardFails = true;
    await tester.mountAndSettle(app());
    await tester.tapAndSettle(inDialog(find.text('删除安装包')));
    expect(cached, isTrue);
    expect(inDialog(find.text('安装包待删除')), findsOneWidget);
    expect(inDialog(find.textContaining('未能删除安装包')), findsOneWidget);
    expect(inDialog(find.textContaining('下载已取消')), findsNothing);
    expect(inDialog(find.text('安装')), findsNothing);
    await controller.install();
    expect(calls, isNot(contains('prepareInstaller')));
    await tester.tapAndSettle(inDialog(find.text('关闭')));
    body = newerRelease();
    await tester.tapAndSettle(find.text('检查更新'));
    expect(controller.target!.build, 2338);
    final retry = inDialog(find.text('重试删除'));
    await tester.tapAndSettle(retry);
    expect(inDialog(find.textContaining('下载已取消')), findsNothing);
    expect(inDialog(find.textContaining('未能删除安装包')), findsOneWidget);
    discardFails = false;
    await tester.tapAndSettle(retry);
    expect(cached, isFalse);
    expect(controller.stage, UpdateStage.available);
    expect(controller.target!.build, 2339);
    expect(inDialog(find.text('下载更新')), findsOneWidget);
    expect(calls.where((call) => call == 'discard'), hasLength(3));
  });

  testWidgets('取消校验后安装包删除失败，保留重试删除且不恢复安装', (tester) async {
    await tester.mountAndSettle(app());
    await tester.tap(find.text('下载更新'));
    await tester.pump();
    transfer.done.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(controller.stage, UpdateStage.verifying);
    await tester.tap(find.text('取消下载'));
    cached = true;
    discardFails = true;
    verified.complete();
    await tester.pumpAndSettle();
    expect(cached, isTrue);
    expect(calls, contains('discard'));
    expect(inDialog(find.textContaining('未能删除')), findsOneWidget);
    expect(inDialog(find.text('下载更新')), findsNothing);
    await tester.tapAndSettle(inDialog(find.text('关闭')));
    await tester.tapAndSettle(find.text('检查更新'));
    expect(inDialog(find.text('更新已就绪')), findsNothing);
    expect(inDialog(find.text('安装')), findsNothing);
    await controller.install();
    expect(calls, isNot(contains('prepareInstaller')));
    final retry = inDialog(find.text('重试删除'));
    await tester.tapAndSettle(retry);
    expect(inDialog(find.textContaining('未能删除')), findsOneWidget);
    body = newerRelease();
    expect(await controller.check(), UpdateCheck.task);
    await tester.pumpAndSettle();
    expect(controller.target!.build, 2338);
    discardFails = false;
    await tester.tapAndSettle(retry);
    expect(cached, isFalse);
    expect(controller.received, 0);
    expect(controller.stage, UpdateStage.available);
    expect(controller.target!.build, 2339);
    expect(inDialog(find.text('下载更新')), findsOneWidget);
    expect(calls.where((call) => call == 'prepare'), hasLength(1));
    expect(calls, isNot(contains('submit')));
  });

  for (final (code, detail) in [
    ('hash', '校验失败'),
    ('certificate_unavailable', '未能读取签名证书'),
    ('multiple_signers', '多个签名'),
    ('installed_signer', '当前应用签名'),
    ('signer', '下载的安装包签名'),
    ('package_name', '包名不匹配'),
  ]) {
    test('下载完成后提示$detail，丢弃文件且无法请求安装', () async {
      await controller.check();
      final download = controller.startDownload();
      await Future<void>.delayed(Duration.zero);
      transfer.done.complete();
      await Future<void>.delayed(Duration.zero);
      expect(controller.stage, UpdateStage.verifying);
      verified.completeError(PlatformException(code: code));
      await download;
      expect(controller.stage, UpdateStage.failed);
      expect(controller.message, contains(detail));
      await controller.install();
      expectNoCalls(['openInstaller', 'submit']);
      expect(calls, contains('cancelDownload'));
    });
  }
}
