import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tunion_city_bus_decoder.dart';

import '../standalone/bus_tu/bus_route_rules.dart';

// Literal labels checked against the separate record and catalog decoders
// from the original source. Keep the full raw line, including operator bytes.
void main() {
  String? record(
    int city,
    String line, {
    int? fare,
    int? time,
    int language = 1,
  }) => decodeTunionCityBusLine(
    cityCode: '$city',
    field: '${line}00',
    context: TunionBusDecodeContext(
      amountFen: fare,
      transactionTime: time == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(time, isUtc: true),
      language: language,
    ),
  );

  test('route aliases preserve holes, district codes and override order', () {
    const routes = <(int, String, String?)>[
      (1000, '948500000001', '快速直达专线139'),
      (1000, '948900000001', '快速直达专线25'),
      (1000, '948A00000001', '快速直达专线'),
      (1000, '97FC00000001', '儿研所专线'),
      (1000, '97FF00000001', '北京后花园临线'),
      (1000, '9DD400000001', '北京朝阳站地铁摆渡车'),
      (1610, '008E00000000', '821支'),
      (1610, '008F00000000', '821支'),
      (1610, '015500000000', 'G7'),
      (1610, '015600000000', 'G6'),
      (1610, '015700000000', null),
      (3010, '700100000001', 'K1'),
      (3010, '700100000005', 'G1'),
      (3010, '500100000005', '1'),
      (3010, '500100000011', null),
      (3010, '603800000011', '510'),
      (3010, '950800000011', '512区间'),
      (3040, '099400000000', '994'),
      (3040, '099500000000', 'J205'),
      (3040, '099900000000', 'J201'),
      (3120, '123100000040', '江都123晚'),
      (3120, '123200000090', '宝应123区间'),
      (3120, '123300000090', null),
      (3140, '070700000000', '新K007/快1'),
      (3140, '091300000000', 'K328'),
      (3140, '091400000000', 'K311'),
      (3140, '092600000000', 'K323'),
      (3140, '092700000000', 'K326'),
      (3330, '210300000000', '50'),
      (3330, '330100000000', '50'),
      (4210, '030800000000', '进贤8短'),
      (6410, '039300000000', '614'),
      (6410, '039600000000', '617'),
      (8810, '510400000000', 'S104'),
      (8810, '510500000000', '5105'),
      (8810, '531100000000', '5301'),
      (8810, '550100000000', 'S501'),
    ];
    for (final (city, line, label) in routes) {
      final reason = '$city $line';
      expect(record(city, line), label, reason: reason);
      expect(
        decodeBusRoute(
          cityCode: city,
          txLine: line,
          areaCode: 0,
          secondaryAreaCode: 0,
          amountCents: 0,
          date: DateTime.utc(2026),
        ),
        label,
        reason: reason,
      );
    }
  });

  test('Hohhot and Yangzhou require fares only for ambiguous lines', () {
    expect(record(1910, '304A00000000'), isNull);
    expect(record(1910, '304A00000000', fare: -500), '209');
    expect(record(1910, '304A00000000', fare: 500), 'S20');
    expect(record(1910, '304900000000'), '208/S19');
    expect(record(3120, '029000000000'), isNull);
    expect(record(3120, '029000000000', fare: -240), '仪征K29');
    expect(record(3120, '029000000000', fare: 0), '29');
  });

  test('only the dated alias changes at each cutoff', () {
    for (final (city, line, cutoff, before, after) in [
      (3140, '091000000000', 1687204800000, 'K10', 'K308'),
      (3370, '009002700000', 1624852800000, '杭州地铁5号线专线', '地铁1号线专线'),
    ]) {
      expect(record(city, line), isNull);
      expect(record(city, line, time: cutoff - 1), before);
      expect(record(city, line, time: cutoff), after);
    }
    expect(record(3140, '091100000000'), 'K309');
    expect(record(3370, '000000030000'), '3A');
  });

  test('English prefixes and suffixes keep the original spaces', () {
    expect(record(1000, 'EA6100000001', language: 3), '1 Kuai');
    expect(record(1210, '500100000000', language: 3), 'Kuai 1');
    expect(record(1610, '008E00000000', language: 3), '821 Zhi');
    expect(record(3120, '123100000040', language: 3), 'Jiangdu 123 Wan');
  });
}
