import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/reference_update_tile.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';

void main() {
  (Completer<void>, ReferenceUpdateCoordinator) delayedUpdates(
    VisualUpdateResult result,
  ) {
    final gate = Completer<void>();
    final updates = ReferenceUpdateCoordinator((_) async {
      await gate.future;
      return result;
    });
    addTearDown(updates.dispose);
    return (gate, updates);
  }

  Widget settings(
    ReferenceUpdateCoordinator updates, {
    GlobalKey<NavigatorState>? navigator,
    ValueChanged<String>? copy,
  }) => MaterialApp(
    navigatorKey: navigator,
    home: Scaffold(
      body: ReferenceUpdateTile(updates: updates, onCopyDiagnostics: copy),
    ),
  );

  testWidgets('看过手动结果后重进只提供上次诊断，不重放旧结果也不额外联网', (tester) async {
    final copied = <String>[];
    var calls = 0;
    final updates = ReferenceUpdateCoordinator((stream) async {
      if (++calls == 1) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException('private', statusCode: 403),
        );
      }
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    Future<void> reopen() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(settings(updates, copy: copied.add));
      await tester.pumpAndSettle();
    }

    final title = find.text('检查交通资料更新');
    await reopen();
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.textContaining('403'), findsOneWidget);
    expect(updates.pendingManualCheck, isNull);
    final first = updates.diagnostics;
    await reopen();
    expect(find.textContaining('403'), findsNothing);
    expect(copied, isEmpty);
    await tester.tap(find.text('复制上次更新诊断'));
    await tester.pumpAndSettle();
    expect(copied, [first]);
    expect(calls, 4);
    for (var i = 0; i < 2; i++) {
      await tester.tap(title);
      await tester.pumpAndSettle();
    }
    await reopen();
    expect(find.textContaining('更新诊断'), findsNothing);
    expect(updates.diagnostics, isNull);
  });

  testWidgets('本地准备失败不访问网络，设置页解释原因，下次检查可恢复', (tester) async {
    var attempts = 0;
    var requests = 0;
    final updates = ReferenceUpdateCoordinator(
      (_) async {
        requests++;
        return VisualUpdateResult.upToDate;
      },
      prepare: () async {
        if (++attempts < 3) throw StateError('private/path');
      },
    );
    addTearDown(updates.dispose);
    await tester.pumpWidget(settings(updates, copy: (_) {}));
    await updates.checkAtStartup();
    await tester.pumpAndSettle();
    expect(updates.pendingAutomaticReport, isNull);
    expect(find.textContaining('更新诊断'), findsNothing);
    final title = find.text('检查交通资料更新');
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.textContaining('本地资料准备失败'), findsOneWidget);
    expect(find.textContaining('保留现有资料'), findsNothing);
    expect(find.text('复制更新诊断'), findsOneWidget);
    final diagnostics = updates.diagnostics!;
    expect(diagnostics, isNot(contains('private')));
    final last = jsonDecode(diagnostics)['rounds'].last;
    expect(last['failures'].single['stage'], 'prepare');
    expect(last['results']['tu']['available'], isNull);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(requests, 4);
    expect(find.textContaining('TU：已是最新'), findsOneWidget);
  });

  testWidgets('接续启动时显示当前项，退避期间重进仍补查一次并替换旧失败', (tester) async {
    final cu = Completer<void>();
    final calls = <String>[];
    final updates = ReferenceUpdateCoordinator((stream) async {
      calls.add(stream.wireName);
      if (calls.length == 1) {
        throw const VisualUpdateException(
          VisualUpdateFailure.gateway,
          stage: ReferenceRequestStage.manifest,
          gateway: ReferenceGatewayException('private', statusCode: 502),
        );
      }
      if (stream == ReferenceUpdateStream.cu) await cu.future;
      return VisualUpdateResult.upToDate;
    });
    addTearDown(updates.dispose);
    final startup = updates.checkAtStartup();
    await tester.pumpWidget(settings(updates));
    await tester.pump();
    expect(calls, ['tu', 'cu']);
    await tester.tap(find.text('检查交通资料更新'));
    await tester.pump();
    expect(find.text('正在接续启动检查 · CU…'), findsOneWidget);
    cu.complete();
    await tester.pump();
    expect(find.text('正在补查 TU…'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(settings(updates));
    await tester.pump();
    expect(find.text('正在补查 TU…'), findsOneWidget);
    await tester.pumpAndSettle();
    await startup;
    expect(calls, ['tu', 'cu', 'visuals', 'bus-tu', 'tu']);
    expect(find.textContaining('TU：已是最新'), findsOneWidget);
    expect(find.textContaining('502'), findsNothing);
    final round = jsonDecode(updates.diagnostics!)['rounds'].single;
    expect(round['source'], 'joinedStartup');
    expect(round['manualAtUtc'], isNotNull);
    expect(round['failures'].single['statusCode'], 502);
    expect(round['results']['tu']['retries'], 1);
    expect(updates.pendingManualCheck, isNull);
    expect(updates.pendingAutomaticReport, isNull);
  });

  testWidgets('大字号下四项失败仍可滚动到诊断按钮，复制不会重新检查', (tester) async {
    var calls = 0;
    final copies = <String>[];
    final updates = ReferenceUpdateCoordinator.withDetails((stream) async {
      calls++;
      throw const VisualUpdateException(
        VisualUpdateFailure.gateway,
        stage: ReferenceRequestStage.manifest,
        gateway: ReferenceGatewayException('private', statusCode: 429),
      );
    }, readCache: (_) async => (revision: 0, sha256: null, available: false));
    addTearDown(updates.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              height: 420,
              child: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: ListView(
                  children: [
                    ReferenceUpdateTile(
                      updates: updates,
                      onCopyDiagnostics: copies.add,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('检查交通资料更新'));
    await tester.pumpAndSettle();
    expect(find.textContaining('公交库：'), findsOneWidget);
    final copy = find.text('复制更新诊断');
    await tester.ensureVisible(copy);
    await tester.pumpAndSettle();
    expect(copy.hitTestable(), findsOneWidget);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(copies, hasLength(1));
    expect(calls, 4);
  });

  for (final finishAway in [false, true]) {
    testWidgets('手动检查交通资料离开再进入，延续同一轮进度和结果 离开时完成=$finishAway', (tester) async {
      final cu = Completer<void>();
      final calls = <ReferenceUpdateStream>[];
      final updates = ReferenceUpdateCoordinator((stream) async {
        calls.add(stream);
        if (stream == ReferenceUpdateStream.cu) {
          await cu.future;
          throw const VisualUpdateException(VisualUpdateFailure.gateway);
        }
        return VisualUpdateResult.upToDate;
      });
      addTearDown(updates.dispose);
      Future<void> show() => tester.pumpWidget(settings(updates));
      await show();
      await tester.tap(find.text('检查交通资料更新'));
      await tester.pump();
      expect(find.text('正在检查 CU…'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      if (finishAway) {
        cu.complete();
        await tester.pump();
      }
      await show();
      await tester.pump();
      if (!finishAway) {
        expect(find.text('正在检查 CU…'), findsOneWidget);
        expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
        cu.complete();
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('TU：已是最新'), findsOneWidget);
      expect(find.textContaining('CU：更新服务暂不可用'), findsOneWidget);
      expect(find.textContaining('视觉库：已是最新'), findsOneWidget);
      expect(find.textContaining('公交库：已是最新'), findsOneWidget);
      expect(calls, unorderedEquals(ReferenceUpdateStream.values));
      expect(updates.pendingAutomaticReport, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await show();
      await tester.pumpAndSettle();
      expect(find.textContaining('手动检查 TU'), findsOneWidget);
      expect(calls, hasLength(4));
    });
  }

  for (final background in [false, true]) {
    testWidgets('手动检查在设置页被覆盖时完成，返回查看后不重复展示（后台=$background）', (tester) async {
      final (gate, updates) = delayedUpdates(VisualUpdateResult.upToDate);
      final navigator = GlobalKey<NavigatorState>();
      Future<void> show() =>
          tester.pumpWidget(settings(updates, navigator: navigator));
      await show();
      await tester.tap(find.text('检查交通资料更新'));
      await tester.pump();
      if (background) {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
      } else {
        unawaited(
          navigator.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('致谢')),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }
      gate.complete();
      await tester.pumpAndSettle();
      expect(updates.pendingManualCheck, isNotNull);
      if (background) {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      } else {
        navigator.currentState!.pop();
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('TU：已是最新'), findsOneWidget);
      expect(updates.pendingManualCheck, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await show();
      await tester.pumpAndSettle();
      expect(find.textContaining('手动检查 TU'), findsOneWidget);
    });
  }

  testWidgets('滚出设置列表可见区的交通资料结果要等滚回后才算查看', (tester) async {
    final (gate, updates) = delayedUpdates(VisualUpdateResult.updated);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final startup = updates.checkAtStartup();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            controller: scroll,
            children: [
              Column(
                children: [
                  ReferenceUpdateTile(updates: updates),
                  const SizedBox(height: 1200),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('检查交通资料更新'));
    await tester.pump();
    scroll.jumpTo(500);
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();
    await startup;
    final result = find.textContaining('TU：已更新');
    expect(result, findsOneWidget);
    expect(result.hitTestable(), findsNothing);
    expect(updates.pendingManualCheck, isNotNull);
    // A sliver can expose the bottom padding of the last line before any
    // actual text is visible. This must not consume the user's report.
    scroll.jumpTo(scroll.offset + tester.getBottomLeft(result).dy - 1);
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(result).dy, closeTo(1, 0.1));
    expect(updates.pendingManualCheck, isNotNull);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(result.hitTestable(), findsOneWidget);
    expect(updates.pendingManualCheck, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(updates.pendingAutomaticReport, isNull);
  });

  testWidgets('单独的启动检查不变成手动检查或被新设置页认领', (tester) async {
    final (gate, updates) = delayedUpdates(VisualUpdateResult.updated);
    final startup = updates.checkAtStartup();
    await tester.pumpWidget(settings(updates));
    expect(find.textContaining('手动检查 TU'), findsOneWidget);
    expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNotNull);
    gate.complete();
    await tester.pumpAndSettle();
    await startup;
    expect(updates.pendingAutomaticReport, hasLength(4));
    expect(updates.pendingManualCheck, isNull);
  });
}
