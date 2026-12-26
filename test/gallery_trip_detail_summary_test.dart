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

  Future<void> openTrip(
    WidgetTester tester,
    GalleryRecord trip, {
    Size size = const Size(1000, 892),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    controller.hasRead = true;
    controller.navigate(GalleryPage.trips);
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pumpAndSettle();
    controller.showOverlay(GalleryOverlay.trip, trip: trip);
    await tester.pumpAndSettle();
  }

  testWidgets('宽屏行程详情恢复顶部摘要和路线卡片', (tester) async {
    final trip = <String, dynamic>{
      ...controller.trips.first,
      'kind': 'rail',
      'mode': '城市轨道交通',
      'city': '上海',
      'amount': '-¥4.00',
      'entryTime': '08:07',
      'exitTime': '08:42',
      'entryStation': '徐家汇',
      'exitStation': '陆家嘴',
      'oneWay': false,
    };
    await openTrip(tester, trip);

    final surface = find.byKey(const ValueKey('gallery-modal-surface'));
    for (final value in ['城市轨道交通', '上海', '-¥4.00']) {
      expect(
        find.descendant(of: surface, matching: find.text(value)),
        findsWidgets,
      );
    }
    for (final value in ['进站', '出站', '徐家汇', '陆家嘴', '08:07', '08:42']) {
      expect(
        find.descendant(of: surface, matching: find.text(value)),
        findsOneWidget,
      );
    }
    expect(
      find.descendant(
        of: surface,
        matching: find.byKey(const ValueKey('trip-endpoints')),
      ),
      findsOneWidget,
    );
  });

  testWidgets('详情隐藏 0x1E 过程记录终端并保留其他来源终端', (tester) async {
    final trip = <String, dynamic>{
      ...controller.trips.first,
      'sources': const ['0x1E 过程记录', '0x18'],
      'terminalNumbers': const <(String, String?, String)>[
        ('0x1E 过程记录', '进站', '1E-ENTRY'),
        ('0x18', '进站', '18-ENTRY'),
      ],
    };
    await openTrip(tester, trip, size: const Size(412, 892));

    expect(find.text('1E-ENTRY'), findsNothing);
    expect(find.text('0x1E 过程记录 · 进站'), findsNothing);
    expect(find.text('18-ENTRY'), findsOneWidget);
    expect(find.text('0x18 · 进站'), findsOneWidget);
  });
}
