import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/reference_update_tile.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';

void main() {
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
      Future<void> show() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ReferenceUpdateTile(updates: updates)),
        ),
      );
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
      final gate = Completer<void>();
      final updates = ReferenceUpdateCoordinator((_) async {
        await gate.future;
        return VisualUpdateResult.upToDate;
      });
      addTearDown(updates.dispose);
      final navigator = GlobalKey<NavigatorState>();
      Future<void> show() => tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: Scaffold(body: ReferenceUpdateTile(updates: updates)),
        ),
      );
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
    final gate = Completer<void>();
    final updates = ReferenceUpdateCoordinator((_) async {
      await gate.future;
      return VisualUpdateResult.updated;
    });
    addTearDown(updates.dispose);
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
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(result.hitTestable(), findsOneWidget);
    expect(updates.pendingManualCheck, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(updates.pendingAutomaticReport, isNull);
  });

  testWidgets('单独的启动检查不变成手动检查或被新设置页认领', (tester) async {
    final gate = Completer<void>();
    final updates = ReferenceUpdateCoordinator((_) async {
      await gate.future;
      return VisualUpdateResult.updated;
    });
    addTearDown(updates.dispose);
    final startup = updates.checkAtStartup();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ReferenceUpdateTile(updates: updates)),
      ),
    );
    expect(find.textContaining('手动检查 TU'), findsOneWidget);
    expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNotNull);
    gate.complete();
    await tester.pumpAndSettle();
    await startup;
    expect(updates.pendingAutomaticReport, hasLength(4));
    expect(updates.pendingManualCheck, isNull);
  });
}
