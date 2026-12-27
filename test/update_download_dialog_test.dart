import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/updates/update_prompt.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';

void main() {
  final manifest = UpdateManifest.fromJson({
    'format_version': 1,
    'app': {
      'version': '2',
      'build': 2,
      'notes': 'notes',
      'download_url': 'https://example.org/release',
    },
  });

  for (final opened in [false, true]) {
    testWidgets('下载链接返回时弹窗被临时覆盖，返回后仍能重试 opened=$opened', (t) async {
      final pending = Completer<bool>();
      var launches = 0;
      await t.pumpWidget(const MaterialApp(home: Scaffold()));
      final home = t.element(find.byType(Scaffold));
      final route = showUpdateDialog(
        home,
        manifest,
        openUrl: (_) async => ++launches == 1 ? pending.future : true,
      );
      await t.pumpAndSettle();
      await t.tap(find.text('前往下载'));
      await t.pump();
      final overlay = showDialog<void>(
        context: home,
        builder: (context) => AlertDialog(
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('返回更新'),
            ),
          ],
        ),
      );
      await t.pumpAndSettle();
      pending.complete(opened);
      await t.pumpAndSettle();
      expect(launches, 1);
      expect(find.byType(SnackBar), findsNothing);
      await t.tap(find.text('返回更新'));
      await t.pumpAndSettle();
      await overlay;
      await t.tap(find.text('前往下载'));
      await t.pumpAndSettle();
      expect(launches, 2);
      expect(find.byType(AlertDialog), findsNothing);
      await route;
    });
  }

  testWidgets('连续打开下载及等待时关闭弹窗均不会多退一页', (t) async {
    var launches = 0;
    final opened = Completer<bool>();
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (home) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(home).push(
                MaterialPageRoute(
                  builder: (settings) => Scaffold(
                    body: TextButton(
                      onPressed: () => showUpdateDialog(
                        settings,
                        manifest,
                        openUrl: (_) {
                          launches++;
                          return opened.future;
                        },
                      ),
                      child: const Text('检查'),
                    ),
                  ),
                ),
              ),
              child: const Text('设置'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('设置'));
    await t.pumpAndSettle();
    await t.tap(find.text('检查'));
    await t.pumpAndSettle();
    await t.tap(find.text('前往下载'));
    await t.tap(find.text('前往下载'));
    expect(launches, 1);
    await t.tap(find.text('暂不更新'));
    await t.pump();
    opened.complete(true);
    await t.pumpAndSettle();
    expect(find.text('检查'), findsOneWidget);
  });
}
