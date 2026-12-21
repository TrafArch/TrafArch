import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/expert/expert_transactions.dart';

void main() {
  test('按本次快照还原钟面与终端，跳过损坏行且不把缺失币种补成人民币', () {
    final row = {
      'time': DateTime.utc(2024, 4, 30, 18).millisecondsSinceEpoch,
      'capturedTimes': {
        'time': {'civil': '2024-05-01T02:00:00+08:00'},
      },
      'amountFen': 160,
      'consume': true,
      'typeName': '消费',
      'sequence': 23,
      'terminalId': 'ABCD',
      'rawHex': 'CAFE',
      'cityName': '原城市',
      'location': {'cityCode': '2900', 'ruleId': '原规则'},
    };
    final snapshot = CardSessionSnapshot.decode(
      jsonEncode({
        'v': 3,
        'parseVersion': 1,
        'context': {},
        'trips': [
          {'sequence': 23},
          row,
          {...row, 'sequence': 24, 'capturedTimes': null},
          {
            ...row,
            'sequence': 25,
            'capturedTimes': {
              'time': {'civil': '2024-02-30T01:00:00'},
            },
          },
        ],
        'rails': [],
        'buses': [],
        'cycle': [],
        'rawEvidence': [],
      }),
    )!;
    final entries = recoveredExpertTransactions(snapshot, null);
    expect(entries.map((e) => e.sequence), ['23', '24', '25']);
    expect(entries.map((e) => e.time), ['2024-05-01 02:00:00', '未知', '未知']);
    expect(entries.first.amount, '160 分（币种未知）');
    expect(entries.first.location, contains('原规则'));
    expect(entries.first.location, contains('原城市'));
  });

  test('只有当次原始解析结果时保留金额原值与类型，不猜消费方向', () {
    final entries = recoveredExpertTransactions(null, {
      'transactions': [
        null,
        {'rawType': 6},
        {
          'sequence': 0,
          'terminalId': 'ABC',
          'amountFen': 0,
          'rawType': 6,
          'time': '2024-04-01T08:30:00.000',
          'rawHex': '00 01',
        },
      ],
    });
    final row = entries.single;
    expect(row.sequence, '0');
    expect(row.time, '2024-04-01 08:30:00');
    expect(row.amount, '0 分（币种未知）');
    expect(row.type, '0x06');
    expect(row.raw, '00 01');
    expect(row.location, '未知');
  });
}
