import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/transit_analysis/transaction_scene.dart';
import 'package:transit_card_analyzer/features/transit_analysis/transfer_benefits.dart';

final base = DateTime.utc(2026, 4, 1, 9);
BenefitRide ride(
  int minutes, {
  int seconds = 0,
  String city = '1000',
  String? issuer,
  String scope = 'wallet',
  Set<String> batches = const {'batch'},
  TransactionScene scene = TransactionScene.bus,
  String? pos = '100000001234',
  int? amount = 200,
  bool cu = false,
  bool local = false,
  bool finished = true,
  int? sequence,
  int? cardType = 1,
  int? subtype,
  bool exit = false,
  String? raw,
  String? line,
  int? boarding,
}) => BenefitRide(
  scope: scope,
  batches: batches,
  time: base.add(Duration(minutes: minutes, seconds: seconds)),
  scene: scene,
  city: city,
  issuer: issuer ?? city,
  terminal: pos,
  amountFen: amount,
  isCu: cu,
  shenzhenLocal: local,
  finished: finished,
  sequence: sequence,
  cardType: cardType,
  cuSubtype: subtype,
  rawHex: raw,
  line: line,
  isExit: exit,
  boarding: boarding == null ? null : base.add(Duration(minutes: boarding)),
);

BenefitFlags? flags(BenefitRide a, BenefitRide b) => analyzeBenefits([b, a])[b];
void main() {
  test('福州按公交交易、地铁出闸精确到秒，3 和 90 分钟均计入', () {
    for (final cu in [false, true]) {
      final city = cu ? '3500' : '3910';
      BenefitRide bus(int minute) =>
          ride(minute, city: city, cu: cu, issuer: '1000', cardType: null);
      BenefitRide metro(
        int minute, {
        int seconds = 0,
        int? boarding,
        bool exit = true,
      }) => ride(
        minute,
        city: city,
        cu: cu,
        issuer: '1000',
        cardType: null,
        scene: TransactionScene.metro,
        boarding: boarding,
        exit: exit,
        seconds: seconds,
      );
      final a = bus(0);
      expect(flags(a, metro(2, seconds: 59)), isNull);
      expect(flags(a, metro(3, boarding: 1))?.discount, contains('福州'));
      expect(flags(a, metro(90, boarding: 60))?.transfer, contains('福州'));
      expect(flags(a, metro(90, seconds: 1, boarding: 60)), isNull);
      expect(flags(a, metro(20, exit: false)), isNull);
      expect(flags(metro(0), metro(10)), isNull);
      expect(flags(metro(0), bus(90))?.discount, contains('福州'));
      expect(flags(a, bus(3))?.discount, contains('福州'));
      expect(flags(a, bus(91)), isNull);
      expect(
        flags(
          a,
          ride(
            5,
            cu: cu,
            city: city,
            issuer: '1000',
            scene: TransactionScene.ferry,
          ),
        ),
        isNull,
      );
    }
  });
  test('福州按每笔有效交易滚动，超时、过短或地铁转地铁也开启新窗口', () {
    BenefitRide f(int minute, {bool metro = false}) => ride(
      minute,
      city: '3910',
      scene: metro ? TransactionScene.metro : TransactionScene.bus,
      exit: metro,
    );
    final series = [
      f(0),
      f(80, metro: true),
      f(160),
      f(161),
      f(252, metro: true),
      f(270, metro: true),
      f(360),
    ];
    final result = analyzeBenefits(series.reversed.toList());
    expect(result.keys, [series[1], series[2], series[6]]);
    for (final item in result.values) {
      expect(item.transfer, isNotNull);
      expect(item.discount, isNotNull);
    }
    expect(flags(f(0), ride(10, city: '3910', batches: {'other'})), isNull);
    expect(flags(f(0), ride(10, city: '3910', finished: false)), isNull);
    expect(
      flags(ride(0, city: '3500'), ride(10, city: '3500'))?.discount,
      isNull,
    );
  });
  test('same scope and shared capture only; incomplete or overlapping rides cannot transfer', () {
    final first = ride(0);
    for (final next in [
      ride(1, scope: 'other'),
      ride(1, batches: {'other'}),
      ride(1, batches: {}),
      ride(1, cu: true),
      ride(1, city: '2000'),
      ride(1, finished: false),
      ride(1, scene: TransactionScene.shopping),
      ride(1, boarding: -1),
      ride(91),
      ride(90, seconds: 1),
    ]) {
      expect(flags(first, next), isNull);
    }
    final f = flags(first, ride(90, batches: {'other', 'batch'}));
    expect(f?.transfer, isNotNull);
    expect(f?.discount, isNull);
  });
  test('ties require sequence evidence; same terminal same fare strictly under 30s suppressed', () {
    final first = ride(0, sequence: 1);
    expect(flags(first, ride(0, pos: '1234')), isNull);
    expect(
      flags(first, ride(0, pos: '1234', sequence: 2))?.transfer,
      isNotNull,
    );
    expect(flags(first, ride(0, seconds: 29)), isNull);
    expect(flags(first, ride(0, seconds: 30))?.transfer, isNotNull);
    expect(flags(first, ride(0, seconds: 2, amount: 100))?.transfer, isNotNull);
  });
  test('Shanghai requires local and auxiliary subtype; 120-minute discount is independent of ordinary transfer', () {
    final a = ride(0, city: '2900', subtype: 5, exit: true);
    // Use a neutral metro subtype to isolate the cross-ride time window.
    BenefitFlags? b(int minute, {int? subtype = 7, int? boarding}) => flags(
      a,
      ride(
        minute,
        city: '2900',
        scene: TransactionScene.metro,
        subtype: subtype,
        exit: true,
        boarding: boarding,
      ),
    );
    expect(b(120)?.transfer, isNull);
    expect(b(120)?.discount, contains('上海'));
    expect(b(121), isNull);
    expect(b(121, subtype: 0x26)?.discount, contains('0x07'));
    expect(b(121, boarding: 90)?.discount, contains('上车时间'));
    expect(b(121, boarding: 90)?.transfer, contains('上车相隔 90 分钟'));
    expect(b(121, boarding: 91)?.transfer, isNull);
    expect(b(121, boarding: 91)?.discount, contains('上海'));
    for (final invalid in [null, 0, 6, 255]) {
      expect(b(60, subtype: invalid)?.discount, isNull);
    }
  });
  test('上海单笔辅助优惠独立于换乘排重和交易先后关系', () {
    final previous = ride(0, city: '2000', cu: true, subtype: 1);
    for (final seconds in [0, 29]) {
      final current = ride(
        0,
        seconds: seconds,
        city: '2000',
        cu: true,
        subtype: 0x28,
      );
      final result = flags(previous, current);
      expect(result?.transfer, isNull);
      expect(result?.discount, contains('0x28'));
    }
  });
  test('已配对行程按上车间隔换乘，下一程仍从本程结算起算', () {
    final first = ride(0);
    final second = ride(
      150,
      boarding: 60,
      exit: true,
      scene: TransactionScene.metro,
    );
    final third = ride(210);
    final results = analyzeBenefits([third, first, second]);
    expect(results[second]?.transfer, contains('上车相隔 60 分钟'));
    expect(results[third]?.transfer, contains('两笔交易相隔 60 分钟'));
    expect(flags(first, ride(150, boarding: 60)), isNull);
    expect(
      flags(first, ride(150, boarding: 60, exit: true, finished: false)),
      isNull,
    );
    expect(flags(first, ride(150, boarding: -1, exit: true)), isNull);
  });
  test('Wuxi and Suzhou bus lines must meet city-specific conditions', () {
    String? route(String city, String? line) => flags(
      ride(0, city: city, scene: TransactionScene.metro),
      ride(90, city: city, line: line),
    )?.discount;
    expect(route('3020', '300000003020'), contains('无锡'));
    expect(route('3020', '300000003010'), isNull);
    expect(route('3050', '000011113050'), contains('苏州'));
    expect(route('3050', '000000003050'), isNull);
    expect(route('3050', '004010003050'), isNull);
    expect(route('3050', null), isNull);
  });
  test(
    'Zhenjiang and Yangzhou require distinct qualifying fare conditions',
    () {
      final a = ride(0, city: '3140');
      expect(flags(a, ride(30, city: '3140'))?.discount, isNull);
      expect(
        flags(a, ride(30, city: '3140', pos: '4321'))?.discount,
        contains('镇江'),
      );
      expect(flags(a, ride(31, city: '3140', pos: '4321'))?.discount, isNull);
      expect(
        flags(a, ride(40, city: '3140', pos: '4321', amount: 0))?.discount,
        contains('镇江'),
      );
      expect(
        flags(
          ride(0, city: '3120'),
          ride(90, city: '3120', amount: 0),
        )?.discount,
        contains('扬州'),
      );
    },
  );
  test('Shenzhen and Jinan amount patterns never prove a discount without the correct card and completion', () {
    String? single(BenefitRide a) => analyzeBenefits([a])[a]?.discount;
    expect(single(ride(0, city: '4510', amount: 0)), contains('济南'));
    expect(single(ride(0, city: '4510', amount: 0, finished: false)), isNull);
    expect(single(ride(0, city: '4510', amount: 120, cardType: null)), isNull);
    expect(single(ride(0, city: '4510', amount: 60, issuer: '1000')), isNull);
    expect(
      single(ride(0, city: '5840', scene: TransactionScene.metro, amount: 150)),
      contains('深圳'),
    );
    expect(
      single(
        ride(
          0,
          city: '5180',
          cu: true,
          scene: TransactionScene.tram,
          amount: 150,
        ),
      ),
      isNull,
    );
    expect(
      single(
        ride(
          0,
          city: '5180',
          cu: true,
          local: true,
          scene: TransactionScene.tram,
          amount: 150,
        ),
      ),
      contains('深圳'),
    );
  });
  test('Changzhou requires an actual matching origin and excludes its own exit; Tianjin rejects padded or short records', () {
    String raw(String tail) => '${'00' * 42}$tail';
    final value = raw('260401090000');
    final start = ride(0, city: '3040', raw: value, finished: false);
    final sameJourney = ride(
      22,
      city: '3040',
      raw: value,
      boarding: 0,
      exit: true,
    );
    final next = ride(45, city: '3040', raw: value);
    final result = analyzeBenefits([next, sameJourney, start]);
    expect(result[start]?.start, contains('常州'));
    expect(result[sameJourney], isNull);
    expect(result[next]?.discount, contains('常州'));
    expect(result[next]?.transfer, contains('23 分钟'));
    final a = ride(0, city: '3040', raw: value);
    expect(analyzeBenefits([a])[a]?.start, contains('常州'));
    expect(
      flags(a, ride(20, city: '3040', raw: value))?.discount,
      contains('常州'),
    );
    expect(
      flags(
        a,
        ride(20, city: '3040', raw: value, boarding: 0, exit: true),
      )?.discount,
      isNull,
    );
    expect(
      flags(a, ride(20, city: '3040', raw: raw('260230090000')))?.discount,
      isNull,
    );
    for (final tail in ['00FF00000000', 'FF0000000000', '01', 'zz0000000000']) {
      final item = ride(0, city: '1121', raw: raw(tail));
      expect(analyzeBenefits([item]), isEmpty);
    }
    final tj = ride(0, city: '1121', raw: raw('000100000000'));
    expect(analyzeBenefits([tj])[tj]?.discount, contains('天津'));
  });
}
