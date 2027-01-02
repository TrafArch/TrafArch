import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/tu_reader_location.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_export_options.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_spending.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/archive_captures.dart';
import 'support/archive_field_round_trip.dart';
import 'support/hex_fixture.dart';

void main() {
  test('字段文件的紧凑日期和时钟按卡内日统计，不把时区当作交易时刻', () {
    final history = _fieldHistory([
      for (final time in [
        '20261201T000102+0800',
        '2026-12-01 235959Z',
        '20261202T0815',
        '2026-12-03T09+08:00',
        '20261204',
        '20260230T0859',
      ])
        {
          'source': 'TU 0x18',
          'amount': '-1.25',
          'currency': 'CNY',
          'time': time,
        },
    ]);
    final summary = projectGalleryArchiveSpending(history);
    expect(summary.total, 750);
    expect(summary.undatedCount, 1);
    expect(summary.daily, {
      DateTime.utc(2026, 12, 1): 250,
      DateTime.utc(2026, 12, 2): 125,
      DateTime.utc(2026, 12, 3): 125,
      DateTime.utc(2026, 12, 4): 125,
    });
    expect(summary.entries.map((e) => e.record['time']), [
      null,
      null,
      '08:15',
      '23:59',
      '00:01',
      null,
    ]);
    expect(history.importedRecords.first['time'], '20261201T000102+0800');
  });

  test('字段中的越界钟点和时区不进入消费明细，独立有效的日期仍可统计', () {
    final summary = projectGalleryArchiveSpending(
      _fieldHistory([
        for (final text in [
          '2026-04-30T25:00:00',
          '2026-04-30T08:00:00+08:75',
          '2026-04-30T08:00:60',
          '2026-02-30T13:00:00',
        ])
          {
            'source': 'TU 0x18',
            'amount': '-1.25',
            'currency': 'CNY',
            'time': text,
          },
      ]),
    );
    expect(summary.total, 500);
    expect(summary.undatedCount, 1);
    expect(summary.daily, {DateTime.utc(2026, 4, 30): 375});
    expect(summary.entries.map((e) => e.record['time']), everyElement(isNull));
  });

  test('同日交易只解析一次日期，保留每笔的时间和金额并隔离无效日期', () {
    final summary = projectGalleryArchiveSpending(
      _fieldHistory([
        for (final time in [
          '2026-12-01T08:15:00',
          '2026-12-01T08:30:00',
          '2026-02-30T08:30:00',
          '2026-02-30T08:00:00',
        ])
          {
            'source': 'TU 0x18',
            'record_type': '消费',
            'amount': '-1.25',
            'currency': 'CNY',
            'time': time,
          },
      ]),
    );
    expect(summary.total, 500);
    expect(summary.undatedCount, 2);
    expect(summary.daily, {DateTime.utc(2026, 12, 1): 250});
    expect(summary.entries[0].date, same(summary.entries[1].date));
    expect(summary.entries.map((e) => e.record['time']), [
      '08:30',
      '08:15',
      null,
      null,
    ]);
  });

  test('行旅录同次钱包与出站记录按字段导回后不重复计费', () {
    Map<String, dynamic> capture(String file, String hex) =>
        matchTuReaderLocation({
          'tu_reader_originals': jsonEncode([
            {
              'cardId': 'test',
              'selectedAid': 'A000000632010105',
              'sfi': file,
              'hex': hex,
              'data': {'app_id': 1, 'resolved_date': '20261026'},
            },
          ]),
        }, null);
    final wallet = capture(
      '0x18',
      '0029000000000002BC0930094900021020261026113749',
    );
    final process = capture(
      '0x1E',
      '040000300949000210015E0021004A0000000002BC0000310620261026113749100001011000FFFFFFFF000000000000',
    );
    expect(wallet['tu_reader_amount_fen'], -700);
    expect(process['tu_reader_amount_fen'], -700);
    final history = _fieldHistory([wallet, process]);
    expect(projectGalleryArchiveSpending(history).total, 700);
    final rows = projectArchiveRecords([history]);
    expect(rows, hasLength(2));
    for (final fields in [
      ArchiveExportOptions.defaultFields,
      {ArchiveExportField.amount, ArchiveExportField.currency},
    ]) {
      final encoded = encodeArchiveRecords(rows, fields: fields);
      final imported = _fieldHistory(decodeArchiveRecords(encoded).records);
      expect(projectGalleryArchiveSpending(imported).total, 700);
    }
    expect(rows.first['amount'], '-7.00');
    expect(rows.last['amount'], isNull);
    expect(rows.last['amount_raw'], '-700');
    expect(rows.last['amount_unit'], '分');
    expect(rows.last['currency'], 'CNY');
    final repeated = projectArchiveRecords([
      _fieldHistory([wallet, wallet, process]),
    ]);
    expect(repeated.map((row) => row['amount']), ['-7.00', '-7.00', null]);
    expect(projectGalleryArchiveSpending(_fieldHistory(repeated)).total, 1400);
  });

  test('旧版行旅录字段的乘车过程不再入账，缺少来源或类型时保留独立扣款', () {
    const payment = {
      'source': tuReaderLabel,
      'record_type': '消费',
      'currency': 'CNY',
      'amount': '-7.00',
      'amount_raw': '-700',
      'amount_unit': '分',
    };
    final old = _fieldHistory([
      payment,
      for (final type in ['地铁', '公交', '过程记录'])
        {...payment, 'record_type': type},
      payment,
    ]);
    expect(projectGalleryArchiveSpending(old).total, 1400);
    final exported = projectArchiveRecords([old]);
    expect(exported, hasLength(5));
    expect(exported.map((row) => row['amount']), [
      '-7.00',
      null,
      null,
      null,
      '-7.00',
    ]);
    expect(exported.every((row) => row['amount_raw'] == '-700'), isTrue);
    final moneyOnly = encodeArchiveRecords(
      exported,
      fields: {ArchiveExportField.amount, ArchiveExportField.currency},
    );
    final again = _fieldHistory(decodeArchiveRecords(moneyOnly).records);
    expect(projectGalleryArchiveSpending(again).total, 1400);
    expect(old.importedRecords[1]['amount'], '-7.00');
    final cropped = _fieldHistory([
      {...payment, 'record_type': '地铁'}..remove('amount_raw'),
      {...payment, 'record_type': '地铁', 'amount_raw': 'unknown'},
    ]);
    expect(projectGalleryArchiveSpending(cropped).total, 0);
    expect(projectArchiveRecords([cropped]).map((row) => row['amount']), [
      '-7.00',
      '-7.00',
    ]);
    for (final context in [
      <ArchiveExportField>{},
      {ArchiveExportField.source},
      {ArchiveExportField.recordType},
      {ArchiveExportField.source, ArchiveExportField.recordType},
    ]) {
      final json = encodeArchiveRecords(
        projectArchiveRecords([cropped]),
        fields: {
          ArchiveExportField.amount,
          ArchiveExportField.currency,
          ...context,
        },
      );
      final rows = decodeArchiveRecords(json).records;
      expect(projectGalleryArchiveSpending(_fieldHistory(rows)).total, 0);
      expect(rows, hasLength(2));
      expect(
        rows.map((r) => r['amount']),
        everyElement(context.length == 2 ? equals('-7.00') : isNull),
      );
    }
    final partial = _fieldHistory([
      {...payment, 'record_type': '地铁'}..remove('source'),
      {...payment}..remove('record_type'),
      {...payment, 'source': 'CU 0x18', 'record_type': '公交'},
    ]);
    expect(projectGalleryArchiveSpending(partial).total, 2100);
    final minimal = encodeArchiveRecords(
      projectArchiveRecords([partial]),
      fields: {ArchiveExportField.amount, ArchiveExportField.currency},
    );
    expect(
      projectGalleryArchiveSpending(
        _fieldHistory(decodeArchiveRecords(minimal).records),
      ).total,
      2100,
    );
  });

  for (final type in [0x02, 0x04]) {
    test('交通联合下车扣款按默认字段往返后仍归入公共汽电车 type=$type', () async {
      final snapshot = CardSessionSnapshot(
        processTrips: [
          TUnionTripRecord(
            typeCode: type,
            terminalId: '0000300000000001',
            appTypeCode: 2,
            lineStationCode: '00010002000300',
            amountFen: 200,
            balanceFen: 9000,
            time: DateTime.utc(2026, 10, 1, 8),
          ),
        ],
        context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
      );
      final imported = await reimportArchiveFields(snapshot.encode());
      final row = imported.importedRecords.single;
      expect(row['source'], 'TU 0x1E');
      expect(row['record_type'], '下车');
      final summary = projectGalleryArchiveSpending(imported);
      expect(summary.total, 200);
      expect(summary.categories, {'公共汽电车': 200});
      expect(summary.rideCount, 1);
    });
  }

  test('交通联合独立过程扣款按默认字段往返后仍有消费金额', () async {
    final snapshot = CardSessionSnapshot(
      processTrips: [
        TUnionTripRecord(
          typeCode: 6,
          terminalId: '0000300000000001',
          appTypeCode: 2,
          lineStationCode: '00010002000300',
          amountFen: 200,
          balanceFen: 9000,
          time: DateTime.utc(2026, 10, 1, 8),
        ),
      ],
      context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
    );
    final imported = await reimportArchiveFields(snapshot.encode());
    final row = imported.importedRecords.single;
    expect(row['record_type'], '单次消费');
    expect(row['amount'], '-2.00');
    expect(projectGalleryArchiveSpending(imported).total, 200);
    expect(projectGalleryArchiveSpending(imported).rideCount, 0);
  });

  test('地方钱包字段往返不把未知流水变成消费，保留原始金额和已确认的充值', () {
    final history = ArchiveHistoryResult(
      card: _fieldHistory([]).card!.copyWith(cardType: CardTypes.localCard),
      localCardRecords: [
        for (final (profile, currency, file, operation, delta) in [
          ('suzhou_suxin', 'CNY', 0xc4, 0x06, -150),
          ('suzhou_suxin', 'CNY', 0xc4, 0x01, 1000),
          ('suzhou_suxin', 'CNY', 0xc4, 0xfe, -150),
          ('suzhou_suxin', null, 0xc4, 0x09, -150),
          ('suzhou_suxin', 'MOP', 0xc4, 0x12, -150),
          ('suzhou_suxin', 'CNY', 0x84, 0x09, -150),
          ('wuhan', null, 0xc4, 0x09, -200),
          ('wuhan', null, 0xc4, 0xfe, -200),
          ('shenzhen', null, 0xc4, 0x09, -300),
          ('shenzhen', null, 0xc4, 0xfe, -300),
          ('shenzhen', null, 0x84, 0x09, -300),
        ])
          LocalCardHistoryRecord(
            cardType: 'localCardTrips',
            batchId: profile,
            walletCurrencyCode: currency,
            fields: {
              'profile': profile,
              'recordNumber': 1,
              if (profile == 'suzhou_suxin') 'directory': 'SUXIN.DDF01',
              'fileSelector': file,
              'posType': operation,
              'balanceDelta': delta,
              'timestamp': 0,
            },
          ),
      ],
    );
    final before = projectGalleryArchiveSpending(history);
    expect(before.total, 650);
    final rows = projectArchiveRecords([history]);
    for (final fields in [
      ArchiveExportField.values.toSet(),
      {ArchiveExportField.amount, ArchiveExportField.currency},
    ]) {
      final encoded = encodeArchiveRecords(rows, fields: fields);
      final imported = _fieldHistory(decodeArchiveRecords(encoded).records);
      expect(projectGalleryArchiveSpending(imported).total, before.total);
    }
    expect(rows.map((row) => row['amount']).whereType<String>(), [
      '-1.50',
      '10.00',
      '-2.00',
      '-3.00',
    ]);
    for (final i in [2, 3, 4, 5, 7, 9, 10]) {
      final original = history.localCardRecords[i].fields;
      expect(rows[i]['amount_raw'], original['balanceDelta'].toString());
      expect(rows[i]['amount_unit'], 'unknown');
      expect(rows[i]['currency'], isNull);
    }
  });

  test('苏州只汇总已确认币种和操作的钱包扣款，不从次数或未知记录推算金额', () {
    final rows = [
      for (final (op, dir, unit, count) in [
        (0x06, 'SUXIN.DDF01', 'CNY', null),
        (0x09, 'SUXIN.DDF01', 'CNY', null),
        (0x12, 'SUXIN.DDF01', 'CNY', null),
        (0x01, 'SUXIN.DDF01', 'CNY', null),
        (0xfe, 'SUXIN.DDF01', 'CNY', null),
        (0x09, 'SZPK_ZYY', 'CNY', null),
        (0x09, 'SUXIN.DDF01', 'CNY', -1),
        (0x09, 'SUXIN.DDF01', 'MOP', null),
        (0x09, 'SUXIN.DDF01', null, null),
      ])
        LocalCardHistoryRecord(
          cardType: 'localCardTrips',
          batchId: 'suzhou',
          walletCurrencyCode: unit,
          fields: {
            'profile': 'suzhou_suxin',
            'recordNumber': 1,
            'directory': dir,
            'fileSelector': 0xc4,
            'posType': op,
            'balanceDelta': -150,
            'tripDelta': ?count,
            'timestamp': 0,
          },
        ),
    ];
    final summary = projectGalleryArchiveSpending(
      ArchiveHistoryResult(card: null, localCardRecords: rows),
    );
    expect(summary.total, 450);
    expect(summary.undatedCount, 3);
    expect(summary.rideCount, 0);
  });

  test('地方钱包有越界时间时仍能导出并导入，异常记录保留金额且不借用日期', () async {
    final snapshot = CardSessionSnapshot(
      extensions: {
        'shenzhenTong': {
          'records': [
            for (final (index, timestamp) in [
              DateTime(2026, 12, 3, 12).millisecondsSinceEpoch,
              8640000000000001,
              -9223372036854775808,
            ].indexed)
              {
                'recordNumber': index + 1,
                'fileSelector': 0xc4,
                'posType': 0x09,
                'balanceDelta': -150,
                'timestamp': timestamp,
              },
          ],
        },
      },
    );
    final original = snapshot.encode();
    final imported = await reimportArchiveFields(original);
    expect(imported.importedRecords, hasLength(3));
    final unknown = imported.importedRecords.where(
      (row) => row['time'] == null,
    );
    expect(unknown.map((row) => row['time_basis']), ['unknown', 'unknown']);
    final summary = projectGalleryArchiveSpending(imported);
    expect(summary.total, 450);
    expect(summary.undatedCount, 2);
    expect(summary.daily.values.single, 150);
    expect(snapshot.encode(), original);
  });

  test('深圳通只计本地钱包明确扣款，未知日期仍计总额', () {
    final summary = projectGalleryArchiveSpending(
      ArchiveHistoryResult(
        card: null,
        localCardRecords: [
          for (final (file, operation, amount) in [
            (0xc4, 0x09, -150),
            (0xc4, 0x02, 300),
            (0xc4, 0xfe, -200),
            (0x84, 0x09, -300),
          ])
            LocalCardHistoryRecord(
              cardType: 'shenzhenTong',
              batchId: 'szt',
              fields: {
                'recordNumber': 1,
                'fileSelector': file,
                'posType': operation,
                'balanceDelta': amount,
                'timestamp': 0,
              },
            ),
        ],
      ),
    );
    expect(summary.total, 150);
    expect(summary.undatedCount, 1);
    expect(summary.daily, isEmpty);
    expect(summary.rideCount, 0);
  });

  test('武汉通统计已知人民币扣款，排除充值与未知操作', () {
    final card = _fieldHistory([]).card!;
    final history = ArchiveHistoryResult(
      card: card,
      localCardRecords: [
        for (final (type, amount) in [
          (0x06, -100),
          (0x09, -50),
          (0x02, 300),
          (0xfe, -200),
        ])
          LocalCardHistoryRecord(
            cardType: 'localCardTrips',
            batchId: 'wuhan',
            fields: {
              'profile': 'wuhan',
              'timestamp': DateTime.utc(2026, 10).millisecondsSinceEpoch,
              'recordNumber': 1,
              'fileSelector': 0xc4,
              'posType': type,
              'balanceDelta': amount,
            },
          ),
      ],
    );
    expect(projectGalleryArchiveSpending(history).total, 150);
  });

  test('旧岭南通全 FF 填充不进入消费和字段导出，批次原文不变', () {
    final card = _fieldHistory([]).card!;
    final batch = CardReadBatch(
      id: 'old',
      cardId: card.id,
      cardFingerprint: card.cardFingerprint,
      readAt: 1,
      parseVersion: 1,
      payloadJson: CardSessionSnapshot(
        extensions: {
          'lingnanTong': {
            'records': [
              {
                'recordNumber': 1,
                'type': 2,
                'subtype': 255,
                'amountDelta': -0xFFFFFF,
                'timestamp': 0,
                'rawBody': List.filled(23, 255),
              },
            ],
          },
        },
      ).encode(),
    );
    final history = ArchiveHistory.project(
      ArchiveRows(card: card, batches: [batch]),
    );
    expect(projectGalleryArchiveSpending(history).total, 0);
    expect(history.localCardRecords, isEmpty);
    expect(projectArchiveRecords([history]), isEmpty);
    final raw =
        history.batches.single.decoded.snapshot!.extensions['lingnanTong']
            as Map;
    expect((raw['records'] as List).single['rawBody'], List.filled(23, 255));
  });

  test('岭南通环形流水换槽后只计一次，同批独立流水保留', () {
    final card = _fieldHistory([]).card!;
    const fare = '000B000000000000640601003006868700641027211308';
    final raw = fromHex(fare);
    CardReadBatch batch(int read, List<int> slots) => CardReadBatch(
      id: 'read-$read',
      cardId: card.id,
      cardFingerprint: card.cardFingerprint,
      readAt: read,
      parseVersion: 1,
      payloadJson: CardSessionSnapshot(
        extensions: {
          'lingnanTong': {
            'cardNumber': '123',
            'records': [
              for (final slot in slots)
                {
                  'recordNumber': slot,
                  'rawBody': raw,
                  'timestamp': DateTime.utc(
                    2025,
                    10,
                    27,
                    21,
                    13,
                  ).millisecondsSinceEpoch,
                  'amountDelta': -100,
                  'subtype': 6,
                  'type': 2,
                },
            ],
          },
        },
      ).encode(),
    );
    for (final count in [1, 2]) {
      final history = ArchiveHistory.project(
        ArchiveRows(
          card: card,
          batches: [
            batch(1, [for (var i = 0; i < count; i++) i + 1]),
            batch(2, [for (var i = 0; i < count; i++) i + 2]),
          ],
        ),
      );
      expect(history.localCardRecords, hasLength(count));
      expect(projectArchiveRecords([history]), hasLength(count));
      expect(projectGalleryArchiveSpending(history).total, 100 * count);
    }
  });

  test('岭南通独立钱包及双标卡均按本地账本统计人民币消费', () {
    final day = DateTime.utc(2026, 11, 25, 8, 30);
    for (final section in ['lingnanTong', 'localCardTrips']) {
      final records = [
        for (final (i, delta) in [-200, 500, 0, -1].indexed)
          LocalCardHistoryRecord(
            cardType: section,
            batchId: 'wallet',
            fields: {
              if (section == 'localCardTrips') 'profile': 'lingnan',
              'recordNumber': i + 1,
              'timestamp': day.millisecondsSinceEpoch,
              'posType': delta > 0 ? 2 : 9,
              'isMetro': true,
              if (section == 'lingnanTong')
                'amountDelta': delta
              else
                'balanceDelta': delta,
              if (i == 3) 'tripDelta': -1,
            },
          ),
      ];
      final spending = projectGalleryArchiveSpending(
        ArchiveHistoryResult(card: null, localCardRecords: records),
      );
      expect(spending.format(spending.total), '¥2.00');
      expect(spending.categories, {'轨道交通': 200});
      expect(spending.daily, {DateTime.utc(2026, 11, 25): 200});
    }
  });

  test('交通联合已确认的扣款时钟越界时按有效卡内日统计，不推算时刻', () {
    ArchiveHistoryRecord debit(
      ArchiveRecordKind kind,
      String civil,
      int amount, {
      int epoch = 1,
    }) {
      final rail = kind == ArchiveRecordKind.rail;
      final key = rail ? 'exitTime' : 'time';
      return ArchiveHistoryRecord(
        kind: kind,
        context: cnyContext,
        sources: [ArchiveRecordSource('batch', 'row-$amount', 8, null)],
        fields: {
          key: epoch,
          'capturedTimes': {
            key: {'civil': civil, 'basis': 'parser-local-unverified'},
          },
          if (rail) ...{
            'status': 2,
            'exitAmountFen': amount,
            'exitCityCode': '1000',
          } else
            'amountFen': amount,
          if (kind == ArchiveRecordKind.transaction) 'consume': true,
          if (kind == ArchiveRecordKind.process) ...{
            'typeCode': 6,
            'appTypeCode': 2,
            'terminalId': '0000300000000001',
            'lineStationCode': '00010002000300',
            'balanceFen': 13000,
          },
        },
      );
    }

    const wallet = ArchiveRecordKind.transaction;
    final all = projectGalleryArchiveSpending(
      ArchiveHistoryResult(
        card: null,
        records: [
          debit(wallet, '2026-04-30T25:00:00', 300),
          debit(ArchiveRecordKind.process, '2026-04-30T09:60:00', 200),
          debit(ArchiveRecordKind.rail, '2026-04-30T20:00:60', 400),
          debit(wallet, '2026-02-30T25:00:00', 10),
          debit(wallet, '2026-04-30T25:00:00Z', 20),
          debit(wallet, '2026-04-30T25:00:00', 30, epoch: 0),
        ],
      ),
    );
    expect(all.total, 960);
    expect(all.daily, {DateTime.utc(2026, 4, 30): 900});
    expect(all.undatedCount, 3);
    expect(all.entries.map((e) => e.record['time']), everyElement(isNull));
    final april = GallerySpendingSelection.forPeriod(
      GallerySpendingPeriod.month,
      DateTime(2026, 4),
    );
    expect(all.inRange(april).total, 900);
    expect(all.inRange(april).entries, hasLength(3));
  });

  test('明确捕获的 UTC 钱包交易能归月，时钟证据冲突保留为日期未知', () {
    final time = DateTime.utc(2026, 10, 31, 23, 59);
    ArchiveHistoryRecord captured(bool utc) => ArchiveHistoryRecord(
      kind: ArchiveRecordKind.transaction,
      context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
      sources: const [],
      fields: {
        'amountFen': 600,
        'consume': true,
        'time': time.millisecondsSinceEpoch,
        'capturedTimes': {
          'time': {'civil': time.toIso8601String(), 'isUtc': utc},
        },
      },
    );
    final all = projectGalleryArchiveSpending(
      ArchiveHistoryResult(
        card: null,
        records: [captured(true), captured(false)],
      ),
    );
    expect(all.total, 1200);
    expect(all.daily, {DateTime.utc(2026, 10, 31): 600});
    expect(all.undatedCount, 1);
  });

  test('字段回导的 1E 扣款保留同批槽位笔数，同槽重读不重复', () async {
    final debit = _cycleDebit();
    String capture(int count, {bool linked = false}) => CardSessionSnapshot(
      processTrips: List.filled(count, debit),
      trips: [if (linked) _cycleWallet(debit)],
      context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
    ).encode();
    for (final (older, latest, expected) in [
      (null, capture(2), 2),
      (null, capture(2, linked: true), 2),
      (capture(1), capture(1), 1),
      (capture(2), capture(1), 2),
      (capture(1), capture(2), 2),
    ]) {
      final restored = await reimportArchiveFields(
        latest,
        previousSnapshots: [?older],
      );
      final stats = projectGalleryArchiveSpending(restored);
      expect(stats.total, 200 * expected);
      // A field-only "单次消费" need not identify the transport mode.
      expect(stats.entries, hasLength(expected));
      expect(restored.importedRecords, hasLength(expected));
      for (final row in restored.importedRecords) {
        expect(row['amount_raw'], '200');
        expect(row['amount'], '-2.00');
      }
    }
  });

  test('钱包流水滚出后重复 1E 只计一次扣款，保留独立读取的原始金额', () async {
    final debit = _cycleDebit();
    String capture({required bool linked, int slots = 1}) =>
        CardSessionSnapshot(
          processTrips: List.filled(slots, debit),
          trips: [if (linked) _cycleWallet(debit)],
          context: cnyContext,
        ).encode();
    final complete = capture(linked: true);
    final partial = capture(linked: false);
    final multiple = capture(linked: false, slots: 2);
    for (final (first, last, expected) in [
      (complete, partial, 200),
      (partial, complete, 200),
      (complete, multiple, 400),
      (multiple, complete, 400),
    ]) {
      final restored = await reimportArchiveFields(
        last,
        previousSnapshots: [first],
      );
      final spending = projectGalleryArchiveSpending(restored);
      expect(spending.total, expected);
      expect(spending.entries, hasLength(expected ~/ 200));
      expect(restored.importedRecords, hasLength(1 + expected ~/ 200));
      final reread = restored.importedRecords.singleWhere(
        (row) => row['amount'] == null,
      );
      expect(reread['source'], 'TU 0x1E');
      expect(reread['amount_raw'], '200');
    }
    for (final conflict in ['amount', 'link', 'ambiguous']) {
      final data = jsonDecode(complete);
      final trips = data['trips'] as List;
      switch (conflict) {
        case 'amount':
          trips.single['amountFen'] = 300;
        case 'link':
          trips.single.remove('matchedProcess');
        case 'ambiguous':
          trips.add(trips.single);
      }
      final restored = await reimportArchiveFields(
        partial,
        previousSnapshots: [jsonEncode(data)],
      );
      expect(projectGalleryArchiveSpending(restored).total, switch (conflict) {
        'amount' => 500,
        'link' => 400,
        _ => 600,
      }, reason: conflict);
      expect(
        restored.importedRecords.singleWhere(
          (row) => row['source'] == 'TU 0x1E',
        )['amount'],
        '-2.00',
      );
    }
  });

  for (final missingCurrency in [true, false]) {
    test('钱包缺少币种或扣款类型时，字段回导沿用已核对的过程扣款 $missingCurrency', () async {
      final debit = _cycleDebit();
      const unknown = Currency(code: 'XXX', symbol: '', unit: '');
      final wallet = _cycleWallet(
        debit,
        currency: missingCurrency ? unknown : Currency.cny,
        consume: missingCurrency,
      );
      final original = CardSessionSnapshot(
        processTrips: [debit],
        trips: [wallet],
        context: const ArchiveContext(currencyCode: 'CNY', minorUnitDigits: 2),
      ).encode();
      final restored = await reimportArchiveFields(original);
      final stats = projectGalleryArchiveSpending(restored);
      expect(stats.total, 200);
      expect(stats.entries, hasLength(1));
      final rows = restored.importedRecords;
      final cycle = rows.singleWhere((row) => row['source'] == 'TU 0x1E');
      expect(cycle['amount'], '-2.00');
      expect(cycle['currency'], 'CNY');
      final transaction = rows.singleWhere((row) => row['source'] == 'TU 0x18');
      expect(transaction['amount'], isNull);
      expect(transaction['amount_raw'], '200');
      expect(transaction['currency'], missingCurrency ? 'XXX' : 'CNY');
      final minimal = await reimportArchiveFields(
        original,
        fields: {ArchiveExportField.amount, ArchiveExportField.currency},
      );
      expect(projectGalleryArchiveSpending(minimal).total, 200);
      expect(
        minimal.importedRecords.map((row) => row['amount']),
        unorderedEquals([null, '-2.00']),
      );
    });
  }

  test('旧档同一笔过程扣款的重读只计一次，同批两个相同槽位各自计费', () {
    final debit = _cycleDebit();
    final card = _fieldHistory([]).card!.copyWith(cardType: 'china_tunion');
    ArchiveHistoryResult captures(TransitTrip? transaction) =>
        ArchiveHistory.project(
          ArchiveRows(
            card: card,
            batches: [
              for (final (i, trips) in [
                [debit, debit],
                [debit],
              ].indexed)
                CardReadBatch(
                  id: 'read-$i',
                  cardId: card.id,
                  cardFingerprint: card.cardFingerprint,
                  readAt: i + 1,
                  parseVersion: 1,
                  payloadJson: CardSessionSnapshot(
                    processTrips: trips,
                    trips: [if (i == 1) ?transaction],
                    context: cnyContext,
                  ).encode(),
                ),
            ],
          ),
        );
    const unidentified = Currency(code: 'XXX', symbol: '', unit: '');
    for (final transaction in [
      null,
      _cycleWallet(debit),
      _cycleWallet(debit, currency: unidentified),
      _cycleWallet(debit, consume: false),
    ]) {
      final history = captures(transaction);
      expect(
        history.records
            .where((r) => r.kind == ArchiveRecordKind.process)
            .single
            .sources,
        hasLength(3),
      );
      final stats = projectGalleryArchiveSpending(history);
      expect(
        stats.total,
        400,
        reason:
            'wallet=${transaction?.currency.code}, consume=${transaction?.isConsume}',
      );
      expect(stats.rideCount, 2);
    }
  });

  test('十月统计纳入交易窗口以外的明确车费，按扣款日期归月', () {
    final time = DateTime.utc(2026, 10, 1).millisecondsSinceEpoch;
    const context = ArchiveContext(
      systemId: 'tunion',
      applicationId: 'A000000632010105',
      currencyCode: 'CNY',
      minorUnitDigits: 2,
      timeZoneOffsetMinutes: 480,
      clockBasis: 'fixed-offset',
    );
    ArchiveHistoryRecord cycle(
      int type,
      int fare,
      int epoch, {
      ArchiveContext wallet = context,
    }) => ArchiveHistoryRecord(
      kind: ArchiveRecordKind.process,
      context: wallet,
      sources: const [],
      fields: {
        'typeCode': type,
        'terminalId': '0000300000000001',
        'appTypeCode': 2,
        'lineStationCode': '00010002000300',
        'time': epoch,
        'amountFen': fare,
        'balanceFen': 13000,
      },
    );
    ArchiveHistoryRecord rail(int status, int fare) => ArchiveHistoryRecord(
      kind: ArchiveRecordKind.rail,
      context: context,
      sources: const [ArchiveRecordSource('read', 'rails[0]', 8, null)],
      fields: {
        'status': status,
        // The September entry and its annotated value are not a debit.
        'entryTime': time - const Duration(hours: 9).inMilliseconds,
        'entryAmountFen': 2000,
        'exitTime': time,
        'exitAmountFen': fare,
        'entryCityCode': '1000',
        'exitCityCode': '1000',
      },
    );
    final history = ArchiveHistoryResult(
      card: null,
      records: [
        _record(amount: 600, civil: '2026-10-26T07:00:00'),
        _record(amount: 600, civil: '2026-10-27T07:00:00'),
        rail(2, 400),
        rail(1, 900), // The previous exit retained on an in-progress record.
        cycle(6, 200, time),
        cycle(3, 1000, time),
        cycle(9, 2000, time),
        cycle(6, 900, time, wallet: const ArchiveContext(minorUnitDigits: 2)),
        cycle(6, 500, DateTime.utc(2026, 10, 31, 16).millisecondsSinceEpoch),
      ],
    );
    final october = GallerySpendingSelection.forPeriod(
      GallerySpendingPeriod.month,
      DateTime(2026, 10),
    );
    final stats = GalleryArchiveSpendingCache().summary(history, [], october);
    expect(stats.total, 1800);
    expect(stats.rideCount, 4);
    expect(stats.categories, {'轨道交通': 1600, '公共汽电车': 200});
    expect(stats.daily[DateTime.utc(2026, 10, 1)], 600);
  });

  test('进出站字段的无效日历、时分秒或偏移不能作为已完成扣款的证据', () {
    for (final type in ['公交上下车', '轨道进出站']) {
      final rows = [
        for (final (entry, exit) in [
          (null, '2026-02-30T08:00:00'),
          ('2026-02-29', '2026-03-02'),
          ('2026-05-01T08:00', '2026-05-01T25:00'),
          ('2026-05-01T08:00:00Z', '2026-05-01T09:60:00Z'),
          (null, '2026-05-01T10:00:60+08:00'),
          (null, '2026-05-01T10:00:00+08:75'),
          (null, '2026-05-01T10:00:00+14:30'),
          ('2024-02-29', '2024-02-29'),
          ('2026-04-30 23:59', '2026-05-01 00:01'),
          ('2026-10-25T02:50:00+02:00', '2026-10-25T02:10:00+01:00'),
        ])
          {
            'source': 'TU 0x1A',
            'record_type': type,
            'entry_time': entry,
            'exit_time': exit,
            'amount': '-2.50',
            'currency': 'CNY',
          },
      ];
      final summary = projectGalleryArchiveSpending(_fieldHistory(rows));
      expect(summary.total, 750);
      expect(summary.rideCount, 3);
      expect(summary.undatedCount, 0);
      expect(summary.daily, {
        DateTime.utc(2024, 2, 29): 250,
        DateTime.utc(2026, 5, 1): 250,
        DateTime.utc(2026, 10, 25): 250,
      });
      for (final omitted in [
        {ArchiveExportField.entryTime},
        {ArchiveExportField.exitTime},
        {ArchiveExportField.source, ArchiveExportField.recordType},
        {
          ArchiveExportField.entryTime,
          ArchiveExportField.exitTime,
          ArchiveExportField.source,
          ArchiveExportField.recordType,
        },
      ]) {
        final encoded = encodeArchiveRecords(
          projectArchiveRecords([_fieldHistory(rows)]),
          fields: ArchiveExportOptions.defaultFields.difference(omitted),
        );
        final imported = _fieldHistory(decodeArchiveRecords(encoded).records);
        expect(projectGalleryArchiveSpending(imported).total, 750);
      }
    }
  });

  test('字段扣款保留重复行、原币精度和日期，排除进站、充值、次卡及独立过程记录', () {
    const sale = {
      'source': 'TU 0x18',
      'record_type': '消费',
      'amount': '-1.25',
      'currency': 'CNY',
    };
    final rows = <Map<String, dynamic>>[
      {...sale, 'time': '2026-12-01'},
      {...sale, 'time': '2026-12-01'},
      {'record_type': '消费', 'amount': '-0.01', 'currency': 'CNY'},
      {...sale, 'record_type': '进站'},
      {...sale, 'record_type': '充值'},
      {...sale, 'source': 'TU 0x1E'},
      {...sale, 'source': 'TU 0x1A'},
      {...sale, 'source': 'Suica 090F 历史'},
      {...sale, 'record_type': '余额差'},
      {...sale, 'record_type': '公共汽电车 · 扣次'},
      {...sale, 'amount_unit': '次'},
      {...sale, 'amount_unit': '日元（交易后余额）'},
      {...sale, 'amount_unit': '10^-0 CNY'},
      {...sale, 'amount': null, 'amount_raw': '125'},
      {...sale, 'currency': null},
      {...sale, 'amount': '1.25'},
      {...sale, 'amount': '-1.251'},
      {'amount': '-8.00', 'currency': 'CNY'},
    ];
    final spending = projectGalleryArchiveSpending(_fieldHistory(rows));
    expect(spending.total, 1051);
    expect(spending.undatedCount, 2);
    expect(spending.daily, {DateTime.utc(2026, 12, 1): 250});
    expect(spending.rideCount, 0);
    final money = encodeArchiveRecords(
      projectArchiveRecords([_fieldHistory(rows)]),
      fields: {ArchiveExportField.amount, ArchiveExportField.currency},
    );
    final cropped = _fieldHistory(decodeArchiveRecords(money).records);
    expect(projectGalleryArchiveSpending(cropped).total, spending.total);
    final preserved = decodeArchiveRecords(
      encodeArchiveRecords(
        projectArchiveRecords([_fieldHistory(rows)]),
        fields: ArchiveExportOptions.defaultFields,
      ),
    );
    expect(
      preserved.records.map((r) => r['amount']),
      rows.map((r) => r['amount']),
    );
    expect(
      projectGalleryArchiveSpending(
        ArchiveHistoryResult(card: null, importedRecords: rows),
      ).entries,
      isEmpty,
    );
    expect(
      projectGalleryArchiveSpending(
        _fieldHistory([
          sale,
          {...sale, 'amount': '-100', 'currency': 'JPY'},
        ]),
      ).currency,
      isNull,
    );
    expect(
      projectGalleryArchiveSpending(
        _fieldHistory([
          {...sale, 'amount': '-100', 'currency': 'JPY'},
        ]),
      ).total,
      100,
    );
  });

  test('切换日期复用扣款，重新配对行旅录或获取新快照时更新统计', () {
    final cache = GalleryArchiveSpendingCache();
    final history = ArchiveHistoryResult(
      card: null,
      records: [_record(amount: 300, civil: '2026-12-07T08:00:00')],
      importedRecords: const [
        {
          'tu_reader_wallet_transaction': true,
          'tu_reader_amount_fen': -150,
          'currency': 'CNY',
        },
      ],
    );
    const ledger = <GalleryRecord>[];
    const all = GallerySpendingSelection.all();
    final today = GallerySpendingSelection.between(
      DateTime(2026, 12, 7),
      DateTime(2026, 12, 7),
    );
    final original = cache.summary(history, ledger, all);
    expect(original.total, 450);
    final period = cache.summary(history, ledger, today);
    expect(period.total, 300);
    expect(period.undatedCount, 1);
    expect(cache.summary(history, ledger, today), same(period));
    expect(cache.summary(history, ledger, all), same(original));
    final merged = <GalleryRecord>[
      {
        'mergedTuReaderIndexes': <int>[0],
      },
    ];
    expect(cache.summary(history, merged, all).total, 300);
    expect(
      cache
          .summary(
            ArchiveHistoryResult(card: null, records: [_record(amount: 120)]),
            merged,
            all,
          )
          .total,
      120,
    );
  });
  test('only captured debits count, and missing dates cannot enter trends', () {
    final history = ArchiveHistoryResult(
      card: null,
      records: [
        _record(amount: 125, civil: '2026-11-21T23:45:00'),
        _record(amount: 275),
        _record(amount: 500, consume: false),
        _record(amount: 500, entry: true),
        _record(amount: 500, kind: ArchiveRecordKind.process),
        _record(amount: 500, currency: null),
        _record(amount: 500, digits: null),
      ],
    );
    final all = projectGalleryArchiveSpending(history);
    expect(all.currency, GalleryCurrency.cny);
    expect(all.total, 400);
    expect(all.datedTotal, 125);
    expect(all.undatedCount, 1);
    expect(all.rideCount, 2);
    expect(all.daily, {DateTime.utc(2026, 11, 21): 125});
    final ranged = projectGalleryArchiveSpending(
      history,
      selection: GallerySpendingSelection.between(
        DateTime(2026, 11, 21),
        DateTime(2026, 11, 21),
      ),
    );
    expect(ranged.total, 125);
    expect(ranged.dailyAverage, 125);
  });

  test('澳门通已知消费按 MOP 统计，凌晨交易归澳门当地日期', () {
    final fields = {
      'recordNumber': 1,
      'fileSelector': 0xC4,
      'rawBody': [
        0,
        21,
        0,
        0,
        0,
        0,
        0,
        1,
        0x90,
        6,
        0x10,
        0,
        0,
        0,
        0,
        1,
        0x20,
        0x25,
        0x10,
        2,
        0,
        0x58,
        0x12,
      ],
    };
    final history = ArchiveHistoryResult(
      card: _fieldHistory([]).card!.copyWith(cardType: CardTypes.macauPass),
      localCardRecords: [
        LocalCardHistoryRecord(
          cardType: 'macauPass',
          fields: fields,
          batchId: 'sample',
        ),
      ],
    );
    final spending = projectGalleryArchiveSpending(history);
    expect(spending.total, 4000);
    expect(spending.format(spending.total), r'MOP$40.00');
    expect(spending.daily, {DateTime.utc(2025, 10, 2): 4000});
    expect(spending.rideCount, 0);
    final exported = projectArchiveRecords([history]).single;
    expect(exported['amount'], '-40.00');
    expect(exported['source'], '澳门通钱包流水');
    for (final keepSource in [false, true]) {
      for (final keepType in [false, true]) {
        final row = {
          for (final entry in exported.entries)
            if ((keepSource || entry.key != 'source') &&
                (keepType || entry.key != 'record_type'))
              entry.key: entry.value,
        };
        final imported = projectGalleryArchiveSpending(_fieldHistory([row]));
        expect(imported.format(imported.total), r'MOP$40.00');
      }
    }
  });

  test('多笔消费合计溢出时不显示负数，选择其他月份仍可统计', () {
    final history = _fieldHistory([
      for (final time in ['2026-11-01', '2026-11-02', '2026-12-01'])
        {
          'time': time,
          'record_type': '公交',
          'amount': time == '2026-12-01' ? '-1.25' : '-50000000000000000.00',
          'currency': 'CNY',
        },
    ]);
    final all = projectGalleryArchiveSpending(history);
    final november = GallerySpendingSelection.forPeriod(
      GallerySpendingPeriod.month,
      DateTime(2026, 11),
    );
    for (final summary in [
      all,
      all.inRange(november),
      projectGalleryArchiveSpending(history, selection: november),
    ]) {
      expect(summary.total, greaterThanOrEqualTo(0));
      expect(summary.amountOutOfRange, isTrue);
      expect(summary.currency, isNull);
      expect(summary.hasMixedCurrencies, isFalse);
      expect(summary.hasDebits, isTrue);
      expect(summary.daily, isEmpty);
      expect(summary.categories, isEmpty);
    }
    final december = all.inRange(november.shift(1));
    expect(december.amountOutOfRange, isFalse);
    expect(december.total, 125);
    expect(december.rideCount, 1);
    expect(december.currency, GalleryCurrency.cny);
    expect(december.buckets.first.amount, 125);
    final firstDay = all.inRange(
      GallerySpendingSelection.between(DateTime(2026, 11), DateTime(2026, 11)),
    );
    expect(firstDay.total, 5000000000000000000);
  });

  test('混币档案切换到只有一种币种的月份时，直接统计和缓存均恢复该月消费', () {
    final history = _fieldHistory([
      {
        'time': '2026-11-30',
        'record_type': '公共汽电车',
        'amount': '-1.25',
        'currency': 'CNY',
      },
      {
        'time': '2026-12-01',
        'record_type': '地铁',
        'amount': '-100',
        'currency': 'JPY',
      },
      {'currency': 'HKD', 'amount': '-2.00'},
      {'time': '2027-01-04', 'currency': 'USD', 'amount': '-1.05'},
    ]);
    final cache = GalleryArchiveSpendingCache();
    final all = projectGalleryArchiveSpending(history);
    expect(all.currency, isNull);
    expect(all.entries, isEmpty);
    for (final month in [1, 2]) {
      final range = all.inRange(
        GallerySpendingSelection.forPeriod(
          GallerySpendingPeriod.month,
          DateTime(2027, month),
        ),
      );
      expect(range.currency, isNull);
      expect(range.hasDebits, month == 1, reason: '一月有不支持的币种，二月没有扣款');
    }
    const ledger = <GalleryRecord>[];
    for (final (month, currency, total) in [
      (11, GalleryCurrency.cny, 125),
      (12, GalleryCurrency.jpy, 100),
      (11, GalleryCurrency.cny, 125),
    ]) {
      final selection = GallerySpendingSelection.forPeriod(
        GallerySpendingPeriod.month,
        DateTime(2026, month),
      );
      for (final summary in [
        projectGalleryArchiveSpending(history, selection: selection),
        all.inRange(selection),
        cache.summary(history, ledger, selection),
      ]) {
        expect(summary.currency, currency);
        expect(summary.total, total);
        expect(summary.rideCount, 1);
        expect(summary.daily.values.single, total);
        expect(summary.entries.single.date!.month, month);
      }
    }
    for (final selection in [
      const GallerySpendingSelection.all(),
      GallerySpendingSelection.between(
        DateTime(2026, 11, 30),
        DateTime(2026, 12),
      ),
      GallerySpendingSelection.between(
        DateTime(2026, 12),
        DateTime(2027, 1, 4),
      ),
    ]) {
      final summary = cache.summary(history, ledger, selection);
      expect(summary.currency, isNull);
      expect(summary.total, 0);
      expect(summary.entries, isEmpty);
    }
  });

  test('totals do not mix independently captured currencies', () {
    final mixed = projectGalleryArchiveSpending(
      ArchiveHistoryResult(
        card: null,
        records: [
          _record(amount: 200),
          _record(amount: 120, currency: 'JPY', digits: 0),
        ],
      ),
    );
    expect(mixed.currency, isNull);
    expect(mixed.entries, isEmpty);
    expect(mixed.format(mixed.total), '暂不可用');
  });

  test('单独保留未支持的币种时也能区分有消费的月份和空月份', () {
    final all = projectGalleryArchiveSpending(
      _fieldHistory([
        {'time': '2027-01-04', 'currency': 'USD', 'amount': '-1.05'},
      ]),
    );
    for (final month in [1, 2]) {
      final selected = all.inRange(
        GallerySpendingSelection.forPeriod(
          GallerySpendingPeriod.month,
          DateTime(2027, month),
        ),
      );
      expect(selected.hasDebits, month == 1);
      expect(selected.hasMixedCurrencies, isFalse);
      expect(selected.currency, isNull);
    }
  });

  test('天府通原生导出的人民币扣款可裁剪来源与类型，扣次仍不产生金额', () {
    final rows = projectArchiveRecords([
      ArchiveHistoryResult(
        card: _fieldHistory([]).card!.copyWith(cardType: CardTypes.localCard),
        localCardRecords: [
          for (final purse in ['TFT', '1002'])
            LocalCardHistoryRecord(
              walletCurrencyCode: 'CNY',
              cardType: 'localCardTrips',
              batchId: 'sample',
              fields: {
                'profile': 'tft',
                'directory': purse,
                'recordNumber': 1,
                'timestamp': 0,
                'posType': 0x09,
                'terminalCarrier': 13,
                'balanceDelta': purse == 'TFT' ? -200 : 0,
                if (purse == '1002') 'tripDelta': -1,
              },
            ),
        ],
      ),
    ]);
    expect(rows.map((row) => row['amount']), ['-2.00', null]);
    final complete = projectGalleryArchiveSpending(_fieldHistory(rows));
    expect(complete.categories, {'公共汽电车': 200});
    final selected = [
      for (final row in rows)
        {'amount': row['amount'], 'currency': row['currency']},
    ];
    final cropped = projectGalleryArchiveSpending(_fieldHistory(selected));
    expect(cropped.categories, {'其他': 200});
    expect(cropped.entries, hasLength(1));
  });

  test('消费分类沿用行程的应用类型和站点类型，缺少站名的地铁仍计乘车', () {
    final history = ArchiveHistoryResult(
      card: null,
      records: [
        _record(amount: 400, stationType: null, appType: '城市轨道交通'),
        _record(amount: 125, stationType: 'BRT'),
        _record(amount: 200, stationType: '城际铁路'),
        _record(amount: 50, stationType: null),
        _record(amount: 500, typeName: '充值', appType: '公共汽电车'),
      ],
    );
    final spending = projectGalleryArchiveSpending(history);
    expect(spending.categories, {'轨道交通': 600, '公共汽电车': 125, '其他': 50});
    expect(spending.rideCount, 3);
  });

  test('行旅录旧备份时钟越界只保留有效日期，日期无效时不展示时刻', () {
    final summary = projectGalleryArchiveSpending(
      ArchiveHistoryResult(
        card: null,
        importedRecords: [
          for (final time in [
            '2024-04-30T25:00:00',
            '2024-04-30T11:00:60',
            '2024-04-30 12:15',
            '2024-02-31T08:00:00',
          ])
            {
              'tu_reader_wallet_transaction': true,
              'currency': 'CNY',
              'time': time,
              'tu_reader_amount_fen': -150,
            },
        ],
      ),
    );
    expect(summary.total, 600);
    expect(summary.daily, {DateTime.utc(2024, 4, 30): 450});
    expect(summary.undatedCount, 1);
    expect(summary.entries.map((e) => e.record['time']), [
      '12:15',
      null,
      null,
      null,
    ]);
  });

  test('行旅录旧备份的非文本日期、站名与非整数金额不会阻断其他消费', () {
    const row = {
      'tu_reader_wallet_transaction': true,
      'currency': 'CNY',
      'record_type': '消费',
    };
    final summary = projectGalleryArchiveSpending(
      ArchiveHistoryResult(
        card: null,
        importedRecords: const [
          {
            ...row,
            'tu_reader_amount_fen': -150,
            'time': 20240401,
            'station': 12,
            'line': '2号线',
          },
          {...row, 'time': '2024-05-01T08:00:00', 'tu_reader_amount_fen': -150},
          {...row, 'tu_reader_amount_fen': '-150'},
          {...row, 'tu_reader_amount_fen': -1.5},
        ],
      ),
    );
    expect(summary.total, 300);
    expect(summary.undatedCount, 1);
    expect(summary.daily, {DateTime.utc(2024, 5, 1): 150});
    expect(summary.entries.last.record['title'], '2号线');
  });

  test('已保存的 TU 应用关联和 CU 终端可恢复公交费用分类', () {
    const cuDebit = {
      'tu_reader_wallet_transaction': true,
      'tu_reader_protocol': 'CU',
      'record_type': '消费',
      'currency': 'CNY',
    };
    final spending = projectGalleryArchiveSpending(
      ArchiveHistoryResult(
        card: null,
        records: [
          _record(
            amount: 100,
            stationType: null,
            applicationKey: '1A-bus-false|1793664000000|000000000001|null|null',
          ),
          _record(amount: 350, appType: '城市轨道交通'),
          _record(amount: 240, stationType: null),
          _record(
            amount: 500,
            stationType: null,
            applicationKey: '1A-bus-true|1793664000000|000000000001|null|null',
            entry: true,
          ),
        ],
        importedRecords: const [
          {
            ...cuDebit,
            'tu_reader_terminal_hex': '518020000001',
            'tu_reader_amount_fen': -200,
          },
          {
            ...cuDebit,
            'tu_reader_terminal_hex': 'FFFF20000001',
            'tu_reader_amount_fen': -60,
          },
        ],
      ),
    );
    expect(spending.categories, {'公共汽电车': 300, '轨道交通': 350, '其他': 300});
    expect(spending.total, 950);
    expect(spending.rideCount, 3);
  });

  test('重庆一票制设施的三笔扣款各计一次乘行并显示设施名称', () {
    final summary = projectGalleryArchiveSpending(
      ArchiveHistoryResult(
        card: null,
        records: [
          _record(amount: 100, busLine: '703', civil: '2025-07-12T10:34:39'),
          _record(amount: 200, busLine: '704', civil: '2025-07-12T10:08:56'),
          _record(amount: 200, busLine: '704', civil: '2025-07-12T10:00:28'),
          _record(amount: 100, kind: ArchiveRecordKind.bus),
        ],
      ),
    );
    expect(summary.total, 500);
    expect(summary.rideCount, 3);
    expect(summary.entries.map((entry) => entry.record['title']), [
      '凯旋路电梯',
      '皇冠大扶梯',
      '皇冠大扶梯',
    ]);
    expect(
      summary.entries.map((entry) => entry.record['kind']),
      everyElement('facility'),
    );
    expect(summary.categories, {'其他': 500});
  });

  test('旧钱包没有进站开关时仍按明确方向排除非零进站金额，且字段导回统计一致', () async {
    for (final (start, end) in [
      ('进站', '出站'),
      ('进闸', '出闸'),
      ('上车', '下车'),
      ('进场', '出场'),
    ]) {
      final data = jsonDecode(
        CardSessionSnapshot(
          context: cnyContext,
          trips: [
            for (final entry in [true, false])
              TransitTrip(
                time: DateTime.utc(2026, 10, 1, 8, entry ? 0 : 30),
                terminalId: entry ? '100000000001' : '100000000002',
                sequence: entry ? 10 : 11,
                amountFen: entry ? 500 : 300,
                overdraftLimitFen: 0,
                isConsume: true,
                typeName: '消费',
                rideStatusName: entry ? start : end,
                appTypeName: start == '上车' ? '公共汽电车' : '城市轨道交通',
              ),
          ],
        ).encode(),
      );
      for (final row in data['trips'] as List) {
        row.remove('isEntry');
      }
      final payload = jsonEncode(data);
      final batch = ArchiveBatchEvidence(
        id: 'old',
        readAt: 1,
        storedParseVersion: 1,
        origin: 'test',
        timeSource: 'captured',
        decoded: CardSessionSnapshot.decodeResult(payload),
        issues: const [],
      );
      final original = ArchiveHistoryResult(
        card: null,
        batches: [batch],
        records: ArchiveHistory.projectRecords([batch]),
      );
      expect(original.records, hasLength(2));
      final stats = projectGalleryArchiveSpending(original);
      expect(stats.total, 300, reason: start);
      expect(stats.rideCount, 1, reason: start);
      final restored = await reimportArchiveFields(payload);
      expect(projectGalleryArchiveSpending(restored).total, 300, reason: start);
      expect(
        restored.importedRecords.map((r) => r['amount_raw']),
        unorderedEquals(['500', '300']),
      );
    }
  });

  test('仅一票制设施保留标为上车的实际扣款', () {
    final summary = projectGalleryArchiveSpending(
      ArchiveHistoryResult(
        card: null,
        records: [
          _record(amount: 150, entry: true, busLine: '701'),
          _record(amount: 160, entry: true, busLine: '702'),
        ],
      ),
    );
    expect(summary.total, 150);
    expect(summary.rideCount, 1);
    expect(summary.entries.single.record['title'], '长江索道');
  });
}

TUnionTripRecord _cycleDebit() => TUnionTripRecord(
  typeCode: 6,
  terminalId: '0000300000000001',
  appTypeCode: 2,
  lineStationCode: '00010002000300',
  amountFen: 200,
  balanceFen: 9000,
  time: DateTime.utc(2026, 10, 1, 8),
);

TransitTrip _cycleWallet(
  TUnionTripRecord debit, {
  Currency currency = Currency.cny,
  bool consume = true,
}) => TransitTrip(
  sequence: 2,
  time: debit.time,
  terminalId: debit.terminalId,
  amountFen: 200,
  overdraftLimitFen: 0,
  isConsume: consume,
  typeName: consume ? '消费' : '未知',
  currency: currency,
  matchedProcessTrip: debit,
);

ArchiveHistoryResult _fieldHistory(List<Map<String, dynamic>> rows) =>
    ArchiveHistoryResult(
      card: const SavedCard(
        id: 'fields',
        cardFingerprint: 'json-import:fields',
        cardType: CardTypes.importedJson,
        identificationSource: 'json_import',
        createdAt: 1,
        updatedAt: 1,
      ),
      importedRecords: rows,
    );

ArchiveHistoryRecord _record({
  required int amount,
  String? currency = 'CNY',
  int? digits = 2,
  String? civil,
  String? busLine,
  String? stationType = '地铁',
  String? appType,
  String? typeName,
  String? applicationKey,
  bool consume = true,
  bool entry = false,
  ArchiveRecordKind kind = ArchiveRecordKind.transaction,
}) => ArchiveHistoryRecord(
  kind: kind,
  fields: {
    'amountFen': amount,
    'consume': consume,
    'isEntry': entry,
    'typeName': ?typeName,
    'appTypeName': ?appType,
    'displayApplicationKey': ?applicationKey,
    if (busLine == null)
      'stationType': stationType
    else ...{
      'cityCode': '6900',
      'appTypeName': '公共汽电车',
      'lineLabel': busLine,
    },
    if (civil != null)
      'capturedTimes': {
        'time': {'civil': civil},
      },
  },
  context: ArchiveContext(currencyCode: currency, minorUnitDigits: digits),
  sources: const [],
);
