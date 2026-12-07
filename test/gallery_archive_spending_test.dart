import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/domain/archive_context.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/gallery/gallery_archive_spending.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_spending.dart';

void main() {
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
    expect(exported['amount'], r'-MOP$40.00');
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

  test('天府通原生导出的人民币扣款可裁剪来源与类型，扣次仍不产生金额', () {
    final rows = projectArchiveRecords([
      ArchiveHistoryResult(
        card: _fieldHistory([]).card!.copyWith(cardType: CardTypes.localCard),
        localCardRecords: [
          for (final purse in ['TFT', '1002'])
            LocalCardHistoryRecord(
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
    expect(rows.map((row) => row['amount']), ['-¥2.00', null]);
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
