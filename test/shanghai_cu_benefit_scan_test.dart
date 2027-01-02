import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/protocols/transit/multiapp/application_evidence.dart';

import 'support/hex_fixture.dart';
import 'support/reader_cu.dart';

const _start = '01020305010830000000000000000000';
const _month = '012405010830000000000001581B0000';
const _extra = '0500000000000000000001850A1E0000';
const _sides = ['00B2018C10', '00B204A410', '00B205A410'];

Future<ApplicationEvidence> _scan(
  List<String> requested,
  Map<String, String> responses, {
  int city = 0x20,
  int count = 3,
}) async {
  final public = cuPublicFile()
    ..[2] = city
    ..[3] = 0;
  final replies = {
    '00B095001E': toHex(public),
    '805C000204': '000001F4',
    for (var i = 1; i <= count; i++)
      '00B2${hexByte(i)}C417': toHex(
        cuRecord(time: [8, 0x30, count - i])..[1] = i,
      ),
    ...responses,
  };
  var selected = false;
  final result = await LocalCardReader((apdu) async {
    final cmd = toHex(apdu);
    if (apdu[1] == 0xA4) {
      selected = cmd == '00A4040009A0000000038698070100';
      if (selected || cmd == '00A40000023F0000') return [0x90, 0];
    }
    if (selected) {
      if (apdu[1] == 0xB2 && apdu.last == 16) requested.add(cmd);
      if (replies[cmd] case final data?) return okHex(data);
    }
    return [0x6A, 0x82];
  }).read();
  return result!.applications.singleWhere((a) => a.appId == 'cu');
}

void main() {
  test('上海 CU 辅助记录留在应用证据中，不新增交易，重复槽停止', () async {
    final requested = <String>[];
    final cu = await _scan(requested, {
      '00B2028410': _start,
      '00B2028C10': _month,
      '00B2018C10': _start,
      '00B2013C10': _extra,
      '00B2023C10': _extra,
    });
    expect(requested, [
      '00B2028410',
      '00B2028C10',
      ..._sides,
      '00B2013C10',
      '00B2023C10',
    ]);
    expect(cu.observations['benefit.sh.11.1'], _start);
    expect(cu.recordCount, 3);
    expect(cu.balanceFen, 500);
    final saved = cu.toJson()['observations'] as Map;
    expect(saved['benefit.sh.07.1'], _extra);
    expect(saved['benefit.sh.07.2'], isNull);
    expect(saved['benefit.sh.10.2'], _start);
    expect(saved['benefit.sh.11.2'], _month);
  });

  test('上海 CU 充值槽不截断重读；填充、短响应和辅助拒绝不改变钱包', () async {
    final requested = <String>[];
    final cu = await _scan(requested, {
      '00B2018417': toHex(cuRecord(recharge: true)),
      '00B2028417': toHex(cuRecord(recharge: true)..[1] = 2),
      '00B2028410': _start,
      '00B2028C10': 'FF' * 16,
      '00B2013C10': _extra.substring(2),
    });
    expect(requested, ['00B2028C10', ..._sides, '00B2013C10']);
    expect(
      cu.observations.keys.where((k) => k.startsWith('benefit.')),
      isEmpty,
    );
    expect(cu.recordCount, 5);
    expect(cu.readError, isNull);
    requested.clear();
    final rejected = await _scan(requested, {});
    expect(rejected.recordCount, 3);
    expect(rejected.readError, isNull);
    expect(requested, ['00B2028410', '00B2028C10', ..._sides, '00B2013C10']);
  });

  test('非上海或无消费 CU 不读取上海辅助文件，逐笔记录不超过消费数', () async {
    final requested = <String>[];
    await _scan(requested, {}, city: 0x21);
    await _scan(requested, {}, count: 0);
    expect(requested, isEmpty);
    await _scan(requested, {'00B2013C10': _extra}, count: 1);
    expect(requested, ['00B2028410', '00B2028C10', ..._sides, '00B2013C10']);
  });
}
