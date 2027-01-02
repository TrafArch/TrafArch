import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/transit_analysis/nanjing_transfers.dart';
import 'package:transit_card_analyzer/features/transit_analysis/transaction_scene.dart';
import 'package:transit_card_analyzer/features/transit_analysis/transfer_benefits.dart';

DateTime _at(int minute, [int second = 0]) =>
    DateTime.utc(2026, 5, 1, 8, minute, second);

BenefitRide _ride(
  int minutes, {
  int seconds = 0,
  int? start,
  int? boarding,
  bool exit = false,
  int? amount = 160,
  String? line = '12000000000200',
  String? management = '3010',
  String issuer = '3010',
  String city = '3010',
  int? card = 1,
  bool finished = true,
  TransactionScene scene = TransactionScene.bus,
}) => BenefitRide(
  scope: 'tu:one',
  batches: const {'one'},
  time: _at(minutes, seconds),
  scene: scene,
  city: city,
  issuer: issuer,
  managementCity: management,
  terminal: '1234000000000001',
  amountFen: amount,
  isCu: false,
  boarding: boarding == null ? null : _at(boarding),
  isExit: exit,
  cardType: card,
  line: line,
  finished: finished,
  transferStart: start == null ? null : _at(start),
);

void main() {
  test('南京优惠按起算而非上一笔计时，明确的新起算不打优惠', () {
    final first = _ride(0, start: 0);
    final metro = _ride(35, scene: TransactionScene.metro);
    final bus = _ride(90);
    final late = _ride(110, amount: 80);
    final reset = _ride(120, start: 120);
    final next = _ride(130);
    final results = nanjingTransfers([first, metro, bus, late, reset, next]);
    expect(results.keys, orderedEquals([metro, bus, next]));
    expect(results[bus], contains('90 分钟'));
    expect(nanjingTransfers([_ride(0), metro]), isEmpty);
  });

  test('南京 105 分钟仅限公交或有轨，卡型 2 只允零元', () {
    for (final card in [1, 2]) {
      final start = _ride(0, start: 0, card: card);
      for (final mode in [
        TransactionScene.bus,
        TransactionScene.tram,
        TransactionScene.ferry,
      ]) {
        for (final amount in [0, 80, 81]) {
          final next = _ride(105, amount: amount, card: card, scene: mode);
          final expected =
              mode != TransactionScene.ferry &&
              (amount == 0 || card == 1 && amount == 80);
          expect(
            nanjingTransfers([start, next])[next],
            expected ? contains('105 分钟') : isNull,
          );
        }
      }
      expect(
        nanjingTransfers([
          start,
          _ride(105, seconds: 1, amount: 0, card: card),
        ]),
        isEmpty,
      );
    }
  });

  test('南京公交排除特殊运营码，0019 只允许 0 或 160 分', () {
    final first = _ride(0, start: 0, scene: TransactionScene.metro);
    for (final line in [
      null,
      '12',
      '000000000000',
      '000000000001',
      '123400000010',
    ]) {
      expect(nanjingTransfers([first, _ride(10, line: line)]), isEmpty);
    }
    expect(
      nanjingTransfers([first, _ride(10, line: '123400000001')]),
      isNotEmpty,
    );
    for (final amount in [0, 80, 160]) {
      expect(
        nanjingTransfers([
          first,
          _ride(10, line: '123400000019', amount: amount),
        ]).isNotEmpty,
        amount != 80,
      );
    }
  });

  test('南京不以单独下车为基准，配对时按上车起算并承接 90 分钟内进站', () {
    final metro = _ride(
      100,
      scene: TransactionScene.metro,
      boarding: 88,
      exit: true,
    );
    final start = _ride(20, start: 0, boarding: 0, exit: true);
    expect(nanjingTransfers([start, metro])[metro], contains('上车'));
    expect(
      nanjingTransfers([_ride(20, start: 20, exit: true), metro]),
      isEmpty,
    );
    expect(
      nanjingTransfers([
        _ride(0, start: 0, scene: TransactionScene.metro),
        metro,
      ]),
      isEmpty,
    );
  });

  test('南京缺失或矛盾证据、重复、时间重叠均中断推断', () {
    final first = _ride(0, start: 0);
    for (final invalid in [
      _ride(10, issuer: '2900'),
      _ride(10, management: null),
      _ride(10, city: '3020'),
      _ride(10, card: null),
      _ride(10, amount: null),
      _ride(10, finished: false),
      _ride(10, boarding: -1, exit: true),
      _ride(0, seconds: 29),
      _ride(0),
    ]) {
      expect(nanjingTransfers([first, invalid, _ride(30)]), isEmpty);
    }
    expect(nanjingTransfers([first, _ride(0, seconds: 30)]), isNotEmpty);
  });
}
