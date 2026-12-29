import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_bus_location.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/tunion_city_bus_decoder.dart';

import 'support/reference_bus_witnesses.dart';
import 'support/reference_stations.dart';

// Literal expectations follow TripReader 1.7.17-cn's original m764r Smali.
// These tests catch missing city dispatch, wrong slices/radices, lost leading
// zeroes, ignored contextual gates and accidental lookup in another namespace.
// Flutter execution is intentionally left to the parent integration task while
// sqlite3.dll is locked. No mock SQL, source-text assertions or guessed routes.
void main() {
  String? decode(
    String city,
    String field, [
    TunionBusDecodeContext context = const TunionBusDecodeContext(),
  ]) => decodeTunionCityBusLine(cityCode: city, field: field, context: context);

  TunionBusDecodeContext atTime(int epoch) => TunionBusDecodeContext(
    transactionTime: DateTime.fromMillisecondsSinceEpoch(epoch, isUtc: true),
  );

  test(
    'raw city arguments retain original byte BCD arithmetic including AF',
    () {
      final raw = List<int>.filled(48, 0);
      raw[32] = 0xAF;
      raw[33] = 0x01;
      raw[36] = 0x12;
      raw[37] = 0x97;
      final context = TunionBusDecodeContext.fromCycleRecord(
        raw,
        amountFen: -180,
      );
      expect(context.rawCity32, 11501);
      expect(context.rawCity36, 1297);
      expect(context.amountFen, -180);
      expect(raw[32], 0xAF);
      final short = TunionBusDecodeContext.fromCycleRecord(raw.sublist(0, 37));
      expect(short.rawCity32, isNull);
      expect(short.rawCity36, isNull);
    },
  );

  test('Hohhot signed amount selects only the original matching branch', () {
    const field = '20840000000000';
    for (final (amount, expected) in [(-500, '113'), (-200, '一环1号线')]) {
      expect(
        decode('1910', field, TunionBusDecodeContext(amountFen: amount)),
        expected,
      );
    }
    expect(decode('1910', field), isNull);
  });

  test('Changchun uses rawCity36 to select decimal or hexadecimal parsing', () {
    for (final (rawCity, expected) in [(2410, '16'), (2420, '22')]) {
      expect(
        decode(
          '2410',
          '00160000000000',
          TunionBusDecodeContext(rawCity36: rawCity),
        ),
        expected,
      );
    }
    expect(decode('2410', '00160000000000'), isNull);
  });

  test('Suzhou rawCity32 selects its original two-character or four-character slice', () {
    for (final (rawCity, expected) in [(3050, '100'), (3052, '1')]) {
      expect(
        decode(
          '3050',
          '00010000000100',
          TunionBusDecodeContext(rawCity32: rawCity),
        ),
        expected,
      );
    }
    expect(decode('3050', '00010000000100'), isNull);
  });

  test(
    'Liuzhou amount signs and unknown amounts do not select another route',
    () {
      for (final (amount, expected) in <(int, String?)>[
        (-180, '73'),
        (-90, '快9'),
        (180, null),
        (-100, null),
      ]) {
        expect(
          decode(
            '6140',
            '49000000000000',
            TunionBusDecodeContext(amountFen: amount),
          ),
          expected,
        );
      }
    },
  );

  test('Qiqihar changes radix at the source date boundary, not today', () {
    const boundary = 1640995200000;
    for (final (time, expected) in [(boundary - 1, '16'), (boundary, '22')]) {
      expect(decode('2640', '00160000000000', atTime(time)), expected);
    }
    expect(decode('2640', '00160000000000'), isNull);
    expect(
      decode('2640', '00160001000000'),
      '22',
      reason: 'Station field 0001 selects hex without reading the date',
    );
  });
  group('independently checked frozen source examples', () {
    const cases = <(String, String, String)>[
      ('1121', '07480000000400', '大沙河专线'),
      ('1210', '07250000000100', '72'),
      ('1240', '00006013000100', 'D03'),
      ('1240', '00006015000100', 'D01支'),
      ('1340', '00010000000000', '106'),
      ('1660', '20050000000000', '五福专线'),
      ('1710', '00010000000000', '73'),
      ('1730', '00160000000000', '16'),
      ('1810', '01230000000000', '12'),
      ('2900', '00010000000000', '01'),
      ('3670', '01000000000000', '1'),
      ('5840', '00160000000000', '2'),
      ('8810', '04030000000000', 'S403'),
      ('8810', '04100000000000', 'S410/420'),
      ('8840', '00160000000000', '16'),
      ('1610', '0016000000D500', '864'),
      ('1000', '00160000000100', '22'),
    ];
    for (final (city, field, expected) in cases) {
      test('$city $field -> $expected without station SQL', () {
        final result = resolveTunionBusLocation(
          stations: StationCodeTable.empty,
          cityCode: city,
          field: field,
        );
        expect(result.lineLabel, expected);
        expect(result.stationLabel, isNull);
        expect(result.match.entry, isNull);
      });
    }
  });

  test('the same raw code has independent meanings in different cities', () {
    final expected = <String, String?>{
      '1610': '864',
      '1730': '16',
      '1000': '22',
      '5840': '2',
      '3330': null,
      '9999': null,
    };
    for (final entry in expected.entries) {
      final field = entry.key == '1000' ? '00160000000100' : '0016000000D500';
      expect(decode(entry.key, field), entry.value, reason: entry.key);
    }
  });

  test(
    'decimal city rejects hexadecimal letters instead of converting them',
    () {
      expect(decode('8840', '001A0000000000'), isNull);
      expect(decode('8840', '00000000000000'), isNull);
    },
  );

  test('reserved byte is ignored and the original field remains unchanged', () {
    const field = '0016000000d5a5';
    expect(decode('1610', field), '864');
    expect(field, '0016000000d5a5');
    for (final invalid in [
      '',
      '0016000000D5',
      '0016000000D50000',
      '0016000000D5GG',
      ' 0016000000D500',
    ]) {
      expect(decode('1610', invalid), isNull);
    }
    expect(decode('01610', field), isNull);
  });

  test('Shanghai 835 respects the original timestamp boundary', () {
    const boundary = 1572033600000;
    for (final (time, expected) in [
      (boundary - 1, '835'),
      (boundary, '71 T2'),
    ]) {
      expect(decode('2900', '08350000000000', atTime(time)), expected);
    }
    expect(decode('2900', '08350000000000'), isNull);
    // Missing date must not disable independent Shanghai rules.
    expect(decode('2900', '00010000000000'), '01');
  });

  test('Shanghai aliases are supplied by a reference source only', () {
    expect(decode('2900', '31140000000000'), isNull);
    expect(
      decodeTunionCityBusLine(
        cityCode: '2900',
        field: '31140000000000',
        shanghaiRouteName: (key) => key == 3114 ? '示例支线' : null,
      ),
      '示例支线',
    );
    for (final language in [0, 5]) {
      expect(
        decode(
          '2900',
          '31140000000000',
          TunionBusDecodeContext(language: language),
        ),
        isNull,
      );
    }
  });

  test('exact BRT prefix SQL retains source fields and wins over fallback', () {
    const key = '22202901';
    final stations = stationIndex(
      'frozen-tu-test-fixture',
      '2220',
      key,
      kind: 'brt',
      source: 'M0.S.c',
      line: 'BRT',
      station: 'source station',
    );
    final result = resolveTunionBusLocation(
      stations: stations,
      cityCode: '2220',
      field: '29010000000000',
    );
    expect(result.lineLabel, 'BRT');
    expect(result.stationLabel, 'source station');
    expect(result.match.entry?.sourceKey, key);
    expect(result.match.entry?.sourceField, 'M0.S.c');
    final otherCity = resolveTunionBusLocation(
      stations: stations,
      cityCode: '1730',
      field: '29010000000000',
    );
    expect(otherCity.lineLabel, '2901');
    expect(otherCity.stationLabel, isNull);
  });

  test(
    'terminal and rail rows cannot impersonate BRT field-prefix records',
    () {
      for (final (kind, sourceField) in [
        ('bus', 'M0.n0.a'),
        ('bus', 'M0.E.a'),
        ('metro', 'M0.S.c'),
      ]) {
        final stations = stationIndex(
          'frozen-tu-test-fixture',
          '1610',
          '16100016',
          kind: kind,
          source: sourceField,
          line: 'wrong namespace',
          station: 'wrong station',
        );
        final result = resolveTunionBusLocation(
          stations: stations,
          cityCode: '1610',
          field: '0016000000D500',
        );
        expect(result.lineLabel, '864');
        expect(result.stationLabel, isNull);
      }
    },
  );

  group(
    'original Smali oracle: every city, four languages and unknown fields',
    () {
      // Only the full record matrix included the generic city.
      final cases = [
        const ('-2', ('00010000000000', ['1', '1', '1', '1'], null, null)),
        for (final (city, record, _) in busCityWitnesses) (city, record),
      ];
      for (final (city, (field, languages, zero, sentinel)) in cases) {
        test('$city original branch is isolated and language-aware', () {
          final cityNumber = int.parse(city);
          TunionBusDecodeContext context(int language) =>
              TunionBusDecodeContext(
                rawCity32: cityNumber,
                rawCity36: cityNumber,
                amountFen: -100,
                transactionTime: DateTime.fromMillisecondsSinceEpoch(
                  1792512000000,
                  isUtc: true,
                ),
                language: language,
              );
          for (var language = 1; language <= 4; language++) {
            expect(
              decode(city, field, context(language)),
              languages[language - 1],
              reason: '$city language=$language field=$field',
            );
          }
          expect(decode(city, '00000000000000', context(1)), zero);
          expect(decode(city, 'FFFFFFFFFFFF00', context(1)), sentinel);
          expect(
            decode('9999', field),
            isNull,
            reason: 'No cross-city reuse of $city rules',
          );
        });
      }
    },
  );
}
