import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/gallery_async.dart';
import 'support/test_database.dart';

class _IdleNfc implements NfcChannel {
  @override
  Future<NfcScanResult?> scanOnce() async => null;

  @override
  Future<void> stopScan() async {}

  @override
  Future<List<int>> transceive(List<int> apdu) async => const [0x6A, 0x82];
}

void main() {
  Future<AppDependencies> boot(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final nfc = _IdleNfc();
    final app = AppDependencies(
      database: testDatabase(),
      bundle: MissingTestAssets(),
      channel: nfc,
      nfcAdapterStates: Stream.value(NfcAdapterState.unavailable),
      felicaReaderSupport: () async => false,
      logger: AppLogger(store: MemoryLogStore()),
      settingsStore: MemorySettingsStore(),
    );
    addTearDown(app.dispose);
    await tester.runAsync(app.init);
    final preferences = GalleryPreferences();
    addTearDown(preferences.dispose);
    await tester.pumpWidget(
      GalleryApp(
        liveApp: app,
        now: () => DateTime(2026, 12, 27, 12),
        preferences: preferences,
      ),
    );
    await tester.pumpAndSettle();
    return app;
  }

  Future<void> saveTrip(
    WidgetTester tester,
    AppDependencies app, {
    required String id,
    required int year,
    required int appTypeCode,
    required String cityCode,
    required String cityName,
  }) async {
    final snapshot = CardSessionSnapshot(
      context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
      cardCityCode: cityCode,
      recordProvenance: {
        'cycle[0]': {
          'capturedDisplay': {'cityName': cityName},
        },
      },
      processTrips: [
        TUnionTripRecord(
          typeCode: 6,
          appTypeCode: appTypeCode,
          cityCode: cityCode,
          terminalId: '0000000000000073',
          lineStationCode: '00010000000000',
          time: DateTime(year, 7, 12, 10, 34),
          amountFen: 100,
          balanceFen: 5000,
        ),
      ],
    );
    await tester.runAsync(
      () => app.cardRepository.saveIdentity(
        fingerprint: id,
        identity: CardArchiveIdentity(
          cardType: 'china_tunion',
          officialName: '来信测试卡$id',
        ),
        sessionDataJson: snapshot.encode(),
        readAt: DateTime(year, 7, 12, 11),
      ),
    );
  }

  testWidgets('2026 年度报告可打开来信并进入制卡', (tester) async {
    final app = await boot(tester);
    await tester.tap(find.byTooltip('年度总结'));
    await pumpUntilGalleryReady(
      tester,
      () => find.text('还没有已保存的行程').evaluate().isNotEmpty,
      '空卡包应先显示空态',
    );
    await saveTrip(
      tester,
      app,
      id: 'letter-2026',
      year: 2026,
      appTypeCode: 2,
      cityCode: '3100',
      cityName: '上海市',
    );
    await pumpUntilGalleryReady(
      tester,
      () => find.byKey(const ValueKey('annual-ticket')).evaluate().isNotEmpty,
      '2026 年报告应生成车票',
    );
    await pumpUntilGalleryReady(
      tester,
      () => find.text('打开来信').evaluate().isNotEmpty,
      '2026 年有行程时应露出年末来信入口',
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('annual-letter-open')),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('annual-letter-open')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.text('亲爱的朋友：'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('annual-letter-make-card')),
      300,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('annual-letter-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('annual-letter-make-card')));
    await tester.pumpAndSettle();
    expect(find.text('年度总结卡片'), findsOneWidget);
    expect(find.text('保存图片'), findsOneWidget);
    expect(find.text('我的 2026 年度足迹'), findsOneWidget);

    await tester.tap(find.byTooltip('返回来信'));
    await tester.pumpAndSettle();
    expect(find.text('亲爱的朋友：'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('再读一次'), findsOneWidget);
    expect(find.text('年度足迹'), findsOneWidget);
  });

  testWidgets('没有对应信稿的年份不显示来信入口', (tester) async {
    final app = await boot(tester);
    await tester.tap(find.byTooltip('年度总结'));
    await pumpUntilGalleryReady(
      tester,
      () => find.text('还没有已保存的行程').evaluate().isNotEmpty,
      '空卡包应先显示空态',
    );
    await saveTrip(
      tester,
      app,
      id: 'letter-2025',
      year: 2025,
      appTypeCode: 2,
      cityCode: '6900',
      cityName: '重庆市',
    );
    await pumpUntilGalleryReady(
      tester,
      () => find.byKey(const ValueKey('annual-ticket')).evaluate().isNotEmpty,
      '2025 年报告应生成车票',
    );
    expect(find.text('打开来信'), findsNothing);
  });
}
