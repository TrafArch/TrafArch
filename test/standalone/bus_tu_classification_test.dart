import 'package:flutter_test/flutter_test.dart';

import '../../standalone/bus_tu/bus_tu_classification.dart';

void main() {
  int? classify(
    int city, {
    int transactionType = 0,
    int subtype = 0,
    int amount = -200,
    String terminal = '0000000000000000',
    String line = '012300000000',
    String area = '00000000',
    int byte25 = 0,
  }) {
    final raw = List<int>.filled(48, 0);
    void writeHex(int start, String value) {
      for (var offset = 0; offset < value.length; offset += 2) {
        raw[start + offset ~/ 2] = int.parse(
          value.substring(offset, offset + 2),
          radix: 16,
        );
      }
    }

    raw[0] = transactionType;
    raw[9] = subtype;
    raw[25] = byte25;
    writeHex(1, terminal);
    writeHex(10, line);
    writeHex(34, area);
    return classifyTuBusRecord(cityCode: city, raw: raw, amountCents: amount);
  }

  test('maps the original default TU subtype table', () {
    const expected = [1, 2, 1, 3, 6, 6, 14, 22, 10, 3, 4, 1, 24, 1, 4, 1];
    for (var subtype = 0; subtype < expected.length; subtype++) {
      expect(classify(2000, subtype: subtype), expected[subtype]);
    }
  });

  test(
    'rail terminal prefix overrides information-marker and subtype rules',
    () {
      for (final city in [4520, 7910, 8210]) {
        expect(
          classify(
            city,
            terminal:
                '$city'
                '000000000000',
            line: '999900000000',
            amount: 0,
            subtype: 2,
          ),
          2,
        );
      }
    },
  );

  test('uses signed amount threshold for global information markers', () {
    for (final line in ['999900000000', '270F00000000']) {
      expect(classify(2900, line: line, amount: -1), 40);
      expect(classify(2900, line: line, amount: -2), 1);
    }
  });

  test('distinguishes Nanjing ferry, tram and terminal subtypes', () {
    expect(classify(3010, line: '000100000004', subtype: 2), 3);
    expect(classify(3010, line: '000100000005', subtype: 2), 1);
    expect(classify(3010, line: '900100000000'), 7);
    expect(classify(3010, line: '900100000015'), 7);
    expect(classify(3010, line: '900100000016'), 1);
    expect(classify(3010, subtype: 254), 40);
    expect(classify(3010, subtype: 255, transactionType: 6), 25);
    expect(classify(3010, subtype: 255, transactionType: 5), 1);
  });

  test('uses the longest Beijing terminal prefix when subtype is zero', () {
    expect(classify(1000, terminal: '0000012345678900'), 1);
    expect(classify(1000, terminal: '0000110019990000'), 25);
    expect(classify(1000, terminal: '0000110019100000'), 40);
    expect(classify(1000, terminal: '0000300820000000'), 4);
    expect(classify(1000, terminal: '0000800123000000'), 40);
    expect(classify(1000, terminal: '9999300820000000'), 1);
  });

  test('uses city, subtype, POS bytes and auxiliary transaction bytes', () {
    expect(classify(3380, line: '099900000000', subtype: 2), 40);
    expect(classify(2900, line: '012301780000', subtype: 2), 7);
    expect(classify(4530, line: '000000010031'), 40);
    expect(classify(4680, line: '000200000000', amount: 0), 40);
    expect(classify(3720, line: 'FE0100000000', transactionType: 6), 40);
    expect(classify(5850, line: '000900000000', subtype: 2), 7);
    expect(
      classify(3350, line: '000000000000', subtype: 1, transactionType: 6),
      7,
    );
    expect(classify(3050, terminal: '3050000000000000', subtype: 2), 2);
    expect(classify(3610, byte25: 25), 2);
    expect(classify(1340, subtype: 3), 1);
    expect(classify(6510, line: '009800000000', subtype: 1), 7);
    expect(classify(7010, area: '12697010', subtype: 1), 1);
    expect(classify(7010, area: '12687010', subtype: 1), 2);
  });

  test('applies transaction-type exceptions before subtype defaults', () {
    expect(classify(1121, transactionType: 7, subtype: 13), 1);
    expect(classify(1121, transactionType: 7, subtype: 3), 1);
    expect(classify(1121, transactionType: 8, subtype: 3), 3);
    expect(classify(4910, transactionType: 7, subtype: 2), 2);
    expect(classify(4910, transactionType: 6, subtype: 2), 1);
    expect(classify(1380, subtype: 1), 1);
    expect(classify(5880, amount: 0, transactionType: 6, subtype: 1), 40);
    expect(classify(5810, amount: -1, transactionType: 6, subtype: 1), 2);
  });

  test('rejects truncated records and values outside byte bounds', () {
    for (final raw in [
      List<int>.filled(37, 0),
      List<int>.filled(48, -1),
      List<int>.filled(48, 256),
    ]) {
      expect(
        classifyTuBusRecord(cityCode: 2900, raw: raw, amountCents: -200),
        isNull,
      );
    }
    expect(
      classifyTuBusRecord(
        cityCode: 2900,
        raw: List.filled(38, 0),
        amountCents: 0,
      ),
      1,
    );
  });
}
