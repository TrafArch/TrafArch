import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/transit_analysis/monthly_benefits.dart';
import 'package:transit_card_analyzer/features/transit_analysis/transaction_scene.dart';
import 'package:transit_card_analyzer/features/transit_analysis/transfer_benefits.dart';

final _date = DateTime.utc(2026, 4, 2);

BenefitRide _ride(
  String city, {
  int? debit = 300,
  int minute = 0,
  int second = 0,
  bool local = false,
  String batch = 'capture',
  int? cardType = 1,
  String? issuer,
  DateTime? time,
  String line = '01',
  bool finished = true,
  String? raw,
  TransactionScene scene = TransactionScene.metro,
}) {
  final tu = !local && city != '2000';
  final clock = time ?? DateTime.utc(2026, 4, 2, 8, minute, second);
  final stamp = clock
      .toIso8601String()
      .substring(0, 19)
      .replaceAll(RegExp('[^0-9]'), '');
  final amount = (debit ?? 0).toRadixString(16).padLeft(8, '0');
  return BenefitRide(
    scope: tu ? 'tu:purse' : (local ? 'local:beijing' : 'cu'),
    batches: {batch},
    time: clock,
    scene: scene,
    city: city,
    issuer: issuer ?? city,
    terminal: tu ? '1234567812345678' : '123${line}1234567',
    amountFen: debit,
    isCu: !tu,
    cardType: tu ? cardType : null,
    finished: finished,
    rawHex: !tu
        ? null
        : raw ??
              '04123456781234567801$line${'00' * 6}${amount}00000000$stamp$city${'00' * 14}',
  );
}

Map<BenefitRide, String> _check(
  int fen,
  List<BenefitRide> rides, {
  DateTime? date,
}) =>
    monthlyBenefits(rides, MonthlyTotal(date ?? _date, fen), rides.first.city!);

void main() {
  test('缺少过程的公交或上月短流水不抹掉本月地铁，缺证地铁仍中止回推', () {
    for (final city in ['2900', '3010', '1000']) {
      final late = _ride(city, minute: 30);
      final early = _ride(city);
      final bus = _ride(
        city,
        minute: 40,
        cardType: null,
        scene: TransactionScene.bus,
      );
      final old = _ride(city, time: DateTime.utc(2026, 3, 31), cardType: null);
      final gap = _ride(city, minute: 20, cardType: null);
      expect(_check(20000, [bus, old, late, early]).keys, [late, early]);
      expect(_check(20000, [early, gap, late]).keys, [late]);
    }
  });
  test('上海 CU 和 TU 按回推前金额；非整元的 90 分倍数仍需有效累计', () {
    for (final city in ['2000', '2900']) {
      final early = _ride(city);
      final late = _ride(city, minute: 10);
      final discounted = _ride(city, debit: 270);
      expect(_check(7000, [early, late]).keys, [late]);
      expect(_check(6999, [early]), isEmpty);
      expect(_check(6800, [discounted])[discounted], contains('90 分'));
      expect(_check(6800, [_ride(city, debit: 900)]), isEmpty);
      expect(_check(0, [discounted]), isEmpty);
      expect(_check(269, [discounted]), isEmpty);
      expect(
        _check(7200, [_ride(city, scene: TransactionScene.tram)]),
        isEmpty,
      );
    }
  });
  test('北京本地和 TU 的特殊线路使用各自编码，排除项不影响前笔累计', () {
    for (final local in [true, false]) {
      BenefitRide ride(String line, [int debit = 300]) =>
          _ride('1000', local: local, minute: 10, line: line, debit: debit);
      final early = _ride('1000', local: local);
      final special = local ? '83' : '53';
      for (final line in local ? ['88', '98'] : ['58', '62']) {
        expect(_check(10300, [early, ride(line)]).keys, [early]);
      }
      expect(_check(10300, [early, ride(special, 1000)]).keys, [early]);
      expect(
        _check(10300, [ride(special, 1300)]).values.single,
        contains('10000 分'),
      );
      expect(_check(10300, [ride(local ? '53' : '83', 1300)]), isEmpty);
      expect(_check(10299, [early]), isEmpty);
      expect(_check(40299, [early]), isNotEmpty);
      expect(_check(40300, [early]), isEmpty);
      for (final scene in [
        TransactionScene.metro,
        TransactionScene.railway,
        TransactionScene.maglev,
        TransactionScene.tram,
      ]) {
        expect(
          _check(10300, [_ride('1000', local: local, scene: scene)]),
          isNotEmpty,
        );
      }
    }
  });
  test('南京按累计日执行 2019-03-31 门槛，限普通卡、本地地铁及回推后区间', () {
    final ride = _ride('3010');
    expect(_check(15300, [ride]), isNotEmpty);
    expect(_check(15299, [ride]), isEmpty);
    expect(_check(30299, [ride]), isNotEmpty);
    expect(_check(30300, [ride]), isEmpty);
    final prior = _ride('3010', time: DateTime.utc(2019, 3, 30));
    expect(_check(15300, [prior], date: DateTime.utc(2019, 3, 30)), isEmpty);
    expect(_check(15300, [prior], date: DateTime.utc(2019, 3, 31)), isNotEmpty);
    for (final invalid in [
      _ride('3010', issuer: '2900'),
      _ride('3010', cardType: 2),
      _ride('3010', cardType: null),
      _ride('3010', scene: TransactionScene.bus),
      _ride('3010', raw: '00'),
    ]) {
      expect(_check(15300, [invalid]), isEmpty);
    }
  });
  test('月份、批次、重复、缺失金额及时间冲突不得串推', () {
    final early = _ride('3010');
    expect(_check(20000, [early], date: DateTime.utc(2026, 5)), isEmpty);
    expect(_check(20000, [early], date: DateTime.utc(2026, 4, 1)), isEmpty);
    for (final bad in [
      _ride('3010', minute: 5, batch: 'other'),
      _ride('3010', minute: 5, debit: null),
      _ride('3010', minute: 5, finished: false),
      _ride('3010', second: 29),
      _ride('3010', debit: 500),
      early,
    ]) {
      expect(_check(20000, [early, bad]), isEmpty);
    }
    final latest = _ride('3010', minute: 20);
    expect(
      _check(20000, [
        early,
        latest,
        _ride('3010', minute: 10, debit: null),
      ]).keys,
      [latest],
    );
  });
}
