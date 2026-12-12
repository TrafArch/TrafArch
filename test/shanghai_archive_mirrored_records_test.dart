import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/cu_archive_projection.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/presentation/shanghai_archive_mirrored_records.dart';
import 'package:transit_card_analyzer/features/archive/presentation/archive_trip_presenter.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/reference_match.dart';
import 'package:transit_card_analyzer/features/transit_analysis/cu_transaction_analysis.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_file_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';

import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';

import 'support/archive_field_round_trip.dart';

void main() {
  test('同批重复保存同一 CU 槽的原文仍是一笔扣款', () async {
    for (final includeTu in [false, true]) {
      final batch = _batch(
        'one',
        includeTu: includeTu,
        duplicateCu: true,
        secondSlot: 1,
      );
      final native = ArchiveHistoryResult(card: null, batches: [batch]);
      expect(projectCuArchive(native).transactions, hasLength(1));
      final imported = await reimportArchiveFields(batch.decoded.rawJson);
      expect(
        imported.importedRecords.where((row) => row['source'] == 'CU 0x18'),
        hasLength(1),
      );
      expect(projectGalleryArchiveSpending(imported).total, 400);
    }
  });

  test('上海相同扣款按同批独立槽位计数，重读不会再增加金额', () async {
    final batch = _batch('one', duplicateCu: true);
    final data = jsonDecode(batch.decoded.rawJson) as Map<String, dynamic>;
    final trips = data['trips'] as List;
    trips.add(trips.first);
    final older = jsonEncode(data);
    data['captureAttemptId'] = 'next-read';
    final history = await reimportArchiveFields(
      jsonEncode(data),
      previousSnapshots: [older],
    );
    final rows = history.importedRecords;
    expect(
      rows.where((r) => r['source'] == 'TU 0x18').map((r) => r['amount']),
      ['-4.00', '-4.00'],
    );
    expect(
      rows.where((r) => r['source'] == 'CU 0x18').map((r) => r['amount']),
      [null, null],
    );
    expect(projectGalleryArchiveSpending(history).total, 800);
  });

  test('无 TU 镜像时同批两个 CU 扣款槽都要计入，第二批重读不翻倍', () async {
    final batch = _batch('old', includeTu: false, duplicateCu: true);
    final recent = _batch('recent', includeTu: false, duplicateCu: true);
    final native = ArchiveHistoryResult(card: null, batches: [recent, batch]);
    expect(projectGalleryArchiveSpending(native).total, 800);
    final imported = await reimportArchiveFields(
      recent.decoded.rawJson,
      previousSnapshots: [batch.decoded.rawJson],
    );
    expect(imported.importedRecords.map((r) => r['amount']), [
      '-4.00',
      '-4.00',
    ]);
    expect(projectGalleryArchiveSpending(imported).total, 800);
  });

  test('字段回导保留上海镜像原始记录，一笔消费只计一次', () async {
    for (final matched in [true, false]) {
      final batch = _batch('one', mode: matched ? null : 'wrong-amount');
      final history = await reimportArchiveFields(batch.decoded.rawJson);
      final rows = history.importedRecords;
      expect(rows, hasLength(2));
      final cu = rows.singleWhere((row) => row['source'] == 'CU 0x18');
      expect(cu['amount_raw'], '400');
      expect(cu['amount'], matched ? isNull : '-4.00');
      expect(cu['record_type'].contains('镜像记录'), matched);
      expect(projectGalleryArchiveSpending(history).total, matched ? 400 : 900);
      final minimal = await reimportArchiveFields(
        batch.decoded.rawJson,
        fields: {ArchiveExportField.amount, ArchiveExportField.currency},
      );
      expect(projectGalleryArchiveSpending(minimal).total, matched ? 400 : 900);
    }
  });

  const aid = 'A000000632010105';
  for (final (sfi, recharge) in [(0x18, false), (0x1A, true)]) {
    final source = 'CU 0x${sfi.toRadixString(16).toUpperCase()}';
    ArchiveBatchEvidence walletRead(
      String id, {
      bool includeTu = true,
      String applicationId = aid,
      String? mode,
    }) => _batch(
      id,
      parser: CardParserIds.tunion,
      cardCityCode: '3310',
      applicationId: applicationId,
      sfi: sfi,
      recharge: recharge,
      includeTu: includeTu,
      mode: mode,
    );
    test('杭州通同批 $source 镜像只展示及计费一次，字段导出保留来源', () async {
      final full = walletRead('full');
      final batches = [full];
      final history = ArchiveHistoryResult(
        card: null,
        batches: batches,
        records: ArchiveHistory.projectRecords(batches),
      );
      final cu = projectCuArchive(history);
      expect(cu.transactions, hasLength(1));
      final partition = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(partition.mirrored, cu.transactions);
      expect(partition.independent, isEmpty);
      expect(projectGalleryArchiveSpending(history).total, recharge ? 0 : 400);
      final imported = await reimportArchiveFields(full.decoded.rawJson);
      final row = imported.importedRecords.singleWhere(
        (r) => r['source'] == source,
      );
      expect(row['record_type'], contains('镜像记录'));
      expect(row['amount_raw'], '400');
      expect(row['amount'], isNull);
      expect(projectGalleryArchiveSpending(imported).total, recharge ? 0 : 400);
    });

    test('杭州通已证实的 $source 镜像在 TU 记录滚出后仍保留两次来源', () {
      final batches = [
        walletRead('cu-only', includeTu: false),
        walletRead('full'),
      ];
      final history = ArchiveHistoryResult(
        card: null,
        batches: batches,
        records: ArchiveHistory.projectRecords(batches),
      );
      final cu = projectCuArchive(history);
      final partition = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(partition.independent, isEmpty);
      expect(cu.sources[partition.mirrored.single]!.map((s) => s.batchId), [
        'cu-only',
        'full',
      ]);
      expect(projectGalleryArchiveSpending(history).total, recharge ? 0 : 400);
    });

    test('杭州通同批 $source 原文相同但选中其他 AID 时保留 CU', () {
      final history = ArchiveHistoryResult(
        card: null,
        batches: [walletRead('wrong-aid', applicationId: 'A00000000386980701')],
      );
      final cu = projectCuArchive(history);
      expect(cu.transactions, hasLength(1));
      final partition = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(partition.independent, cu.transactions);
    });

    for (final invalid in ['wrong-amount', 'bad-date']) {
      test('杭州通重读 $source 时相同 TU 原文的 $invalid 冲突使 CU 保持独立', () {
        final history = ArchiveHistoryResult(
          card: null,
          batches: [walletRead('conflict', mode: invalid), walletRead('full')],
        );
        final cu = projectCuArchive(history);
        final view = cu.transactions.single;
        expect(cu.sources[view]!.map((s) => s.batchId), ['conflict', 'full']);
        final partition = partitionShanghaiArchiveMirroredRecords(
          history: history,
          cityUnion: cu,
        );
        expect(partition.independent, [view]);
      });
    }
  }

  for (final cardType in ['shanghai_transit_union', 'harbin_transit_union']) {
    test('杭州通发卡城市与 $cardType 卡种冲突时保留 CU 0x1A 充值', () {
      final history = ArchiveHistoryResult(
        card: null,
        batches: [
          _batch(
            'conflict',
            parser: CardParserIds.tunion,
            applicationId: aid,
            cardCityCode: '3310',
            displayCardType: cardType,
            sfi: 0x1A,
            recharge: true,
          ),
        ],
      );
      final cu = projectCuArchive(history);
      expect(cu.transactions, hasLength(1));
      final partition = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(partition.independent, cu.transactions);
    });
  }

  test('杭州通未配对的交易及有重复 CU 槽位的重读保留独立记录', () {
    final full = _batch(
      'full',
      parser: CardParserIds.tunion,
      applicationId: aid,
      cardCityCode: '3310',
    );
    final twoSlots = _batch(
      'cu-only',
      parser: CardParserIds.tunion,
      applicationId: aid,
      cardCityCode: '3310',
      includeTu: false,
      duplicateCu: true,
    );
    final differentWallet = _batch(
      'other-wallet',
      parser: CardParserIds.tunion,
      applicationId: 'another-wallet',
      cardCityCode: '3310',
      includeTu: false,
    );
    final unmatched = _batch(
      'different-raw',
      parser: CardParserIds.tunion,
      applicationId: aid,
      cardCityCode: '3310',
      mode: 'wrong-raw',
    );
    for (final (batches, expected) in [
      ([unmatched], 1),
      ([twoSlots, full], 2),
      ([differentWallet, full], 1),
    ]) {
      final history = ArchiveHistoryResult(card: null, batches: batches);
      final partition = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: projectCuArchive(history),
      );
      expect(partition.independent, hasLength(expected));
    }
  });

  for (final testCase in [
    (credit: true, newAid: aid, expected: 1),
    (credit: true, newAid: 'another-wallet', expected: 2),
    (credit: false, newAid: aid, expected: 2),
  ]) {
    test('旧上海与新 TU 充值作用域：$testCase', () {
      final old = _batch('old', applicationId: aid, recharge: testCase.credit);
      final recent = _batch(
        'new',
        parser: CardParserIds.tunion,
        displayCardType: 'shanghai_transit_union',
        applicationId: testCase.newAid,
        recharge: testCase.credit,
      );
      final batches = [recent, old];
      final projection = presentArchiveTrips(
        ArchiveHistory.projectRecords(batches),
        batches: batches,
        onDiagnostics: (_) {},
      );
      expect(projection.journeys, hasLength(testCase.expected));
      if (testCase.expected == 1) {
        expect(
          projection.journeys.single.events.expand((e) => e.sourceIds).toSet(),
          {'old', 'new'},
        );
      }
    });
  }

  for (final sfi in [0x06, 0x18]) {
    test('同一上海钱包新批次已证实充值镜像，旧批次只保留 CU 文件 $sfi', () {
      final full = _batch('full', applicationId: aid, recharge: true, sfi: sfi);
      final cuOnly = _batch(
        'cu',
        parser: CardParserIds.tunion,
        displayCardType: 'shanghai_transit_union',
        applicationId: aid,
        includeTu: false,
        recharge: true,
        sfi: sfi,
      );
      final history = ArchiveHistoryResult(card: null, batches: [full, cuOnly]);
      final cu = projectCuArchive(history);
      expect(cu.transactions, hasLength(1));
      final partition = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(partition.independent, isEmpty);
      expect(cu.sources[partition.mirrored.single]!.map((s) => s.batchId), [
        'full',
        'cu',
      ]);
    });
  }

  test('同批 CU 0x06 两个槽位有相同充值原文，一个 TU 观察只能解释一个槽位', () {
    final history = ArchiveHistoryResult(
      card: null,
      batches: [
        _batch(
          'full',
          applicationId: aid,
          recharge: true,
          sfi: 0x06,
          duplicateCu: true,
        ),
        _batch(
          'repeat',
          applicationId: aid,
          recharge: true,
          sfi: 0x06,
          duplicateCu: true,
        ),
      ],
    );
    final cu = projectCuArchive(history);
    final partition = partitionShanghaiArchiveMirroredRecords(
      history: history,
      cityUnion: cu,
    );
    expect(cu.transactions, hasLength(2));
    expect(partition.independent, hasLength(1));
    expect(partition.mirrored, hasLength(1));
    expect(cu.sources.values.map((s) => s.length), [2, 2]);
  });

  test(
    'same captured Shanghai batch folds matching CU and preserves evidence',
    () {
      final batch = _batch('one');
      final history = ArchiveHistoryResult(card: null, batches: [batch]);
      final cu = projectCuArchive(history);
      final result = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(result.mirrored, cu.transactions);
      expect(result.independent, isEmpty);
      expect(cu.sources[result.mirrored.single]!.single.batchId, 'one');
      expect(batch.decoded.snapshot!.encode(), batch.decoded.rawJson);
    },
  );

  test('every source batch needs its own matching TU observation', () {
    final history = ArchiveHistoryResult(
      card: null,
      batches: [_batch('one'), _batch('two', includeTu: false)],
    );
    final cu = projectCuArchive(history);
    expect(cu.transactions, hasLength(1));
    expect(cu.sources.values.single, hasLength(2));
    final result = partitionShanghaiArchiveMirroredRecords(
      history: history,
      cityUnion: cu,
    );
    expect(result.mirrored, isEmpty);
    expect(result.independent, cu.transactions);
  });

  test('all matching source batches remain attached to the folded view', () {
    final history = ArchiveHistoryResult(
      card: null,
      batches: [_batch('one'), _batch('two')],
    );
    final cu = projectCuArchive(history);
    final result = partitionShanghaiArchiveMirroredRecords(
      history: history,
      cityUnion: cu,
    );
    expect(result.mirrored, cu.transactions);
    expect(
      cu.sources[result.mirrored.single]!.map((source) => source.batchId),
      ['one', 'two'],
    );
  });

  test('TU in a different capture cannot substitute for missing same-batch evidence', () {
    final history = ArchiveHistoryResult(
      card: null,
      batches: [
        _batch('cu-only', includeTu: false),
        _batch('tu-only', includeCu: false),
      ],
    );
    final cu = projectCuArchive(history);
    final result = partitionShanghaiArchiveMirroredRecords(
      history: history,
      cityUnion: cu,
    );
    expect(result.mirrored, isEmpty);
    expect(result.independent, cu.transactions);
  });

  for (final parser in [null, CardParserIds.tunion, CardParserIds.cityUnion]) {
    test('archive parser $parser cannot fold CU observations', () {
      final history = ArchiveHistoryResult(
        card: null,
        batches: [_batch('other', parser: parser)],
      );
      final cu = projectCuArchive(history);
      final result = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(result.mirrored, isEmpty);
      expect(result.independent, cu.transactions);
    });
  }

  test(
    'captured civil time works independently of current device timezone',
    () {
      final batch = _batch('different-zone', capturedOffsetMinutes: -300);
      final history = ArchiveHistoryResult(card: null, batches: [batch]);
      final cu = projectCuArchive(history);
      final result = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(result.mirrored, cu.transactions);
    },
  );

  for (final mode in [
    'missing-civil',
    'bad-date',
    'wrong-amount',
    'wrong-raw',
  ]) {
    test('archive evidence problem $mode keeps CU visible', () {
      final history = ArchiveHistoryResult(
        card: null,
        batches: [_batch('bad', mode: mode)],
      );
      final cu = projectCuArchive(history);
      final result = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(result.mirrored, isEmpty);
      expect(result.independent, cu.transactions);
    });
  }

  for (final mode in ['wrong-consume', 'wrong-composite', 'wrong-type-name']) {
    test('conflicting captured transaction type $mode keeps CU visible', () {
      final history = ArchiveHistoryResult(
        card: null,
        batches: [_batch('type-conflict', mode: mode)],
      );
      final cu = projectCuArchive(history);
      final result = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(result.mirrored, isEmpty);
      expect(result.independent, cu.transactions);
    });
  }

  test('source-free CU view cannot be folded by unrelated batch evidence', () {
    final view = _view();
    final history = ArchiveHistoryResult(card: null, batches: [_batch('one')]);
    final cu = CuArchiveProjection(
      transactions: [view],
      sources: const {},
      issues: const [],
    );
    final result = partitionShanghaiArchiveMirroredRecords(
      history: history,
      cityUnion: cu,
    );
    expect(result.mirrored, isEmpty);
    expect(result.independent, [view]);
  });

  test(
    'one archived TU observation cannot cover two CU source slots',
    () async {
      final history = ArchiveHistoryResult(
        card: null,
        batches: [_batch('two-slots', duplicateCu: true)],
      );
      final cu = projectCuArchive(history);
      expect(cu.transactions, hasLength(2));
      expect(cu.sources.values.map((s) => s.length), [1, 1]);
      final result = partitionShanghaiArchiveMirroredRecords(
        history: history,
        cityUnion: cu,
      );
      expect(result.mirrored, hasLength(1));
      expect(result.independent, hasLength(1));
      expect(result.mirrored.single, isNot(same(result.independent.single)));
      final imported = await reimportArchiveFields(
        history.batches.single.decoded.rawJson,
      );
      expect(
        imported.importedRecords
            .where((r) => r['source'] == 'CU 0x18')
            .map((r) => r['amount']),
        unorderedEquals([null, '-4.00']),
      );
      expect(projectGalleryArchiveSpending(imported).total, 800);
    },
  );
}

CuTransactionView _view({
  int number = 1,
  int sfi = 0x18,
  bool recharge = false,
}) => CuTransactionView(
  record: CityUnionFileParser.parseWalletRecord(
    sfi,
    [
      0,
      14,
      0,
      0,
      0,
      0,
      0,
      1,
      0x90,
      recharge ? 2 : 9,
      0x20,
      0,
      0x11,
      1,
      0x26,
      0x18,
      0x20,
      0x26,
      0x10,
      0x24,
      0x23,
      4,
      4,
    ],
    kind: recharge
        ? CityUnionTransactionKind.recharge
        : CityUnionTransactionKind.consumption,
    recordNumber: number,
  ),
  transactionTime: DateTime.utc(2026, 10, 24, 15, 4, 4),
  location: ReferenceMatch(ReferenceMatchStatus.unknown, const []),
);

ArchiveBatchEvidence _batch(
  String id, {
  String? parser = CardParserIds.shanghaiTunion,
  bool includeTu = true,
  bool includeCu = true,
  bool duplicateCu = false,
  int secondSlot = 2,
  bool recharge = false,
  int sfi = 0x18,
  String? displayCardType,
  String? cardCityCode,
  String? applicationId,
  int capturedOffsetMinutes = 480,
  String? mode,
}) {
  final view = _view(sfi: sfi, recharge: recharge);
  final snapshot = CardSessionSnapshot(
    cardCityCode: cardCityCode,
    context: ArchiveContext(
      systemId: parser,
      applicationId: applicationId,
      currencyCode: 'CNY',
      minorUnitDigits: 2,
      clockBasis: 'device-local-card-time-unverified',
      extensions: {'displayCardType': ?displayCardType},
    ),
    extensions: {
      if (includeCu)
        'cuProjection': captureCuProjection([
          view,
          if (duplicateCu)
            _view(number: secondSlot, sfi: sfi, recharge: recharge),
        ]),
    },
    trips: [
      if (includeTu)
        TransitTrip(
          time: DateTime(2026, 10, 24, 23, 4, 4),
          amountFen: mode == 'wrong-amount' ? 500 : 400,
          overdraftLimitFen: 0,
          isConsume: !recharge && mode != 'wrong-consume',
          isCompositeConsume: !recharge && mode != 'wrong-composite',
          typeName: recharge || mode == 'wrong-type-name' ? '充值' : '复合消费',
          sequence: 14,
          terminalId: '200011012618',
          rawHex: mode == 'wrong-raw'
              ? view.record.rawHex.replaceFirst('00 0E', '00 0F')
              : view.record.rawHex,
        ),
    ],
  );
  final json = jsonDecode(snapshot.encode()) as Map<String, dynamic>;
  if (includeTu) {
    final trip = (json['trips'] as List).single as Map;
    final civil = mode == 'bad-date'
        ? '2026-02-30T23:04:04.000'
        : '2026-10-24T23:04:04.000';
    if (mode == 'missing-civil') {
      trip.remove('capturedTimes');
    } else {
      trip['time'] = DateTime.utc(2026, 10, 24, 23, 4, 4)
          .subtract(Duration(minutes: capturedOffsetMinutes))
          .millisecondsSinceEpoch;
      trip['capturedTimes'] = {
        'time': {
          'civil': civil,
          'conversionOffsetMinutes': capturedOffsetMinutes,
          'basis': 'parser-local-unverified',
        },
      };
    }
  }
  return ArchiveBatchEvidence(
    id: id,
    readAt: 1,
    storedParseVersion: 1,
    origin: 'test',
    timeSource: 'test',
    decoded: CardSessionSnapshot.decodeResult(jsonEncode(json)),
    issues: const [],
  );
}
