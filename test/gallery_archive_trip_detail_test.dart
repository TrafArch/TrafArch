import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_location.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_identity.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/trips/journey_transport_icon.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_spending.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/archive_field_round_trip.dart';
import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_async.dart';
import 'support/gallery_back_gesture.dart';
import 'support/test_database.dart';

TransitTrip _rail(
  String status,
  int sequence,
  int minute, {
  required int amount,
  required String? station,
  DateTime? time,
  String cityCode = '3100',
  String cityName = '上海市',
  String line = '2号线',
  String? rawHex,
}) => TransitTrip(
  time: time ?? DateTime(2026, 10, 27, 8, minute),
  amountFen: amount,
  overdraftLimitFen: 0,
  isConsume: true,
  typeName: rawHex == null ? '消费' : '复合消费',
  isCompositeConsume: rawHex != null,
  rawHex: rawHex,
  sequence: sequence,
  terminalId: rawHex?.substring(20, 32) ?? sequence.toString().padLeft(12, '0'),
  cityCode: cityCode,
  cityName: cityName,
  lineLabel: line,
  stationLabel: station,
  appTypeName: '城市轨道交通',
  balanceAfterFen: 8900,
  balanceAfterIsRecorded: false,
  rideStatusName: status,
  isEntry: status == '进站',
);

Finder _field(String name) => find.byValueKey('trip-detail-field-$name');

Future<AppDependencies> _openArchive(
  WidgetTester tester,
  List<TransitTrip> trips, {
  List<TransitRecord> rails = const [],
  List<Map<String, dynamic>> readerRows = const [],
  DateTime Function() now = DateTime.now,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(412, 892);
  addTearDown(tester.view.reset);
  final app = AppDependencies(
    database: testDatabase(),
    bundle: MissingTestAssets(),
    settingsStore: MemorySettingsStore(),
    logger: AppLogger(store: MemoryLogStore()),
  );
  addTearDown(app.dispose);
  await tester.runAsync(() async {
    await app.init();
    await app.cardRepository.saveIdentity(
      fingerprint: 'test-rail',
      identity: const CardArchiveIdentity(
        cardType: CardTypes.chinaTunion,
        officialName: '轨道测试卡',
      ),
      sessionDataJson: CardSessionSnapshot(
        parseVersion: 20,
        context: const ArchiveContext(
          systemId: 'TU',
          applicationId: 'A000000632010105',
          clockBasis: 'device-local-card-time-unverified',
          timeZoneOffsetMinutes: 480,
          currencyCode: 'CNY',
          minorUnitDigits: 2,
        ),
        cardCityCode: '3100',
        trips: trips,
        rails: rails,
      ).encode(),
      readAt: DateTime(2026, 10, 28),
    );
    if (readerRows.isNotEmpty) {
      final repo = app.cardRepository;
      final doc = (await repo.exportDocuments()).single;
      await repo.applyImportedRecordPreview(
        [
          doc.copyWith(
            importedRecords: readerRows,
            cardExtensions: {
              'tuReaderDatabase': {
                'night': [
                  {
                    'card': {'card_id': 'night'},
                    'apps': [
                      {'app_id': 1, 'selected_aid': 'A000000632010105'},
                    ],
                    'raw': [],
                  },
                ],
              },
            },
          ),
        ],
        {doc.card.id: doc.encode()},
      );
    }
  });
  await tester.mountAndSettle(GalleryApp(liveApp: app, now: now));
  await tester.tap(find.byValueKey('nav-cards'));
  await tester.waitForText('轨道测试卡', '等待卡包索引');
  await tester.pumpAndSettle();
  await tester.tap(find.text('轨道测试卡'));
  // Sections become selectable before the final archive revision check.
  // The export action and verified ledger appear together.
  await tester.waitUntil(
    () => find.byTooltip('导出本卡记录').evaluate().isNotEmpty,
    '等待已保存的行程',
  );
  await tester.pumpAndSettle();
  expect(find.text('最近交易'), findsOneWidget);
  return app;
}

void main() {
  for (final useGesture in [false, true]) {
    testWidgets('行程收起时原票据同帧接续（系统手势=$useGesture）', (tester) async {
      await _openArchive(tester, [
        _rail('出站', 13, 40, amount: 300, station: '乙站'),
        _rail('进站', 12, 1, amount: 0, station: '丙站'),
        _rail('出站', 11, 0, amount: 300, station: '甲站'),
      ]);
      final row = find
          .text('丙站')
          .first
          .ancestor(
            find.byWidgetPredicate(
              (widget) => switch (widget.key) {
                ValueKey<String>(:final value) => value.startsWith(
                  'trip-source-',
                ),
                _ => false,
              },
            ),
          );
      final source = find.byKey(tester.widget(row).key!);
      final anchor = tester.getRect(source);
      await tester.tapAndSettle(find.text('丙站'));
      final transform = find.byValueKey('gallery-trip-transform');
      Rect paintedSurface() {
        final box = tester.renderObject<RenderBox>(transform);
        return box.paintBounds.shift(box.localToGlobal(Offset.zero));
      }

      final resting = paintedSurface();
      Rect release = resting;
      if (useGesture) {
        await tester.previewBackSwipe(.2);
        release = paintedSurface();
        expect(release.height, lessThan(resting.height));
        await sendBackGesture(tester, 'commitBackGesture');
      } else {
        await tester.tapAt(const Offset(200, 80));
        await tester.pump();
      }
      expect(paintedSurface(), release);
      final bottomOffsets = <double>[];
      while (transform.evaluate().isNotEmpty && bottomOffsets.length < 24) {
        bottomOffsets.add(paintedSurface().bottom - anchor.bottom);
        expect(
          tester
              .widget<Opacity>(source.descendant(find.byType(Opacity)).first)
              .opacity,
          0,
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(transform, findsNothing);
      expect(source.hitTestable(), findsOneWidget);
      expect(tester.getRect(source), anchor);
      expect(
        tester
            .widget<Opacity>(source.descendant(find.byType(Opacity)).first)
            .opacity,
        1,
      );
      expect(bottomOffsets.length, greaterThan(3));
      expect(
        bottomOffsets,
        orderedEquals([...bottomOffsets]..sort((a, b) => b.compareTo(a))),
      );
      // Sample across the last part of the exit so the landing speed is
      // checked independently of whether a frame falls at the exact end.
      final beforeLanding = bottomOffsets[bottomOffsets.length - 3];
      expect(beforeLanding, lessThan((resting.bottom - anchor.bottom) * .12));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('只有出站记录且缺少站名时，余额不占站名位置，详情仍可核对余额', (tester) async {
    await _openArchive(tester, [
      _rail('出站', 11, 30, amount: 300, station: null),
    ]);
    final ticket = find.byValueKey('trip-one-way');
    expect(ticket, findsOneWidget);
    expect(find.textContaining('3.00'), findsOneWidget);
    expect(ticket.descendant(find.textContaining('余额')), findsNothing);
    expect(ticket.descendant(find.text('未记录')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('交易后余额.*89.00')), findsNothing);
    await tester.tapAndSettle(ticket);
    expect(_field('交易金额'), findsOneWidget);
    expect(
      _field('交易后余额').descendant(find.textContaining('89.00')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('跨城行程保留两端受理城市，不把整段行程标为首站城市', (tester) async {
    await _openArchive(tester, [
      _rail(
        '出站',
        13,
        40,
        amount: 300,
        station: '乙站',
        cityCode: '3310',
        cityName: '杭州市',
        line: '3号线',
      ),
      _rail(
        '进站',
        12,
        1,
        amount: 0,
        station: '丙站',
        cityCode: '3370',
        cityName: '绍兴市',
        line: '1号线',
      ),
    ]);
    expect(find.byValueKey('trip-endpoints'), findsOneWidget);
    final icon = tester.widget<JourneyTransportIcon>(
      find.byType(JourneyTransportIcon),
    );
    expect(icon.isCrossCity, isTrue);
    expect(icon.cityLabel, isEmpty);
    expect(find.text('绍兴'), findsNothing);
    expect(find.text('杭州'), findsNothing);
    for (final (side, line) in [('entry', '1号线'), ('exit', '3号线')]) {
      expect(
        find.byValueKey('trip-$side-line-badge').descendant(find.text(line)),
        findsOneWidget,
      );
    }
    await tester.tapAndSettle(find.text('丙站'));
    expect(_field('受理城市').descendant(find.text('绍兴 → 杭州')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final another in [false, true]) {
    testWidgets('已配对的补票和出站分别计费但只计一次乘车 另有一趟=$another', (tester) async {
      final app = await _openArchive(tester, [
        if (another) ...[
          _rail('出站', 14, 55, amount: 200, station: '终点站'),
          _rail('进站', 13, 45, amount: 0, station: '中途站'),
        ],
        _rail('出站', 12, 30, amount: 200, station: '终点站'),
        _rail('补票', 11, 10, amount: 300, station: '中途站'),
      ]);
      await tester.tapAndSettle(find.text('消费统计'));
      final overview = find.byValueKey('spending-overview');
      final trips = another ? 2 : 1;
      final amount = another ? '¥7.00' : '¥5.00';
      expect(overview.descendant(find.text(amount)), findsWidgets);
      expect(overview.descendant(find.text('$trips 次')), findsOneWidget);
      final history = await tester.runAsync(() async {
        final repo = app.cardRepository;
        final card = (await repo.getAllCards()).single;
        return ArchiveHistory(repo).load(card.id);
      });
      final summary = projectGalleryArchiveSpending(history!);
      expect(summary.rideCount, trips);
      expect(summary.categories, {'轨道交通': another ? 700 : 500});
      expect(summary.entries, hasLength(trips + 1));
      final beforeLedger = GalleryArchiveSpendingCache().summary(
        history,
        const [],
        const GallerySpendingSelection.all(),
      );
      expect(beforeLedger.rideCount, trips);
      expect(beforeLedger.total, summary.total);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (scenario, conflictingDay, both) in [
    ('仅导入补票', null, false),
    ('同时导入出站', null, true),
    ('旧行旅录日期冲突且恰为出站日', '2026-10-27', false),
    ('旧行旅录日期早于补票日', '2026-10-25', false),
  ]) {
    testWidgets('跨午夜补票按各自扣款日关联行旅录，$scenario', (tester) async {
      const adjustment = '000B0000000000012C0900300001001120261026235000';
      const exit = '000C000000000000C80900300001001220261027001000';
      Map<String, dynamic> imported(String raw) => matchTuReaderLocation({
        'tu_reader_originals': jsonEncode([
          {
            'cardId': 'night',
            'selectedAid': 'A000000632010105',
            'sfi': '0x18',
            'hex': raw,
            'data': {'app_id': 1, 'resolved_date': raw.substring(32, 40)},
          },
        ]),
      }, null);
      final reader = imported(adjustment);
      expect(reader['time'], '2026-10-26T23:50:00');
      expect(reader['tu_reader_amount_fen'], -300);
      if (conflictingDay != null) reader['time'] = '${conflictingDay}T23:50:00';
      final app = await _openArchive(
        tester,
        [
          _rail(
            '出站',
            12,
            10,
            amount: 200,
            station: '夜班终点',
            time: DateTime(2026, 10, 27, 0, 10),
            rawHex: exit,
          ),
          _rail(
            '补票',
            11,
            50,
            amount: 300,
            station: '补票站',
            time: DateTime(2026, 10, 26, 23, 50),
            rawHex: adjustment,
          ),
        ],
        readerRows: [reader, if (both) imported(exit)],
        now: () => DateTime(2026, 10, 27, 2),
      );
      final controller = await tester
          .widget<FutureBuilder<GalleryController>>(
            find.byType(FutureBuilder<GalleryController>),
          )
          .future!;
      final ledger = controller.ledger(controller.selectedCard);
      final ticket = ledger.singleWhere((r) => r['fareAdjustment'] == true);
      expect(ticket['isoDate'], '2026-10-27');
      expect(ticket['dateRange'], '2026-10-26 至 2026-10-27');
      expect(find.byValueKey('trip-endpoints'), findsOneWidget);
      final repo = app.cardRepository;
      final history = (await tester.runAsync(
        () => ArchiveHistory(repo).load(controller.selectedCard.id),
      ))!;
      final summary = GalleryArchiveSpendingCache().summary(
        history,
        ledger,
        const GallerySpendingSelection.all(),
      );
      final total = conflictingDay == null ? 500 : 800;
      expect(summary.total, total);
      if (conflictingDay == null) {
        expect(ledger, hasLength(1));
        expect(ticket['mergedTuReaderIndexes'], [0, if (both) 1]);
        expect(ticket['tuReaderRaw'], [adjustment, if (both) exit].join('\n'));
        expect(summary.rideCount, 1);
        expect(summary.daily, {
          DateTime.utc(2026, 10, 26): 300,
          DateTime.utc(2026, 10, 27): 200,
        });
      } else {
        expect(ledger, hasLength(2));
        expect(ticket['mergedTuReaderIndexes'], isNull);
      }
      await tester.tapAndSettle(find.text('消费统计'));
      expect(
        find
            .byValueKey('spending-overview')
            .descendant(find.text('¥${total ~/ 100}.00')),
        findsWidgets,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      final fields = await tester.runAsync(
        () => reimportSavedArchiveFields(repo, history.card!.id),
      );
      expect(projectGalleryArchiveSpending(fields!).total, total);
    });
  }

  testWidgets('补票和出站各有独立金额，补票地点保留身份', (tester) async {
    await _openArchive(tester, [
      _rail('出站', 12, 30, amount: 200, station: '终点站'),
      _rail('补票', 11, 10, amount: 300, station: '中途站'),
    ]);
    expect(find.byValueKey('trip-endpoints'), findsOneWidget);
    expect(find.text('补票'), findsOneWidget);
    expect(find.textContaining('3.00'), findsOneWidget);
    expect(find.textContaining('2.00'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp(r'中途站 补票 .*3\.00，终点站 出站 .*2\.00')),
      findsOneWidget,
    );
    await tester.tapAndSettle(find.text('中途站'));
    expect(_field('交易金额'), findsNothing);
    for (final (label, amount) in [('补票金额', '3.00'), ('出站金额', '2.00')]) {
      expect(
        _field(label).descendant(find.textContaining(amount)),
        findsOneWidget,
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('单独补票不冒充进站，也不显示出站金额', (tester) async {
    await _openArchive(tester, [
      _rail('补票', 11, 10, amount: 300, station: '中途站'),
    ]);
    expect(find.text('中途站'), findsOneWidget);
    expect(find.text('补票'), findsOneWidget);
    expect(find.textContaining('3.00'), findsOneWidget);
    await tester.tapAndSettle(find.text('中途站'));
    expect(_field('补票金额'), findsOneWidget);
    expect(_field('出站金额'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('仅有进站记录时票面和详情不展示最终金额或余额', (tester) async {
    await _openArchive(tester, [_rail('进站', 10, 0, amount: 0, station: '起点站')]);
    expect(find.byValueKey('trip-one-way'), findsOneWidget);
    expect(find.text('进站记录'), findsOneWidget);
    expect(find.textContaining('0.00'), findsNothing);
    await tester.tapAndSettle(find.text('起点站'));
    expect(_field('记录来源'), findsOneWidget);
    expect(_field('交易金额'), findsNothing);
    expect(_field('交易后余额'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('已到站但未读到出站金额时不拿进站金额填补票价', (tester) async {
    await _openArchive(
      tester,
      const [],
      rails: [
        TransitRecord(
          statusCode: 2,
          entryTime: DateTime(2026, 10, 27, 8),
          exitTime: DateTime(2026, 10, 27, 8, 30),
          entryCityCode: '3100',
          exitCityCode: '3100',
          entryStationName: '人民广场',
          exitStationName: '世纪大道',
          entryAmountFen: 500,
          entryLineCode: 1,
          exitLineCode: 2,
        ),
      ],
    );
    expect(find.byValueKey('trip-endpoints'), findsOneWidget);
    expect(find.textContaining('5.00'), findsNothing);
    await tester.tapAndSettle(find.text('人民广场'));
    expect(_field('交易金额').descendant(find.text('未知')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('跨午夜行程说明起止日期，仍按到达日排列', (tester) async {
    await _openArchive(tester, [
      _rail(
        '出站',
        11,
        10,
        amount: 300,
        station: '夜班终点',
        time: DateTime(2026, 10, 27, 0, 10),
      ),
      _rail(
        '进站',
        10,
        50,
        amount: 0,
        station: '夜班起点',
        time: DateTime(2026, 10, 26, 23, 50),
      ),
    ], now: () => DateTime(2026, 10, 27, 2));
    expect(find.byValueKey('trip-endpoints'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('昨天'), findsNothing);
    expect(find.text('跨日'), findsOneWidget);
    expect(find.text('23:50'), findsOneWidget);
    expect(find.text('00:10'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('2026-10-26 至 2026-10-27')),
      findsOneWidget,
    );
    await tester.tapAndSettle(find.text('夜班起点'));
    expect(
      _field('起止日期').descendant(find.text('2026-10-26 至 2026-10-27')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('进出站完整的轨道行程仍展示出站金额和余额', (tester) async {
    await _openArchive(tester, [
      _rail('出站', 11, 30, amount: 300, station: '终点站'),
      _rail('进站', 10, 0, amount: 0, station: '起点站'),
    ]);
    expect(find.byValueKey('trip-endpoints'), findsOneWidget);
    final icon = tester.widget<JourneyTransportIcon>(
      find.byType(JourneyTransportIcon),
    );
    expect(icon.isCrossCity, isFalse);
    expect(icon.cityLabel, '上海');
    expect(find.text('跨日'), findsNothing);
    expect(find.textContaining('3.00'), findsOneWidget);
    await tester.tapAndSettle(find.text('起点站'));
    expect(_field('交易金额'), findsOneWidget);
    expect(
      _field('交易后余额').descendant(find.textContaining('89.00')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
