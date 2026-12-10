import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/updates/update_prompt.dart';
import 'package:transit_card_analyzer/features/updates/update_service.dart';

void main() {
  testWidgets('连续打开下载及等待时关闭弹窗均不会多退一页', (t) async {
    var launches = 0;
    final opened = Completer<bool>();
    final manifest = UpdateManifest.fromJson({
      'format_version': 1,
      'app': {
        'version': '2',
        'build': 2,
        'notes': 'notes',
        'download_url': 'https://example.org/release',
      },
    });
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
