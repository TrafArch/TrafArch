import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/expert/recovered_process_evidence.dart';
import 'package:transit_card_analyzer/features/expert/recovered_raw_evidence.dart';
import 'package:transit_card_analyzer/features/recovery/recovery_state.dart';

void main() {
  final cycle = {
    'typeCode': 4,
    'appTypeCode': 1,
    'terminalId': '1234',
    'lineStationCode': '00112233445566',
    'time': DateTime.utc(2024, 4, 30, 18).millisecondsSinceEpoch,
    'capturedTimes': {
      'time': {'civil': '2024-05-01T02:00:00+08:00'},
    },
    'cityCode': '1000',
    'capturedDisplay': {'cityName': '原城市'},
    'amountFen': 200,
    'balanceFen': 1400,
    'rawHex': 'CAFE',
  };
  CardSessionSnapshot capture(List<Object> cycles, {Map? context}) =>
      CardSessionSnapshot.decode(
        jsonEncode({
          'v': 3,
          'parseVersion': 1,
          'trips': [],
          'context': context ?? {},
          'rails': [],
          'buses': [],
          'cycle': cycles,
          'rawEvidence': [
            {
              'kind': 'tu_process_record',
              'sfi': 0x1E,
              'recordNumber': 5,
              'recordNumberIsReliable': true,
              'rawHex': '70 02 ca fe',
            },
          ],
        }),
      )!;

  test('辅助帧和过程列表均无有效行时，专家页仍展示同次快照里的原文', () {
    final snapshot = capture([cycle]);
    final data = jsonDecode(snapshot.encode()) as Map<String, dynamic>;
    (data['rawEvidence'] as List).add({
      'kind': 'physical_frame',
      'command': [0, 164],
      'response': [144, 0],
    });
    const decoded = {
      'processRecords': [
        {'sfi': 30, 'recordNumber': 1, 'rawHex': 'xx'},
      ],
    };
    final restored = RecoveryCapture.fromJson({
      'readAt': '2026-12-01T00:00:00Z',
      'summary': {'decoded': decoded},
      'frames': [
        {
          'command': [256],
        },
      ],
      'snapshotJson': jsonEncode(data),
    });
    final raw = recoveredRawEvidence(restored);
    expect(raw.log, ['>> 00 A4\n<< 90 00']);
    expect(raw.records.single, contains('记录 5'));
    final process = recoveredProcessEvidence(
      CardSessionSnapshot.decode(restored.snapshotJson!),
      decoded,
      includeShanghaiOverdraft: false,
    );
    expect(process.records.single.recordNumber, 5);
    expect(process.records.single.trip?.amountFen, 200);
    expect(restored.snapshotJson, jsonEncode(data));
  });

  test('恢复过程记录按本次载荷匹配模板、钟面与城市，跳过损坏行，不推测币种', () {
    final evidence = recoveredProcessEvidence(
      capture([
        {'typeCode': 4},
        cycle,
      ]),
      null,
      includeShanghaiOverdraft: false,
    );
    final record = evidence.records.single;
    expect(record.rawHex, '70 02 CA FE');
    expect(record.recordNumber, 5);
    expect(record.recordNumberIsReliable, isTrue);
    expect(record.trip!.terminalId, '1234');
    expect(
      evidence.values.processRecordSubtitle(record),
      '20240501020000 · 200 分（币种未知）',
    );
    expect(evidence.values.cityCell(record.trip!.cityCode), '(1000)原城市');
    expect(evidence.values.balanceCell(1400), '(00000578)1400 分（币种未知）');
  });

  test('恢复过程记录只对明确上海 TU 人民币余额按当前选项扣除透支额度', () {
    final snapshot = capture(
      [
        {...cycle, 'capturedTimes': null},
      ],
      context: {
        'systemId': 'shanghai_tunion',
        'currencyCode': 'CNY',
        'minorUnitDigits': 2,
      },
    );
    for (final include in [false, true]) {
      final evidence = recoveredProcessEvidence(
        snapshot,
        null,
        includeShanghaiOverdraft: include,
      );
      final record = evidence.records.single;
      expect(evidence.values.processRecordSubtitle(record), '未知 · 2.00 元');
      expect(evidence.values.amountCell(200), '(000000c8)2.0元');
      expect(
        evidence.values.balanceCell(1400),
        include ? '(00000578)14.0元' : '(00000578)6.0元',
      );
      expect(record.trip!.balanceFen, 1400);
    }
  });

  test('恢复过程记录中整份文件不可借用编号记录的轨道解码', () {
    final original = jsonDecode(capture([]).encode()) as Map;
    original['rails'] = [
      {'status': 2, 'rawHex': 'CAFE'},
    ];
    for (final number in [null, 1, 0]) {
      original['recordProvenance'] = {
        if (number != null)
          'rails[0]': {'sfi': 0x1A, 'recordNumber': number, 'rawHex': 'CAFE'},
      };
      final snapshot = CardSessionSnapshot.decode(jsonEncode(original))!;
      final evidence = recoveredProcessEvidence(snapshot, {
        'processRecords': [
          {'sfi': 0x1A, 'recordNumber': 0, 'rawHex': 'CA FE'},
        ],
      }, includeShanghaiOverdraft: false);
      expect(
        evidence.records.single.railTransit,
        number == 0 ? same(snapshot.rails.single) : isNull,
      );
    }
  });

  test('恢复过程记录不拼接冲突字段、未匹配字节或其他文件，保留原始顺序', () {
    final evidence = recoveredProcessEvidence(
      capture([
        cycle,
        {...cycle, 'amountFen': 100},
      ]),
      {
        'processRecords': [
          {'sfi': 0x1E, 'recordNumber': 2, 'rawHex': 'CA FE'},
          {'sfi': 0x18, 'recordNumber': 1, 'rawHex': 'CA FE'},
          {'sfi': 0x1A, 'recordNumber': 1, 'rawHex': '1g'},
          {'sfi': 0x1E, 'recordNumber': 3, 'rawHex': '11 22'},
          {'sfi': 0x1A, 'recordNumber': 0, 'rawHex': 'CA FE'},
        ],
      },
      includeShanghaiOverdraft: true,
    );
    expect(evidence.records.map((r) => r.recordNumber), [2, 3, 0]);
    expect(evidence.records.every((r) => !r.isDecoded), isTrue);
    expect(evidence.records.first.recordNumberIsReliable, isFalse);
    expect(evidence.records.last.recordName, contains('整体数据'));
    expect(evidence.values.cityCell('1000'), '(1000)未知城市');
  });
}
