import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../standalone/bus_tu/bus_tu.dart';
import '../support/online_reference_fixture.dart';

void main() {
  late BusTuDatabase bus;
  final current = DateTime.utc(2025, 1, 1);

  BusLookupResult? tu({
    required int city,
    required String line,
    String terminal = '0000000000000000',
    int classification = 1,
    int carrier = 1,
    DateTime? date,
    bool showBusNo = true,
    int language = 1,
    bool showBeijingBusStop = false,
    int? uiLanguage,
  }) => bus.lookupTu(
    cityCode: city,
    txLine: line,
    txTuPos: terminal,
    areaCode: city,
    secondaryAreaCode: city,
    amountCents: -200,
    date: date ?? current,
    classification: classification,
    carrier: carrier,
    showBusNo: showBusNo,
    language: language,
    showBeijingBusStop: showBeijingBusStop,
    uiLanguage: uiLanguage,
  );

  setUp(() {
    final db = sqlite3.openInMemory();
    populateBusFixture(db);
    db.execute('PRAGMA query_only=ON');
    bus = BusTuDatabase.fromReadOnlyDatabase(db);
  });

  tearDown(() {
    bus.close();
  });

  test(
    'exact terminal wins over a bus prefix without mixing key namespaces',
    () {
      final exact = tu(
        city: 1000,
        terminal: '000000000000ABCD',
        line: '0443000A0001',
        carrier: 13,
      );
      expect(exact?.display, '终端站');
      expect(exact?.staticEntry?.triplet?.line, '终端线');
      const field = 'ABCDEF010203';
      expect(bus.lookupLnt(txCuPos: field)?.display, '地方终端');
      expect(
        bus
            .lookupCu(
              cuCityCode: 1,
              tuCityCode: 5810,
              txCuPos: field,
              carrier: 1,
              date: current,
            )
            ?.display,
        'CU终端',
      );
      expect(tu(city: 5810, line: field)?.display, 'TU位置');
    },
  );

  test('an empty prefix remains a match and masks fallback', () {
    final result = tu(city: 2900, line: '260FFFFFFFFF');
    expect(result?.staticEntry?.key, '2900260');
    expect(result?.staticEntry?.triplet?.station, '');
    expect(result?.display, isNull);
  });

  test('Shanghai formula uses date, bus carrier classification and display setting', () {
    final boundary = DateTime.utc(2019, 10, 25, 20);
    expect(
      tu(
        city: 2900,
        line: '083500000000',
        date: boundary.subtract(const Duration(milliseconds: 1)),
      )?.display,
      '835',
    );
    expect(
      tu(city: 2900, line: '083500000000', date: boundary)?.display,
      '71 T2',
    );
    expect(
      tu(city: 2900, line: '000100000000', classification: 2, carrier: 2),
      isNull,
    );
    expect(tu(city: 2900, line: '000100000000', showBusNo: false), isNull);
  });

  test('Shanghai names only come from the installed package', () {
    expect(tu(city: 2900, line: '311400000000')?.display, '示例支线');
    expect(tu(city: 2900, line: '311400000000', language: 3)?.display, isNull);
  });

  test('ordinary fallback respects rail lookup misses and hits', () {
    expect(
      tu(city: 2900, line: '083500000000', classification: 2)?.display,
      '71 T2',
    );
    expect(tu(city: 2900, line: '000100000000', classification: 2), isNull);
    expect(
      tu(
        city: 2900,
        line: '083500000000',
        classification: 1,
        carrier: 8,
      )?.display,
      '71 T2',
    );
  });

  test('accepts the explicitly assigned generic fallback city', () {
    expect(tu(city: -2, line: '004200000000')?.display, '42');
    expect(tu(city: -2, line: '004200000000', carrier: 13), isNull);
    expect(tu(city: 0, line: '004200000000'), isNull);
  });

  test('Beijing numbered stop is optional and uses the UI language', () {
    final result = tu(
      city: 1000,
      line: '002A000A0001',
      showBeijingBusStop: true,
      uiLanguage: 3,
    );
    expect(result?.display, '42');
    expect(result?.numberedStop, 10);
    expect(result?.secondaryDisplay, 'Stop 10');
    expect(tu(city: 1000, line: '002A000A0001')?.numberedStop, isNull);
    expect(
      tu(
        city: 1000,
        line: '002A010A0001',
        showBeijingBusStop: true,
      )?.numberedStop,
      isNull,
    );
    expect(
      tu(
        city: 1000,
        line: '0443000A0001',
        showBeijingBusStop: true,
      )?.numberedStop,
      isNull,
    );
  });

  test('raw TU Beijing forwards the numbered-stop setting', () {
    final bytes = List<int>.filled(48, 0)
      ..[11] = 0x2a
      ..[13] = 0x0a
      ..[15] = 0x01
      ..[32] = 0x10;
    final result = bus.lookupTuRecord(
      bytes,
      carrier: 1,
      classification: 1,
      amountCents: -200,
      date: current,
      showBeijingBusStop: true,
    );
    expect(result?.display, '42');
    expect(result?.numberedStop, 10);
    expect(result?.secondaryDisplay, '站点10');
  });

  test('深圳历史线路名只补充完整匹配的数字线路号', () {
    BusLookupResult? lookup(String head) => tu(
      city: 5840,
      line: '${head}00000000',
      terminal: '0000000224ABCD12',
      date: DateTime.utc(2024, 1, 1),
    );
    expect(lookup('000B')?.display, '1');
    expect(lookup('0015')?.display, '2');
    expect(lookup('0015')?.historicalEntry, isNull);
    expect(lookup('0079')?.display, 'M12路');
    expect(lookup('0079')?.historicalEntry?.key, '24ABCD12');
    expect(lookup('0000')?.display, 'M12路');
    expect(
      tu(
        city: 5840,
        line: '001500000000',
        terminal: '0000000224ABCD02',
        date: DateTime.utc(2024, 1, 1),
      )?.display,
      'M02路',
    );
  });

  test(
    'CU Shenzhen old terminal is dated and has no TU arithmetic fallback',
    () {
      BusLookupResult? lookup(DateTime date) => bus.lookupCu(
        cuCityCode: 5180,
        txCuPos: '000024ABCDEF',
        carrier: 1,
        date: date,
        shenzhenCard: true,
      );
      expect(lookup(DateTime.utc(2024, 12, 31, 19))?.display, '测试2路');
      expect(lookup(DateTime.utc(2024, 12, 31, 20))?.display, isNull);
    },
  );

  test('raw TU record uses bytes ten and eleven for Shanghai route', () {
    final bytes = List<int>.filled(48, 0)
      ..[9] = 0x52
      ..[10] = 0x08
      ..[11] = 0x35
      ..[32] = 0x29
      ..[33] = 0x00;
    expect(
      bus
          .lookupTuRecord(
            bytes,
            carrier: 1,
            classification: 1,
            amountCents: -200,
            date: current,
          )
          ?.display,
      '71 T2',
    );
    expect(
      bus.lookupTuRecord(
        bytes.sublist(0, 47),
        carrier: 1,
        classification: 1,
        amountCents: -200,
        date: current,
      ),
      isNull,
    );
  });

  test(
    'raw TU can derive its generic classification and retain final carrier',
    () {
      final bytes = List<int>.filled(48, 0)
        ..[0] = 0x06
        ..[9] = 0x02
        ..[10] = 0x08
        ..[11] = 0x35
        ..[32] = 0x29;
      expect(
        bus
            .lookupTuRecord(bytes, carrier: 1, amountCents: -200, date: current)
            ?.display,
        '71 T2',
      );
      expect(
        bus.lookupTuRecord(
          bytes,
          carrier: 13,
          amountCents: -200,
          date: current,
        ),
        isNull,
      );
    },
  );
}
