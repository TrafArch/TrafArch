import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/features/updates/update_channel_resolver.dart';
import 'package:transit_card_analyzer/features/updates/update_prompt.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';
import 'package:transit_card_analyzer/platform/updates/android_update_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('transit_card_analyzer/updates');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late UpdateChannelResolver resolver;
  late List<String> calls, messages;
  late int requests;
  late String identity, outcome;
  Completer<void>? reading;
  bool visible = true;

  setUp(() {
    calls = [];
    messages = [];
    requests = 0;
    visible = true;
    reading = null;
    identity = 'googlePlay';
    outcome = 'store';
    resolver = UpdateChannelResolver(AndroidUpdatePlatform());
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'device') {
        await reading?.future;
        if (identity == 'error') {
          throw PlatformException(code: 'certificate_unavailable');
        }
        return {
          'distributionChannel': identity,
          'trusted': identity == 'direct',
          'build': 42,
          'sdk': 34,
          'version': '2',
          'abis': ['arm64-v8a'],
        };
      }
      if (call.method == 'openPlayStoreDetails') {
        if (outcome == 'error') throw PlatformException(code: 'unavailable');
        return outcome;
      }
      throw StateError(call.method);
    });
  });
  tearDown(() {
    resolver.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Widget app({
    String url = 'https://example.org/latest.json',
    ReferenceUpdateCoordinator? references,
  }) {
    final service = UpdateService(
      currentBuild: 42,
      manifestUrl: url,
      fetch: (_, _) async {
        requests++;
        throw StateError('unexpected fetch');
      },
    );
    return MaterialApp(
      home: UpdatePrompt(
        resolver: resolver,
        service: service,
        referenceUpdates: references,
        checkReferenceUpdates: () async {
          await references?.checkAtStartup();
        },
        child: Scaffold(
          body: UpdateCheckButton(
            resolver: resolver,
            service: service,
            canPresent: () => visible,
            onFeedback: (message, _) => messages.add(message),
          ),
        ),
      ),
    );
  }

  for (final result in ['store', 'web', 'unavailable', 'error']) {
    testWidgets('Play 手动跳转 $result，不查询自定义源或回退 CNB', (tester) async {
      outcome = result;
      await tester.pumpWidget(
        app(url: result == 'store' ? '' : 'https://example.org/latest.json'),
      );
      await tester.pumpAndSettle();
      expect(calls, ['device']);
      expect(find.text('通过 Google Play 商店更新'), findsOneWidget);
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      if (result == 'store' || result == 'web') {
        await tester.tap(find.text('检查更新'));
        await tester.pumpAndSettle();
        expect(messages, isEmpty);
      } else {
        expect(messages, ['无法打开 Google Play 商店，请稍后重试']);
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('查看发布页'), findsNothing);
      expect(calls, ['device', 'openPlayStoreDetails']);
      expect(requests, 0);
    });
  }

  testWidgets('等待签名时离开设置不跳转，并发读取仅一次', (tester) async {
    reading = Completer<void>();
    await tester.pumpWidget(app());
    await tester.tap(find.text('检查更新'));
    visible = false;
    reading!.complete();
    await tester.pumpAndSettle();
    expect(calls, ['device']);
    expect(requests, 0);
  });

  testWidgets('签名读取失败后主动重试可进入 Play', (tester) async {
    identity = 'error';
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.textContaining('点击重试'), findsOneWidget);
    identity = 'googlePlay';
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(calls, ['device', 'device', 'openPlayStoreDetails']);
    expect(requests, 0);
  });

  for (final value in ['googlePlay', 'unknown', 'error']) {
    testWidgets('$value 不阻塞交通资料提示', (tester) async {
      identity = value;
      final references = ReferenceUpdateCoordinator(
        (_) async => VisualUpdateResult.updated,
      );
      addTearDown(references.dispose);
      await tester.pumpWidget(app(references: references));
      await tester.pumpAndSettle();
      expect(find.text('交通资料已更新'), findsOneWidget);
      await tester.tap(find.text('知道了'));
      await tester.pumpAndSettle();
      if (value == 'unknown') {
        await tester.tap(find.text('检查更新'));
        await tester.pumpAndSettle();
        expect(messages.single, contains('签名不受支持'));
      }
      expect(calls, ['device']);
      expect(requests, 0);
    });
  }
}
