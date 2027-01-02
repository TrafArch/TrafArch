import 'dart:convert';

import 'package:flutter/widgets.dart' show FutureBuilder, Size, SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/cu_archive_projection.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_import.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_location.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/data/tu_reader_backup.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_archive_document.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/transit_analysis/cu_transaction_analysis.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_spending.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_file_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';

import 'support/archive_captures.dart';
import 'support/archive_field_round_trip.dart';
import 'support/archive_fixtures.dart';
import 'support/archive_memory.dart';
import 'support/gallery_actions.dart';
import 'support/gallery_async.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/hex_fixture.dart';
import 'support/test_app.dart';
import 'support/test_database.dart';

void main() {
  test('CU archive freezes matching labels and raw reference identifiers', () {
    final captured = captureCuProjection([_capturedView()]);
    final batch = _batch('saved', captured);
    final projected = projectCuArchive(batchHistory([batch]));
    final view = projected.transactions.single;
    expect(view.locationLabel, '地铁 · 保存时线路 · 保存时站名');
    expect(view.location.value!.code, '000A');
    expect(view.location.value!.lineCode, '0010');
    expect(view.location.value!.stationCode, '0002');
    expect(view.location.value!.sourceKey, '000A:0010:0002');
    expect(view.location.value!.userOverride, isTrue);
    expect(view.record.rawHex, _capturedView().record.rawHex);
    expect(view.record.errors, isNotEmpty);
    expect(view.transactionTime, DateTime.utc(2024, 9, 20, 4));
    expect(projected.sources[view]!.single.batchId, 'saved');
    expect(batch.decoded.snapshot!.encode(), batch.decoded.rawJson);
    expect(projected.issues, isEmpty);
  });

  test(
    'CU matched duplicate-identity candidates survive archive projection',
    () {
      final view = _capturedView();
      final captured = captureCuProjection([
        CuTransactionView(
          record: view.record,
          location: ReferenceMatch(ReferenceMatchStatus.matched, [
            view.location.value!,
            view.location.value!,
          ]),
        ),
      ]);
      final projected = projectCuArchive(
        batchHistory([_batch('matched', captured)]),
      );
      expect(projected.transactions, hasLength(1));
      expect(projected.transactions.single.location.candidates, hasLength(2));
      expect(projected.transactions.single.locationLabel, view.locationLabel);
      expect(projected.issues, isEmpty);
    },
  );

  test('原始或曾标为异地消费的 CU 0x06 充值按原文恢复一次', () {
    const bytes = [
      0,
      8,
      0,
      0,
      0,
      0,
      0,
      0x01,
      0xF4,
      2,
      0x20,
      0,
      0x11,
      0x01,
      1,
      0,
      0x20,
      0x24,
      9,
      0x20,
      0x12,
      0,
      0,
    ];
    final legacy = CuTransactionView(
      record: CityUnionFileParser.parseWalletRecord(
        0x06,
        bytes,
        kind: CityUnionTransactionKind.foreignConsumption,
        recordNumber: 3,
      ),
      transactionTime: DateTime.utc(2024, 9, 20, 4),
      location: _capturedView().location,
    );
    final raw = {
      'kind': 'cu_file',
      ...CityUnionRawFileView(sfi: 0x06, recordNumber: 3, raw: bytes).toJson(),
    };
    final old = _batch('old', captureCuProjection([legacy]), raw: [raw]);
    final backup = _batch(
      'raw',
      null,
      raw: [
        raw,
        {...raw, 'sfi': '0x19'},
        {...raw, 'rawHex': '00 02'},
        {...raw, 'kind': 'unrelated'},
      ],
    );
    final result = projectCuArchive(batchHistory([old, backup]));
    final recharge = result.transactions.single;
    expect(recharge.kindLabel, '充值');
    expect(recharge.amountText(), '+¥5.00');
    expect(recharge.transactionTime, DateTime.utc(2024, 9, 20, 4));
    expect(recharge.location.candidates, isEmpty);
    expect(result.sources[recharge]!.map((s) => s.path), [
      'cuProjection.transactions[0]',
      'rawEvidence[0]',
    ]);
    expect(old.decoded.snapshot!.encode(), old.decoded.rawJson);
    expect(backup.decoded.snapshot!.encode(), backup.decoded.rawJson);
  });

  test('仅 CU 的旧 0x18 消费和新读取的同一 02 充值只产生一笔入账', () {
    final data = [
      0,
      7,
      0,
      0,
      0,
      0,
      0,
      1,
      0xF4,
      2,
      0x10,
      0,
      0,
      0,
      0,
      1,
      0x20,
      0x24,
      9,
      0x20,
      0x12,
      0,
      0,
    ];
    CuTransactionView view(CityUnionTransactionKind kind) => CuTransactionView(
      record: CityUnionFileParser.parseWalletRecord(
        0x18,
        data,
        kind: kind,
        recordNumber: 2,
      ),
      transactionTime: DateTime.utc(2024, 9, 20, 4),
      location: ReferenceMatch(ReferenceMatchStatus.unknown, const []),
    );
    final old = _batch(
      'old',
      captureCuProjection([view(CityUnionTransactionKind.consumption)]),
    );
    final recent = _batch(
      'recent',
      captureCuProjection([view(CityUnionTransactionKind.recharge)]),
    );
    final cu = projectCuArchive(batchHistory([old, recent]));
    expect(cu.transactions, hasLength(1));
    expect(cu.transactions.single.amountText(), '+¥5.00');
    expect(cu.sources.values.single.map((s) => s.batchId), ['old', 'recent']);
    expect(old.decoded.snapshot!.encode(), old.decoded.rawJson);
  });

  test('CU repeat reads merge source attribution while different SFIs stay separate', () {
    final recent = captureCuProjection([
      _capturedView(recordNumber: 1),
      _capturedView(sfi: 0x1A),
    ]);
    final older = captureCuProjection([_capturedView(recordNumber: 5)]);
    final projected = projectCuArchive(
      batchHistory([_batch('recent', recent), _batch('older', older)]),
    );
    expect(projected.transactions, hasLength(2));
    final originalFile = projected.transactions.singleWhere(
      (view) => view.record.sfi == 0x06,
    );
    expect(originalFile.record.recordNumber, 1);
    expect(projected.sources[originalFile]!.map((source) => source.batchId), [
      'recent',
      'older',
    ]);
  });

  test(
    'CU same raw bytes retain distinct captured locations and availability',
    () {
      final matched = _capturedView();
      final unavailable = CuTransactionView(
        record: matched.record,
        transactionTime: matched.transactionTime,
        regionCode: matched.regionCode,
        carrier: matched.carrier,
        location: ReferenceMatch(
          ReferenceMatchStatus.unavailable,
          const [],
          issue: '历史读取时参考库不可用',
        ),
      );
      final renamed = CuTransactionView(
        record: matched.record,
        transactionTime: matched.transactionTime,
        regionCode: matched.regionCode,
        carrier: matched.carrier,
        location: ReferenceMatch(ReferenceMatchStatus.matched, const [
          StationCodeEntry(code: '000A', station: '另一份冻结站名'),
        ]),
      );
      final projected = projectCuArchive(
        batchHistory([
          _batch('unavailable', captureCuProjection([unavailable])),
          _batch('renamed', captureCuProjection([renamed])),
          _batch('original', captureCuProjection([matched])),
        ]),
      );
      expect(projected.transactions, hasLength(3));
      expect(
        projected.transactions.map((view) => view.locationLabel),
        containsAll(['参考数据不可用', '另一份冻结站名', matched.locationLabel]),
      );
      expect(
        projected.sources.values.every((sources) => sources.length == 1),
        isTrue,
      );
    },
  );

  for (final (name, first, second, expected) in [
    ('离线后下载资料', [false], [true], 1),
    ('最新一次资料不可用', [true], [false], 1),
    ('旧批两槽', [false, false], [true], 2),
    ('新批两槽', [false], [true, true], 2),
    ('同批保留两个地点视图', [true, false], [true], 2),
  ]) {
    test('CU 同一原始扣款跨批次补站名不重复入账，$name', () async {
      String capture(List<bool> matches, int offset) {
        final transactions = [
          for (final (i, found) in matches.indexed)
            CuTransactionView(
              record: CityUnionFileParser.parseWalletRecord(
                0x18,
                fromHex('000E001FA4000001900951802001020320261024230404'),
                kind: CityUnionTransactionKind.consumption,
                recordNumber: i + offset,
              ),
              transactionTime: DateTime.utc(2026, 10, 24, 15, 4, 4),
              carrier: 2,
              regionCode: '5180',
              location: found
                  ? ReferenceMatch(ReferenceMatchStatus.matched, const [
                      StationCodeEntry(code: '01', station: '示例站'),
                    ])
                  : ReferenceMatch(ReferenceMatchStatus.unavailable, const []),
            ),
        ];
        return CardSessionSnapshot(
          context: const ArchiveContext(
            systemId: 'city_union',
            applicationId: 'A00000000386980701',
            currencyCode: 'CNY',
            minorUnitDigits: 2,
          ),
          extensions: {'cuProjection': captureCuProjection(transactions)},
        ).encode();
      }

      final older = capture(first, 1);
      final latest = capture(second, 3);
      final original = historyFromCaptures(savedCardFixture(), [
        older,
        latest,
      ], versionAt: (_) => 1);
      final views = projectCuArchive(original).transactions;
      expect(
        views.map((row) => row.locationLabel),
        containsAll(['示例站', '参考数据不可用']),
      );
      final stats = projectGalleryArchiveSpending(original);
      expect(stats.total, 400 * expected);
      expect(stats.entries, hasLength(expected));
      expect(stats.entries.map((e) => e.record['title']), contains('示例站'));
      final imported = await reimportArchiveFields(
        latest,
        previousSnapshots: [older],
      );
      expect(imported.importedRecords, hasLength(views.length));
      expect(
        imported.importedRecords.map((row) => row['amount_raw']),
        everyElement('400'),
      );
      expect(
        imported.importedRecords.where((row) => row['amount'] == '-4.00'),
        hasLength(expected),
      );
      expect(projectGalleryArchiveSpending(imported).total, 400 * expected);
    });
  }

  for (final (older, latest, tuSlots, count) in [
    ([false, false], [true], 1, 2),
    ([true], [false, false], 1, 2),
    ([false], [true, true], 1, 2),
    ([true, true], [false], 1, 2),
    ([false, false], [true, true], 1, 2),
    ([false, false, false], [true], 1, 3),
    ([false, false, false], [true, true, true], 2, 3),
    ([false], [true], 1, 1),
    ([true], [false], 1, 1),
  ]) {
    test('TU 镜像补站名保留同批独立 CU 扣款，TU $tuSlots 槽，$older → $latest', () async {
      final doc = _cuWallet(
        older,
        latest,
        tuReads: 2,
        tuSlots: tuSlots,
        linkReader: false,
      );
      final (_, repo) = memoryArchive();
      await repo.importDocuments([doc]);
      final history = await ArchiveHistory(repo).load(doc.card.id);
      expect(history.importedRecords, isEmpty);
      final spending = projectGalleryArchiveSpending(history);
      final fields = await reimportSavedArchiveFields(repo, doc.card.id);
      final reimported = projectGalleryArchiveSpending(fields);
      expect([spending.total, reimported.total], [count * 400, count * 400]);
      expect(spending.entries, hasLength(count));
      expect(reimported.entries, hasLength(count));
      final cu = fields.importedRecords.where((r) => r['source'] == 'CU 0x18');
      expect(cu, hasLength(older.length + latest.length));
      expect(cu.map((r) => r['amount_raw']), everyElement('400'));
      expect(
        cu.where((r) => r['amount'] == '-4.00'),
        hasLength(count - tuSlots),
      );
    });
  }

  for (final (name, older, latest, tuReads, total, rides) in [
    ('离线后补站名', [false], [true], 0, 400, 1),
    ('已匹配后离线', [true], [false], 0, 400, 1),
    ('同批双槽另一批补站名', [false, false], [true], 0, 1200, 2),
    ('重读看见双槽', [false], [true, true], 0, 1200, 2),
    ('同批两种地点证据', [true, false], [true], 0, 1200, 2),
    ('两批均有 TU 镜像', [false], [true], 2, 400, 1),
    ('仅首批有 TU 镜像', [false], [true], 1, 400, 1),
    ('TU 镜像补站名前有独立 CU 槽位', [false, false], [true], 2, 1200, 2),
    ('TU 镜像补站名后有独立 CU 槽位', [false], [true, true], 2, 1200, 2),
  ]) {
    final doc = _cuWallet(older, latest, tuReads: tuReads);
    test('CU 补站名关联行旅录的字段导回和已保存条数，$name', () async {
      final (_, repo) = memoryArchive();
      await repo.importDocuments([doc]);
      final history = await ArchiveHistory(repo).load(doc.card.id);
      final views = projectCuArchive(history).transactions;
      expect(
        views.map((v) => v.locationLabel),
        containsAll(['公交 · 补全站', '参考数据不可用']),
      );
      final imported = await reimportSavedArchiveFields(repo, doc.card.id);
      final rows = imported.importedRecords;
      final cuRows = rows.where((r) => r['source'] == 'CU 0x18');
      expect(cuRows, hasLength(views.length));
      expect(cuRows.map((r) => r['station']), containsAll([null, '补全站']));
      expect(cuRows.map((r) => r['amount_raw']), everyElement('400'));
      expect(projectGalleryArchiveSpending(imported).total, total);
      expect(
        rows.where((r) => r['source'] == tuReaderLabel),
        hasLength(rides == 2 ? 1 : 0),
      );
      expect(countArchiveRecords(history), rows.length);
      expect(projectArchiveRecords([history]), hasLength(rows.length));
    });
    testWidgets('CU 补站名关联行旅录的卡包、消费与年度趟数，$name', (tester) async {
      tester.useGallerySize(const Size(412, 892));
      final repo = CardRepository(testDatabase());
      final app = WalletTestApp(repo);
      addTearDown(app.dispose);
      await tester.runAsync(() async {
        await app.init();
        await repo.importDocuments([doc]);
      });
      await tester.mountAndSettle(
        GalleryApp(liveApp: app, now: () => DateTime(2026, 12)),
      );
      await tester.tap(find.byTooltip('年度总结'));
      await tester.waitForText('10 月乘车最多，共 $rides 趟', '年度只计入实卡核实的乘车');
      await tester.pumpAndSettle();
      await tester.popAndSettle();
      await tester.tapAndSettle(find.byValueKey('nav-cards'));
      final card = find.byValueKey('wallet-card-${doc.card.id}');
      await tester.waitUntil(() => card.evaluate().isNotEmpty, '等待卡包');
      await tester.tap(card);
      await tester.waitUntil(
        () => find.byTooltip('导出本卡记录').evaluate().isNotEmpty,
        '等待已保存的行程',
      );
      await tester.pumpAndSettle();
      final controller = await tester
          .widget<FutureBuilder<GalleryController>>(
            find.byType(FutureBuilder<GalleryController>),
          )
          .future!;
      final ledger = controller.ledger(controller.selectedCard);
      final history = (await tester.runAsync(
        () => ArchiveHistory(repo).load(doc.card.id),
      ))!;
      final summary = GalleryArchiveSpendingCache().summary(
        history,
        ledger,
        const GallerySpendingSelection.all(),
      );
      expect(summary.total, total);
      final reader = ledger.singleWhere((row) => row['tuReaderRaw'] == _cuFare);
      expect(reader['sources'], contains(tuReaderLabel));
      if (rides == 2) {
        // Both physical slots remain eligible. Neither uniquely identifies
        // the imported debit, which must retain its own source and amount.
        expect(reader['mergedTuReaderIndexes'], isNull);
        if (tuReads == 0) {
          expect(
            ledger,
            hasLength(projectCuArchive(history).transactions.length + 1),
          );
        } else {
          expect(ledger, hasLength(3));
          expect(
            ledger.map((row) => row['source']),
            containsAll(['0x18 交易明细', startsWith('CU 0x18'), tuReaderLabel]),
          );
        }
      } else {
        expect(reader['mergedTuReaderIndexes'], [0]);
        expect(ledger, hasLength(tuReads == 2 ? 1 : 2));
        if (tuReads == 0) {
          expect(reader['source'], 'CU 0x18 #3');
          expect(ledger.map((row) => row['source']), contains('CU 0x18 #1'));
        } else {
          expect(reader['source'], '0x18 交易明细');
        }
      }
      await tester.tapAndSettle(find.text('消费统计'));
      final overview = find.byValueKey('spending-overview');
      expect(
        overview.descendant(find.text('¥${total ~/ 100}.00')),
        findsWidgets,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test('CU 跨批同秒同额的不同文件或钱包保持独立', () {
    ArchiveBatchEvidence observation(String id, String aid, int sfi) => _batch(
      id,
      captureCuProjection([_capturedView(sfi: sfi)]),
      context: ArchiveContext(
        systemId: 'city_union',
        applicationId: aid,
        currencyCode: 'CNY',
        minorUnitDigits: 2,
      ),
    );
    final history = batchHistory([
      observation('one', 'A00000000386980701', 0x18),
      observation('two', 'A00000000386980701', 0x1A),
      observation('three', 'D156000136', 0x1A),
    ]);
    final summary = projectGalleryArchiveSpending(history);
    expect(summary.entries, hasLength(3));
    expect(summary.total, 3);
  });

  test(
    'CU identical captures from distinct application contexts stay separate',
    () {
      final captured = captureCuProjection([_capturedView()]);
      final projected = projectCuArchive(
        batchHistory([
          _batch(
            'first-app',
            captured,
            context: const ArchiveContext(
              systemId: 'city_union',
              applicationId: 'A000000632',
            ),
          ),
          _batch(
            'other-app',
            captured,
            context: const ArchiveContext(
              systemId: 'city_union',
              applicationId: 'D156000136',
            ),
          ),
        ]),
      );
      expect(projected.transactions, hasLength(2));
    },
  );

  test('CU malformed and future projections preserve snapshot evidence and report diagnostics', () {
    final malformed = captureCuProjection([_capturedView()]);
    ((malformed['transactions'] as List).single as Map)['record']['rawHex'] =
        '00';
    final batch = _batch('malformed', malformed);
    final future = _batch('future', {'version': 2, 'transactions': []});
    final projected = projectCuArchive(batchHistory([batch, future]));
    expect(projected.transactions, isEmpty);
    expect(projected.issues, hasLength(2));
    expect(batch.decoded.snapshot!.encode(), batch.decoded.rawJson);
    expect(future.decoded.snapshot!.encode(), future.decoded.rawJson);
  });
}

const _cuFare = '000E001FA4000001900651801001020320261024230404';
const _cuAid = 'A00000000386980701';

CardArchiveDocument _cuWallet(
  List<bool> older,
  List<bool> latest, {
  required int tuReads,
  int tuSlots = 1,
  bool linkReader = true,
}) {
  String snapshot(List<bool> matches, int batch) {
    final cu = [
      for (final (slot, found) in matches.indexed)
        CuTransactionView(
          record: CityUnionFileParser.parseWalletRecord(
            0x18,
            fromHex(_cuFare),
            kind: CityUnionTransactionKind.consumption,
            recordNumber: (found ? 3 : 1) + slot,
          ),
          transactionTime: DateTime.utc(2026, 10, 24, 15, 4, 4),
          carrier: 1,
          regionCode: '5180',
          location: found
              ? ReferenceMatch(ReferenceMatchStatus.matched, const [
                  StationCodeEntry(code: '01', type: '公交', station: '补全站'),
                ])
              : ReferenceMatch(ReferenceMatchStatus.unavailable, const []),
        ),
    ];
    return CardSessionSnapshot(
      context: ArchiveContext(
        systemId: tuReads == 0 ? 'city_union' : 'tunion',
        applicationId: tuReads == 0 ? _cuAid : 'A000000632010105',
        currencyCode: 'CNY',
        minorUnitDigits: 2,
        clockBasis: 'device-local-card-time-unverified',
        extensions: {
          if (tuReads > 0) 'displayCardType': CardTypes.shanghaiTransitUnion,
        },
      ),
      trips: [
        if (batch < tuReads)
          for (var i = 0; i < tuSlots; i++)
            TransitTrip(
              time: DateTime(2026, 10, 24, 23, 4, 4),
              amountFen: 400,
              overdraftLimitFen: 8100,
              isConsume: true,
              typeName: '消费',
              sequence: 14,
              terminalId: '518010010203',
              appTypeName: '公共汽电车',
              rawHex: _cuFare,
            ),
      ],
      extensions: {'cuProjection': captureCuProjection(cu)},
    ).encode();
  }

  final captures = [snapshot(older, 0), snapshot(latest, 1)];
  final card = savedCardFixture(
    cardType: tuReads == 0
        ? CardTypes.cityUnion
        : CardTypes.shanghaiTransitUnion,
    sessionDataJson: captures.last,
  );
  final doc = CardArchiveDocument(
    card: card,
    fieldObservationTimes: const {},
    batches: [
      for (final (batch, payload) in captures.indexed)
        CardReadBatch(
          id: 'capture-$batch',
          cardId: card.id,
          cardFingerprint: card.cardFingerprint,
          readAt: batch + 1,
          parseVersion: 1,
          payloadJson: payload,
        ),
    ],
  );
  if (!linkReader) return doc;
  final reader = TuReaderCard(
    'reader',
    '公交测试卡',
    [
      {
        'tu_reader_originals': jsonEncode([
          {
            'cardId': 'reader',
            'selectedAid': _cuAid,
            'sfi': '0x18',
            'hex': _cuFare,
            'data': {'app_id': 1, 'resolved_date': '20261024'},
          },
        ]),
      },
    ],
    {
      'card': {'card_id': 'reader'},
      'apps': [
        {'app_id': 1, 'selected_aid': _cuAid},
      ],
      'raw': [],
    },
  );
  return TuReaderImport(
    [reader],
    [doc],
  ).plan(null, targets: {'reader': card.id}).documents.single;
}

CuTransactionView _capturedView({int recordNumber = 5, int sfi = 0x06}) =>
    capturedCuConsumption(
      sfi: sfi,
      recordNumber: recordNumber,
      carrier: 2,
      location: ReferenceMatch(ReferenceMatchStatus.matched, const [
        StationCodeEntry(
          code: '000A',
          type: '地铁',
          line: '保存时线路',
          station: '保存时站名',
          system: 'cu',
          kind: 'metro',
          datasetFile: 'captured.csv',
          lineCode: '0010',
          stationCode: '0002',
          sourceField: 'terminal',
          sourceKey: '000A:0010:0002',
          rawValueJson: '{"station":"保存时站名"}',
          lineKey: 'line:0010',
          userOverride: true,
          overrideUpdatedAt: '2024-09-20',
        ),
      ]),
    );

ArchiveBatchEvidence _batch(
  String id,
  Map<String, dynamic>? projection, {
  ArchiveContext context = const ArchiveContext(),
  List<Map<String, dynamic>> raw = const [],
}) => capturedBatch(
  id,
  CardSessionSnapshot(
    context: context,
    extensions: {'cuProjection': ?projection},
    rawEvidence: raw,
  ).encode(),
  timeSource: 'test',
);
