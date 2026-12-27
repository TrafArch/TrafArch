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

  for (final source in ['0x1E 过程记录', '0x1A 轨道记录']) {
    testWidgets('只有 $source 时不把省略的终端显示成未记录', (tester) async {
      await openTrip(tester, {
        ...controller.trips.first,
        'source': source,
        'sources': [source],
        if (source == '0x1E 过程记录')
          'processEvidence':
              const <(String, String?, String, String?, String?)>[
                ('0x1E 过程记录', '进站', 'EP进站', '0008', '0036'),
              ]
        else
          'applicationEvidence': const <(String, String)>[('入站线路号', '0008')],
      });
      expect(find.text('0008'), findsOneWidget);
      expect(find.text('终端编号'), findsNothing);
    });
  }

  testWidgets('钱包缺失终端时保留未记录提示，不显示同趟过程终端', (tester) async {
    await openTrip(tester, {
      ...controller.trips.first,
      'sources': const ['0x18 交易明细', '0x1E 过程记录'],
      'terminalNumbers': const <(String, String?, String)>[
        ('0x1E 过程记录', '进站', '1E-ENTRY'),
      ],
    });
    expect(find.text('1E-ENTRY'), findsNothing);
    expect(find.text('终端编号'), findsOneWidget);
    final row = find
        .ancestor(of: find.text('终端编号'), matching: find.byType(Row))
        .first;
    expect(
      find.descendant(of: row, matching: find.text('未记录')),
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
