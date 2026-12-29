import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tunion_city_bus_decoder.dart';

import '../../standalone/bus_tu/bus_route_rules.dart';
import '../support/reference_bus_witnesses.dart';

void main() {
  final defaultDate = DateTime.utc(2026, 9, 22);

  String? decode(
    int city,
    String line, {
    int area = 0,
    int secondaryArea = 0,
    int amount = 0,
    int language = 1,
    DateTime? date,
    String? Function(int, int)? shanghaiName,
  }) {
    return decodeBusRoute(
      cityCode: city,
      txLine: line,
      areaCode: area,
      secondaryAreaCode: secondaryArea,
      amountCents: amount,
      date: date ?? defaultDate,
      language: language,
      shanghaiRouteName: shanghaiName,
    );
  }

  group('original Trip Reader 1.7.17-cn route rules', () {
    test('decodes Beijing route groups and fixed aliases', () {
      expect(decode(1000, '002A00000001'), '42');
      expect(decode(1000, '097200000001'), '418区间');
      expect(decode(1000, '4E3300000021'), '昌19');
      expect(decode(1000, '52140000002C'), '顺42');
      expect(decode(1000, '000000000021'), isNull);
    });

    test('keeps Beijing localized labels distinct', () {
      expect(decode(1000, '5E2500000001'), '专101');
      expect(decode(1000, '5E2500000001', language: 2), '專101');
      expect(decode(1000, '5E2500000001', language: 3), 'Zhuan 101');
      expect(decode(1000, '5E2500000001', language: 4), '専101');
    });

    test('switches Changchun radix with the secondary BCD area', () {
      expect(decode(2410, '010A00000000'), isNull);
      expect(decode(2410, '010A00000000', secondaryArea: 2420), '266');
      expect(decode(2410, '012300000000'), '123');
      expect(decode(2410, '012300000000', secondaryArea: 2420), '291');
    });

    test('uses the primary BCD area for the Suzhou cross-area route', () {
      const line = '004060110000';
      expect(decode(3050, line), '730/吴江临沪专线');
      expect(decode(3050, line, area: 3052), '40');
      expect(decode(3050, line, secondaryArea: 3052), '730/吴江临沪专线');
    });

    test('uses the signed Yangzhou fare to distinguish the Yizheng route', () {
      const line = '029000000000';
      expect(decode(3120, line, amount: -300), '仪征K29');
      expect(decode(3120, line, amount: -240), '仪征K29');
      expect(decode(3120, line, amount: -239), '29');
      expect(decode(3120, line, amount: 300), '29');
    });

    test('switches Qiqihar radix at the exact historical boundary', () {
      final cutoff = DateTime.fromMillisecondsSinceEpoch(
        1640995200000,
        isUtc: true,
      );
      final before = cutoff.subtract(const Duration(milliseconds: 1));

      expect(decode(2640, '012300000000', date: before), '123');
      expect(decode(2640, '012300000000', date: cutoff), '291');
      expect(decode(2640, '012300010000', date: before), '291');
    });

    test(
      'uses only supplied Shanghai names, numeric fallback and dated overrides',
      () {
        const names = ['测试线路', '測試線路', 'Example route', 'テスト路線'];
        String? localName(int code, int language) => switch (code) {
          1151 => names[language - 1],
          3719 => '旧线路名',
          _ => null,
        };
        final cutoff = DateTime.fromMillisecondsSinceEpoch(
          1565380800000,
          isUtc: true,
        );
        final before = cutoff.subtract(const Duration(milliseconds: 1));

        for (var language = 1; language <= names.length; language++) {
          expect(
            decode(
              2900,
              '115100000000',
              language: language,
              shanghaiName: localName,
            ),
            names[language - 1],
          );
        }
        expect(decode(2900, '014000000000', shanghaiName: localName), '140');
        expect(
          decode(2900, '371900000000', date: before, shanghaiName: localName),
          '旧线路名',
        );
        expect(
          decode(2900, '371900000000', date: cutoff, shanghaiName: localName),
          '浦东73',
        );
        expect(decode(2900, '371900000000', date: before), isNull);
        expect(decode(2900, '115100000000'), '1151');
      },
    );

    test('requires a positive Shenzhen route with nonzero suffix', () {
      expect(decode(5840, '015500000000'), '34');
      expect(decode(5840, '015400000000'), isNull);
      expect(decode(5840, '000900000000'), isNull);
    });

    test('record and catalog retain their distinct zero handling', () {
      for (final (city, code, label) in [
        (2430, '03E800000000', '0'),
        (3120, '000100000000', '0晚'),
        (3120, '000100000080', '高邮0'),
        (5840, '015400000000', '34'),
      ]) {
        expect(decode(city, code), isNull);
        expect(
          decodeTunionCityBusLine(cityCode: '$city', field: '${code}00'),
          label,
        );
      }
      for (final suffix in ['40', '90']) {
        expect(
          decodeTunionCityBusLine(
            cityCode: '3120',
            field: '0001000000${suffix}00',
          ),
          isNull,
        );
      }
    });

    test('record aliases stay lazy and restricted to simplified Chinese', () {
      final calls = <int>[];
      String? resolve(String code, int language) => decodeTunionCityBusLine(
        cityCode: '2900',
        field: '${code}0000000000',
        context: TunionBusDecodeContext(language: language),
        shanghaiRouteName: (key) {
          calls.add(key);
          return '示例支线';
        },
      );

      expect(resolve('3719', 1), isNull); // Missing transaction date.
      expect(resolve('1151', 3), '1151');
      expect(resolve('0001', 1), '01');
      expect(calls, isEmpty);
      expect(resolve('1151', 1), '示例支线');
      expect(calls, [1151]);
    });

    test('area and suffix selection precede route formatting', () {
      expect(decode(3050, '0024C9000000', area: 3052), '半岛旅游线');
      expect(decode(3050, '073000000000', area: 3052), '730');
      expect(decode(3050, '680200000000', area: 3052), '2');
      expect(decode(3050, '900200000000', area: 3052), '9002/夜专2');
      expect(decode(3050, '980100000000', area: 3052), '夜专1');
      for (final (city, first, second, expected) in [
        (3052, '040100003052', '000401000000', 'C1'),
        (5110, '811700000000', '008117000000', 'H1/H2'),
        (5130, '700000000000', '007000000000', 'Z1'),
      ]) {
        expect(decode(city, first), expected);
        expect(decode(city, second), expected);
      }
    });

    test('preserves the sentinel and unmatched dispatch results', () {
      expect(decode(-2, '000100000000'), '1');
      expect(decode(-2, 'B00100000000'), isNull);
      for (final city in [-1, 0, 9999]) {
        expect(decode(city, '4E3300000021'), isNull, reason: 'city $city');
      }
    });

    test('decodes one original witness for each positive city code', () {
      // Inputs and labels captured by executing the original Smali method.
      for (final (code, _, (line, expected)) in busCityWitnesses) {
        final city = int.parse(code);
        expect(decode(city, line), expected, reason: 'city $city with $line');
      }
    });
  });
}
