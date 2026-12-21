import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_controller.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_history.dart';
import 'package:transit_card_analyzer/features/archive/application/archive_record_count.dart';
import 'package:transit_card_analyzer/features/archive/application/card_records_export.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/features/archive/data/card_repository.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_types.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/features/scan/domain/card_read_outcome.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/platform/storage/log_exporter.dart';
import 'package:transit_card_analyzer/protocols/transit/card_parser.dart';
import 'package:transit_card_analyzer/protocols/transit/local/apdu_exchange.dart';
import 'package:transit_card_analyzer/protocols/transit/local/cards/macau_pass_card.dart';
import 'package:transit_card_analyzer/protocols/transit/local/local_card_models.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

import 'support/test_database.dart';

const _wallet = '1234567890';
const _raw = [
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
  0,
  0,
  0,
  0,
  0x12,
  0x34,
  0x20,
  0x25,
  0x10,
  0x02,
  0x10,
  0x58,
  0x12,
];
final _instant = DateTime.utc(2025, 10, 2, 2, 58, 12).millisecondsSinceEpoch;

Map<String, dynamic> _row(List<int> bytes, int slot) => {
  'recordNumber': slot,
  'fileSelector': 0xC4,
  'timestamp': 123,
  'rawBody': bytes,
};

Map<String, dynamic> _section(
  List<Map<String, dynamic>> rows, {
  String wallet = _wallet,
}) => {
  'macauPass': {'cardNumber': wallet, 'currencyCode': 'MOP', 'records': rows},
};

Map<String, dynamic> _application(List<Map<String, dynamic>> rows) => {
  'applicationEvidence': [
    {
      'appId': 'macau',
      'confirmed': true,
      'cardNumber': _wallet,
      'payload': {
        'kind': 'read_result',
        'cardNumber': _wallet,
        'records': [
          for (final row in rows)
            {...row, 'label': '澳门通交易记录', 'balanceDelta': 0},
        ],
      },
    },
  ],
};

ArchiveHistoryResult _history(
  List<Map<String, dynamic>> snapshots, {
  int? lastCount,
}) => ArchiveHistory.project(
  ArchiveRows(
    card: SavedCard(
      id: 'card',
      cardFingerprint: 'local_card::$_wallet',
      cardType: CardTypes.macauPass,
      identificationSource: 'parser_only',
      createdAt: 0,
      updatedAt: 0,
      transactionCount: lastCount,
    ),
    batches: [
      for (var i = 0; i < snapshots.length; i++)
        CardReadBatch(
          id: 'read-$i',
          cardId: 'card',
          cardFingerprint: 'local_card::$_wallet',
          readAt: i + 1,
          parseVersion: 1,
          payloadJson: CardSessionSnapshot(extensions: snapshots[i]).encode(),
        ),
    ],
  ),
);

void main() {
  test('旧原码以澳门时钟恢复，同笔换槽不重复，钱包或原码不同各自保留', () {
    final otherTerminal = [..._raw]..[15] = 0x35;
    final history = _history([
      _section([_row(_raw, 1)]),
      _application([_row(_raw, 2), _row(otherTerminal, 3)]),
      _section([_row(_raw, 1)], wallet: '8080808080'),
    ]);
    expect(history.localCardRecords, hasLength(3));
    expect(
      history.localCardRecords.map((row) => row.fields['walletCardNumber']),
      unorderedEquals([_wallet, _wallet, '8080808080']),
    );
    expect(
      history.localCardRecords.map((row) => row.batchId),
      unorderedEquals(['read-1', 'read-1', 'read-2']),
    );
    for (final row in history.localCardRecords) {
      expect(row.cardType, 'macauPass');
      expect(row.fields['balanceDelta'], -4000);
      expect(row.fields['statusCode'], 21);
      expect(row.fields['posType'], 6);
      expect(row.fields['timestamp'], _instant);
      expect(row.fields['utc'], isTrue);
    }
    expect(
      history.localCardRecords.map((r) => r.fields['terminalHex']),
      unorderedEquals(['000000001234', '000000001234', '000000001235']),
    );
    expect(
      history
          .batches
          .last
          .decoded
          .snapshot!
          .extensions['macauPass']['records'][0]['timestamp'],
      123,
    );
    expect(ArchiveRecordCount.fromHistory(history).savedRecordCount, 3);
  });

  test('全零、短原码、无效字节不投影；未知金额及无效日期保留原码', () {
    final unknown = [..._raw]..[9] = 0x7F;
    final zero = [..._raw]
      ..[7] = 0
      ..[8] = 0;
    final badDate = [..._raw]..[19] = 0x32;
    final badByte = [..._raw]..[0] = -1;
    final history = _history([
      _section([
        _row(List.filled(23, 0), 1),
        _row([1, 2], 2),
        _row(unknown, 3),
        _row(zero, 4),
        _row(badDate, 5),
        _row(badByte, 6),
      ]),
    ]);
    final rows = history.localCardRecords;
    expect(rows, hasLength(3));
    expect(
      rows
          .singleWhere((row) => row.fields['posType'] == 0x7F)
          .fields['balanceDelta'],
      isNull,
    );
    expect(
      rows
          .singleWhere((row) => row.fields['recordNumber'] == 4)
          .fields['balanceDelta'],
      0,
    );
    expect(
      rows
          .singleWhere((row) => row.fields['recordNumber'] == 5)
          .fields['timestamp'],
      isNull,
    );
    expect(
      rows
          .singleWhere((row) => row.fields['recordNumber'] == 5)
          .fields['rawBody'],
      badDate,
    );
  });

  test('已读旧空槽不会作为历史交易，未取得记录的历史余额快照保留未知', () {
    final blank = _history([
      _section([_row(List.filled(23, 0), 1)]),
    ], lastCount: 1);
    expect(blank.localCardRecords, isEmpty);
    expect(ArchiveRecordCount.fromHistory(blank).savedRecordCount, 0);
    expect(buildArchiveHistoryExport([blank]), contains('行程记录：（无）'));
    final unread = _history([_section([])]);
    expect(buildArchiveHistoryExport([unread]), contains('未能确认澳门通交易记录'));
    final mixed = _history([
      _section([_row(List.filled(23, 0), 1)]),
      _section([]),
    ]);
    expect(buildArchiveHistoryExport([mixed]), contains('未能确认澳门通交易记录'));
    expect(
      ArchiveRecordCount.fromHistory(_history([_section([])])).savedRecordCount,
      isNull,
    );
  });

  test('新澳门通快照写明版本、原码、序号、终端、金额和 UTC 时间', () async {
    final controller = ArchiveController(
      CardRepository(testDatabase()),
      const MethodChannelLogExporter(),
      (_) {},
    );
    addTearDown(controller.dispose);
    final info = CardInfo()
      ..isMacauPass = true
      ..cardNumber = _wallet
      ..currencyCode = 'MOP';
    final records = <ApduRecord>[];
    await MacauPassCard(
      ApduExchange(
        transceive: (command) async => switch (command[1]) {
          0xB0 => [0x6A, 0x82],
          0x5C => [0, 0, 0, 0xA5, 0x90, 0],
          0xB2 when command[2] == 1 => [..._raw, 0x90, 0],
          0xB2 => [0x6A, 0x83],
          _ => throw StateError('unexpected read command'),
        },
      ),
    ).readBalanceAndRecords(info, records);
    final extras = CardExtras();
    void stage(List<ApduRecord> rows) {
      final card = ParsedCard(
        parserId: CardParserIds.localCard,
        parserName: '澳门通',
        info: const TUnionCardInfo(),
        transactions: const [],
        localCard: ReadResult(info: info, records: rows, extras: extras),
      );
      controller.stage(
        ScanPresentation(TransitReadOutcome(card), KnowledgeBase.empty()),
        'read',
        DateTime.utc(2026),
        const [],
      );
    }

    stage(records);
    final captured = CardSessionSnapshot.decode(
      controller.pending!.sessionDataJson!,
    )!;
    expect(captured.context.timeZoneOffsetMinutes, 480);
    expect(captured.context.clockBasis, 'Asia/Macau');
    expect(captured.context.currencyCode, 'MOP');
    final section = captured.extensions['macauPass'];
    expect(section['version'], 2);
    expect(controller.pending!.transactionCount, 1);
    final row = (section['records'] as List).single;
    expect(row['balanceDelta'], -4000);
    expect(row['timestamp'], _instant);
    expect(row['terminalHex'], '000000001234');
    expect(row['posType'], 6);
    expect(row['statusCode'], 21);
    expect(row['rawBody'], _raw);
    stage([]);
    expect(controller.pending!.transactionCount, isNull);
    extras.slots['macau.recordsObserved'] = true;
    stage([]);
    expect(controller.pending!.transactionCount, 0);
    final empty = CardSessionSnapshot.decode(
      controller.pending!.sessionDataJson!,
    )!.extensions;
    expect(
      ArchiveRecordCount.fromHistory(_history([empty])).savedRecordCount,
      0,
    );
    extras.slots['macau.recordIssue'] = '澳门通交易记录长度异常';
    stage([]);
    expect(controller.pending!.transactionCount, isNull);
  });
}
