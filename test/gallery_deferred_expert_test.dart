import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'qingdao_cu_wallet_regression_test.dart' show qingdaoMetroReplay;
import 'support/gallery_async.dart';
import 'support/gallery_scroll.dart';
import 'support/test_database.dart';

class _Replay implements NfcChannel {
  final _respond = qingdaoMetroReplay(withExitClock: true);

  @override
  Future<NfcScanResult> scanOnce() async => NfcScanResult(
    uid: '01020304',
    technologies: const ['IsoDep'],
    isoDepConnected: true,
    timestamp: DateTime(2026, 11, 21),
  );

  @override
  Future<void> stopScan() async {}

  @override
  Future<List<int>> transceive(List<int> apdu) => _respond(apdu);
}

class _ObservedBytes extends ListBase<int> {
  _ObservedBytes(this._data);
  final List<int> _data;
  int reads = 0;

  @override
  int get length => _data.length;

  @override
  set length(int value) => throw UnsupportedError('read only');

  @override
  int operator [](int index) {
    reads++;
    return _data[index];
  }

  @override
  void operator []=(int index, int value) =>
      throw UnsupportedError('read only');
}

class _ExpertApp extends AppDependencies {
  _ExpertApp()
    : super(
        database: testDatabase(),
        bundle: MissingTestAssets(),
        channel: _Replay(),
        logger: AppLogger(store: MemoryLogStore()),
        settingsStore: MemorySettingsStore(),
      );

  final terminals = <String?>[];
  final cycle = _ObservedBytes([0xCA, 0xFE]);
  String station = '测试站';

  @override
  List<TUnionProcessRecord> get transitProcessRecords => [
    TUnionProcessRecord(
      sfi: 0x1E,
      recordNumber: 1,
      recordName: '循环记录 1',
      raw: cycle,
    ),
  ];

  @override
  String? resolveCuStationName(
    String? terminalNumber, {
    String? cityCode,
    int? decodedCarrierType,
    DateTime? transactionTime,
    bool busLookupEnabled = false,
  }) {
    terminals.add(terminalNumber);
    return '$station $terminalNumber';
  }
}

Future<void> _toggle(WidgetTester tester, String title) async {
  final header = find.text(title);
  await tester.scrollUntilVisible(
    header,
    250,
    scrollable: galleryVerticalScroll(),
  );
  await tester.ensureVisible(header);
  await tester.pumpAndSettle();
  await tester.tap(header);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('收起的 CU 明细不查站，展开时只查对应记录，收起后停止查站', (tester) async {
    final app = _ExpertApp();
    addTearDown(app.dispose);
    await tester.runAsync(() async {
      await app.init();
      await app.scanOnceForGallery();
    });
    await tester.pumpWidget(GalleryApp(liveApp: app));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('nav-expert')));
    await pumpUntilGalleryReady(
      tester,
      () => find.text('交通数据解析').evaluate().isNotEmpty,
      '读取后可查看交通数据',
    );
    await tester.pumpAndSettle();
    app.terminals.clear();
    app.cycle.reads = 0;
    await tester.tap(find.text('交通数据解析'));
    await tester.pumpAndSettle();
    expect(find.text('交通应用信息'), findsOneWidget);
    expect((app.terminals.length, app.cycle.reads), (0, 0));

    const first = '电子钱包本地消费交易明细 · 0x18 · 记录 1';
    await _toggle(tester, first);
    expect(app.terminals.toSet(), {'123456780001'});
    expect(find.text('测试站 123456780001'), findsOneWidget);
    expect(app.cycle.reads, 0);
    app.terminals.clear();
    await _toggle(tester, first);
    expect(find.text('测试站 123456780001'), findsNothing);
    await _toggle(tester, '0x1E · 循环记录（1 条）');
    expect(app.terminals, isEmpty);
    expect(app.cycle.reads, greaterThan(0));
    expect(find.text('CA FE'), findsOneWidget);
    app.station = '更新站';
    await _toggle(tester, first);
    expect(app.terminals.toSet(), {'123456780001'});
    expect(find.text('更新站 123456780001'), findsOneWidget);
    expect(find.text('测试站 123456780001'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('乘车码证书与原文各自按需读取，退出时保留内容直至动画结束', (tester) async {
    final certificate = _ObservedBytes(List.filled(117, 0x34));
    final raw = _ObservedBytes([0x80, 0x01, 0xA4]);
    final controller = GalleryController(GalleryData.live());
    addTearDown(controller.dispose);
    controller.qr.result = {
      'generation': 1700000000,
      'certificate': certificate,
      'userKey': List.filled(33, 0x12),
      'custom': [1, 2, 3],
      'raw': raw,
    };
    controller.navigate(GalleryPage.qr);
    await tester.pumpWidget(GalleryApp(controller: controller));
    await tester.pumpAndSettle();
    expect(find.text('乘车码解析成功'), findsOneWidget);
    expect((certificate.reads, raw.reads), (0, 0));
    const title = '二维码原始数据（3 字节）';
    await _toggle(tester, title);
    expect(raw.reads, greaterThan(0));
    expect(certificate.reads, 0);
    expect(find.text('80 01 A4'), findsOneWidget);
    raw.reads = 0;
    await tester.tap(find.text(title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('80 01 A4'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('80 01 A4'), findsNothing);
    await _toggle(tester, '发卡机构公钥证书（117 字节）');
    expect(certificate.reads, greaterThan(0));
    expect(find.text('证书序列号'), findsOneWidget);
    expect(raw.reads, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
