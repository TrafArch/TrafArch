import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_records_json.dart';
import 'package:transit_card_analyzer/features/archive/application/card_records_export.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';

// Legacy snapshots preserve the 23-byte body and the physical file slot.
Map<String, dynamic> _fields(int type, int tenths, {int prefix = 0}) => {
  'recordNumber': 4,
  'fileSelector': 0xC4,
  'timestamp': 0,
  'rawBody': [
    0x01,
    0x02,
    0,
    0,
    0,
    prefix,
    0,
    tenths >> 8,
    tenths & 255,
    type,
    0x00,
    0x10,
    0x00,
    0xAB,
    0x00,
    0x08,
    0x20,
    0x25,
    0x10,
    0x02,
    0x00,
    0x05,
    0x12,
  ],
};

void main() {
  test('澳门通旧快照恢复澳门当地日期、两种序号及澳门元流水', () {
    final fields = _fields(0x06, 400);
    final profile = localTripProfileOf(fields, cardType: 'macauPass');
    final record = restoreLocalTripRecord(fields, profile: profile)!;
    final trip = describeLocalTrip(
      record,
      currencySymbol: '¥',
      profile: profile,
    );
    expect(trip.mode, TripModeFilter.other);
    expect(trip.info.sourceLabel, '澳门通钱包流水');
    expect(trip.info.timeText, '2025-10-02 00:05:12');
    expect(trip.dateText, '2025-10-02');
    expect(
      trip.journeyEvent!.endpoint.time,
      DateTime.utc(2025, 10, 1, 16, 5, 12),
    );
    expect(trip.info.isConsume, isTrue);
    expect(trip.info.amountText, r'-MOP$40.00');
    expect(
      trip.info.fields,
      containsAll([
        ('文件记录号', '4'),
        ('卡内交易序号', '258'),
        ('交易类型码', '0x06'),
        ('终端 HEX', '001000AB0008'),
      ]),
    );
    expect(trip.info.rawHex, startsWith('0102000000'));
  });

  test('澳门通 JSON 和文本导出保留充值、零额消费和未知金额', () {
    final fields = [
      _fields(0x02, 1000),
      _fields(0x09, 0),
      _fields(0x77, 400),
      _fields(0x06, 400, prefix: 1),
    ];
    final history = ArchiveHistoryResult(
      card: const SavedCard(
        id: 'm',
        cardFingerprint: 'local_card::m',
        cardType: 'macau_pass',
        identificationSource: 'parser_only',
        createdAt: 0,
        updatedAt: 0,
      ),
      localCardRecords: [
        for (final item in fields)
          LocalCardHistoryRecord(
            cardType: 'macauPass',
            batchId: 'read',
            fields: item,
          ),
      ],
    );
    final rows = projectArchiveRecords([history]);
    expect(rows, hasLength(4));
    expect(rows.map((r) => r['record_type']), ['充值', '消费', '交易（0x77）', '消费']);
    expect(rows.map((r) => r['amount']), [
      r'+MOP$100.00',
      r'MOP$0.00',
      null,
      null,
    ]);
    expect(rows.map((r) => r['amount_raw']), ['10000', '0', null, null]);
    expect(
      rows.every(
        (r) =>
            r['currency'] == 'MOP' && r['station'] == null && r['line'] == null,
      ),
      isTrue,
    );
    expect(rows.first['time'], '2025-10-02 00:05:12+08:00');
    expect(rows.first['time_basis'], 'UTC+08:00');
    expect(rows.first['terminal'], '001000AB0008');
    final exported = buildArchiveHistoryExport([history]);
    expect(exported, contains(r'+MOP$100.00'));
    expect(exported, contains(r'MOP$0.00'));
    expect(exported, contains('金额未知'));
    expect(exported, contains('卡内交易序号'));
    expect(exported, contains('0x77'));
  });
}
