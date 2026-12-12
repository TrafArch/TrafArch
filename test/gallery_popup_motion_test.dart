import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';

void main() {
  late GalleryController controller;

  setUp(() {
    controller = GalleryController(
      GalleryData(
        jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
            as GalleryRecord,
      ),
    );
  });

  tearDown(() => controller.dispose());

  final surface = find.byKey(const ValueKey('gallery-modal-surface'));
  final reveal = find.byKey(const ValueKey('gallery-confirmation-viewport'));

  Future<void> openCardOverlay(WidgetTester tester, String action) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    controller.navigate(GalleryPage.cards);
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wallet-card-suica')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Suica 管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await tester.pump();
  }

  testWidgets('重命名与删除共用居中揭示，菜单与半模态不套用', (tester) async {
    await openCardOverlay(tester, '重命名');
    await tester.pump(const Duration(milliseconds: 0));
    expect(reveal, findsOneWidget);
    final early = tester.getRect(surface).height;
    await tester.pump(const Duration(milliseconds: 90));
    final middle = tester.getRect(surface).height;
    await tester.pumpAndSettle();
    final settled = tester.getRect(surface).height;
    expect(early, lessThan(settled));
    expect(middle, lessThanOrEqualTo(settled));
    controller.back();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Suica 管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除本卡'));
    await tester.pump();
    expect(reveal, findsOneWidget);
    final deleteEarly = tester.getRect(surface).height;
    await tester.pumpAndSettle();
    expect(deleteEarly, lessThan(tester.getRect(surface).height));
    controller.back();
    await tester.pumpAndSettle();

    // 锚点菜单不属于居中弹窗，不套用该揭示。
    await tester.tap(find.byTooltip('Suica 管理'));
    await tester.pumpAndSettle();
    expect(reveal, findsNothing);
    controller.back();
    await tester.pumpAndSettle();
  });
}
