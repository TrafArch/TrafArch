import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/archive/domain/card_session_snapshot.dart';
import 'package:transit_card_analyzer/features/expert/expert_city_union.dart';
import 'package:transit_card_analyzer/protocols/transit/city_union/city_union_models.dart';

void main() {
  final file = {
    'kind': 'cu_file',
    'sfi': '0x1A',
    'recordNumber': 7,
    'recordKind': 'foreignConsumption',
    'rawHex':
        '00 01 00 00 00 00 00 03 E8 06 12 34 56 78 90 12 20 24 05 01 08 30 00',
    'fields': [
      {'name': '交易类型', 'decoded': '06', 'rawHex': '06', 'note': '消费'},
      {'name': '终端', 'error': '非 BCD', 'rawHex': 'AB CD'},
      {'name': 1, 'rawHex': '00'},
    ],
  };
  CardSessionSnapshot capture(Map candidate) => CardSessionSnapshot.decode(
    jsonEncode({
      'v': 3,
      'parseVersion': 1,
      'context': {},
      'trips': [],
      'cycle': [],
      'rails': [],
      'buses': [],
      'rawEvidence': [
        file,
        {'kind': 'tu_process_record', 'sfi': 0x1A},
      ],
      'recordProvenance': {'cuBalanceFen': 850},
      'cuProjection': {
        'version': 1,
        'transactions': [
          {
            'sfi': 0x1A,
            'record': candidate,
            'location': {
              'status': 'matched',
              'candidates': [
                {
                  'userOverride': false,
                  'code': '8000',
                  'line': '1号线',
                  'station': '原站名',
                },
              ],
            },
          },
        ],
      },
    }),
  )!;
  test('CU 专家恢复优先保留当次交易角色、记录号、字段注释和站名', () {
    final snapshot = capture(file);
    final evidence = recoveredCityUnionEvidence(snapshot, null);
    expect(evidence.balanceFen, 850);
    final view = evidence.files.single;
    expect(view.source(1), '0x1A · 记录 7');
    expect(view.kind, CityUnionTransactionKind.foreignConsumption);
    expect(view.rows, [
      ['交易类型', '06（消费）'],
      ['终端', 'AB CD（非 BCD）'],
      ['站点（终端解析）', '1号线 · 原站名'],
      ['原始数据', file['rawHex']],
    ]);
  });

  test('CU 专家恢复不借用其他记录的站名，缺少物理号不假定顺序', () {
    for (final changed in [
      {'recordNumber': 6},
      {'rawHex': 'ABCD'},
      {'recordKind': 'recharge'},
    ]) {
      final snapshot = capture({...file, ...changed});
      final view = recoveredCityUnionEvidence(snapshot, null).files.single;
      expect(view.rows.expand((r) => r), isNot(contains('1号线 · 原站名')));
    }
    final evidence = recoveredCityUnionEvidence(null, {
      'cityUnionFiles': [
        {'sfi': '0xA1', 'rawHex': '00'},
        {
          'sfi': '0x10',
          'rawHex': 'CA FE',
          'errors': ['仅原文'],
        },
        {'sfi': '0x06', 'rawHex': 10},
      ],
      'info': {'balanceFen': 4200},
    });
    expect(evidence.balanceFen, isNull);
    final raw = evidence.files.single;
    expect(raw.source(1), contains('展示序号 1'));
    expect(raw.kind, isNull);
    expect(raw.rows.first, ['说明', '仅原文']);
  });
}
