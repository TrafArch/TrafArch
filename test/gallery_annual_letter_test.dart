import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/gallery_async.dart';
import 'support/gallery_scroll.dart';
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
    expect(find.byKey(const ValueKey('annual-letter-rules')), findsOneWidget);
    expect(find.text('　　此致'), findsOneWidget);
    expect(find.text('敬礼'), findsOneWidget);
    expect(find.textContaining('2026 年 12 月 31 日'), findsOneWidget);
    expect(
      tester
          .widget<Material>(find.byKey(const ValueKey('annual-letter-sheet')))
          .color,
      const Color(0xFFF8F4EA),
    );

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
    expect(find.text('昼间'), findsOneWidget);
    expect(find.text('夜间'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('annual-letter-nickname')),
      findsOneWidget,
    );
    expect(find.text('昵称（选填）'), findsOneWidget);

    final save = find.byKey(const ValueKey('annual-letter-save'));
    await pumpUntilGalleryReady(
      tester,
      () => tester.widget<FilledButton>(save).onPressed != null,
      '昼间插画和应用图标加载完成后应可制卡',
    );
    await tester.tap(find.text('夜间'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);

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

  testWidgets('年度足迹下钻从点中入口一镜到底展开', (tester) async {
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
      id: 'annual-flight-2026',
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
    await tester.pumpAndSettle();
    final all = find.byKey(const ValueKey('annual-all-trips'));
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    await tester.tap(all);
    await tester.pump();
    expect(find.byKey(const ValueKey('annual-page-flight')), findsWidgets);
    await tester.pumpAndSettle();
    expect(find.text('全部行程'), findsWidgets);
  });

  List<Object?> interceptHaptics(WidgetTester tester) {
    final haptics = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    return haptics;
  }

  Future<void> openAnnualReport(
    WidgetTester tester,
    AppDependencies app, {
    required String tripId,
  }) async {
    await tester.tap(find.byTooltip('年度总结'));
    await pumpUntilGalleryReady(
      tester,
      () => find.text('还没有已保存的行程').evaluate().isNotEmpty,
      '空卡包应先显示空态',
    );
    await saveTrip(
      tester,
      app,
      id: tripId,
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
  }

  Future<void> openAnnualLetter(WidgetTester tester, String tripId) async {
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: tripId);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('annual-letter-open')),
      300,
      scrollable: galleryVerticalScroll(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('annual-letter-open')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  for (final scale in [1.0, 1.7]) {
    testWidgets('来信横线跟随各段文字基线与字号 $scale', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openAnnualLetter(tester, 'letter-rules-$scale');
      await tester.pumpAndSettle();
      final rules = find.byKey(const ValueKey('annual-letter-rules'));
      final blocks = find.descendant(
        of: rules,
        matching: find.byType(CustomPaint),
      );
      expect(blocks, findsNWidgets(8));
      for (final element in blocks.evaluate()) {
        final block = find.byWidget(element.widget);
        final richText = tester.widget<RichText>(
          find.descendant(of: block, matching: find.byType(RichText)),
        );
        final size = tester.getSize(block);
        final paragraph = TextPainter(
          text: richText.text,
          textAlign: richText.textAlign,
          textDirection: richText.textDirection,
          textScaler: richText.textScaler,
          locale: richText.locale,
          textHeightBehavior: richText.textHeightBehavior,
        )..layout(minWidth: size.width, maxWidth: size.width);
        final lines = paragraph.computeLineMetrics();
        final pattern = paints;
        for (final line in lines) {
          final y = (line.baseline + richText.textScaler.scale(3)).clamp(
            0.0,
            size.height - 0.5,
          );
          pattern.line(p1: Offset(0, y), p2: Offset(size.width, y));
        }
        final painter = (element.widget as CustomPaint).painter!;
        void paintRules(Canvas canvas) => painter.paint(canvas, size);
        expect(paintRules, pattern);
        expect(paintRules, paintsExactlyCountTimes(#drawLine, lines.length));
        paragraph.dispose();
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('打开来信时地铁驶过一次，重开可重播并可中途关闭', (tester) async {
    await openAnnualLetter(tester, 'letter-train');
    final train = find.byKey(const ValueKey('annual-letter-train'));
    final width = tester.getSize(train).width;
    expect(train, paints..translate(x: -312, y: 0));
    await tester.pump(GalleryMotion.letterTrain * 0.5);
    expect(train, paints..translate(x: (width - 300) / 2, y: 0));
    await tester.pumpAndSettle();
    expect(train, paints..translate(x: width + 12, y: 0));
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('annual-letter-open')));
    await tester.pump();
    expect(train, paints..translate(x: -312, y: 0));
    await tester.pump(GalleryMotion.letterTrain * 0.25);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(train, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动态效果时信头地铁保持静止', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await openAnnualLetter(tester, 'letter-train-reduced');
    await tester.pumpAndSettle();
    final train = find.byKey(const ValueKey('annual-letter-train'));
    final center = (tester.getSize(train).width - 300) / 2;
    expect(train, paints..translate(x: center, y: 0));
    await tester.pump(GalleryMotion.letterTrain);
    expect(train, paints..translate(x: center, y: 0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('来信暗色模式使用深色信纸', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: 'letter-dark-2026');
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
    expect(
      tester
          .widget<Material>(find.byKey(const ValueKey('annual-letter-sheet')))
          .color,
      const Color(0xFF2A2722),
    );
  });

  testWidgets('上拉来信越过满环阈值时给出震动', (tester) async {
    final haptics = interceptHaptics(tester);
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: 'letter-pull-2026');
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('annual-letter-open')),
      300,
      scrollable: galleryVerticalScroll(),
    );
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(galleryVerticalScroll())
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    haptics.clear();

    await tester.drag(galleryVerticalScroll(), const Offset(0, -200));
    await tester.pump();
    expect(haptics, isNotEmpty, reason: '上拉越过满环阈值应振动一次');
  });

  testWidgets('页面滑到末尾给出震动', (tester) async {
    final haptics = interceptHaptics(tester);
    final app = await boot(tester);
    await openAnnualReport(tester, app, tripId: 'letter-end-2026');
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('annual-letter-open')),
      300,
      scrollable: galleryVerticalScroll(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('annual-letter-open')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    haptics.clear();

    await tester.drag(
      find.byKey(const ValueKey('annual-letter-scroll')),
      const Offset(0, -2400),
    );
    await tester.pumpAndSettle();
    expect(haptics, isNotEmpty, reason: '页面滑到末尾应振动一次');
  });
}
