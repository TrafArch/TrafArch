import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/scan/application/local_card_reader.dart';
import 'package:transit_card_analyzer/features/trips/local_card_trip_presenter.dart';

void main() {
  test('武汉通逐应用探测显示原文的卡内序号并区分文件槽', () async {
    final bytes = List.filled(23, 0)
      ..[1] = 158
      ..[8] = 100
      ..[9] = 6;
    final scan = await LocalCardReader((cmd) async {
      final hex = cmd.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      return switch (hex) {
        '00a40400094150312e5748435443' => [0x90, 0],
        '00b201c500' => [...bytes, 0x90, 0],
        _ => [0x6a, 0x82],
      };
    }).read();
    final detail = describeLocalTrip(
      scan!.readResult.trips.single,
      currencySymbol: '¥',
      profile: LocalTripProfile.wuhan,
    ).info;
    expect(detail.title, '消费 · 卡内交易序号 158');
    expect(detail.fields, contains(('文件记录号', '1')));
    expect(detail.fields, contains(('卡内交易序号', '158')));
  });

  test('武汉通旧档案按原文恢复卡内序号，缺少完整原文时显示未知', () {
    for (final (raw, expected) in [
      ([1, 2, ...List.filled(21, 0)], '258'),
      ([0, 0, ...List.filled(21, 0)], '0'),
      ([300, 1, ...List.filled(21, 0)], '未知'),
      ([0], '未知'),
      (null, '未知'),
    ]) {
      final record = restoreLocalTripRecord({
        'recordNumber': 3,
        'timestamp': 0,
        'statusCode': 0,
        'rawBody': raw,
      }, profile: LocalTripProfile.wuhan)!;
      final detail = describeLocalTrip(
        record,
        currencySymbol: '¥',
        profile: LocalTripProfile.wuhan,
      ).info;
      expect(detail.fields, contains(('文件记录号', '3')));
      expect(detail.fields, contains(('卡内交易序号', expected)));
      expect(detail.title, isNot(contains('序号 3')));
    }
  });
}
