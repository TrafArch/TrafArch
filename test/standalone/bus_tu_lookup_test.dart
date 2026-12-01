import 'package:flutter_test/flutter_test.dart';

import '../../standalone/bus_tu/bus_tu.dart';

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
    bus = BusTuDatabase.open('assets/data/TrafArch_Bus_TU.sqlite');
  });

  tearDown(() {
    bus.close();
  });

  test('exact Hefei terminal preserves station and original triplet', () {
    final result = tu(
      city: 3610,
      line: '099900000000',
      terminal: '0000413106085352',
    );
    expect(result?.display, '铜陵新村');
    expect(result?.staticEntry?.key, '36100000413106085352');
    expect(result?.staticEntry?.triplet?.station, '铜陵新村');
    expect(result?.routeName, isNull);
  });

  test('Shanghai BRT prefix match takes precedence over route formula', () {
    final result = tu(city: 2900, line: '260101000000', carrier: 13);
    expect(result?.display, '南桥汽车站');
    expect(result?.routeName, 'BRT奉浦快线');
    expect(result?.staticEntry?.key, '2900260101');
  });

  test(
    'Dalian displays the original third label with separate projections',
    () {
      final result = tu(city: 2220, line: '310200000000');
      expect(result?.display, '金州102');
      expect(result?.secondaryDisplay, '非空调车');
      expect(result?.routeName, '金州102');
      expect(result?.staticEntry?.stopName, isNull);
    },
  );

  test('blank included prefix stays a match and masks shorter paths', () {
    final result = tu(city: 2900, line: '260FFFFFFFFF');
    expect(result?.staticEntry?.key, '2900260');
    expect(result?.staticEntry?.triplet?.station, '');
    expect(result?.display, isNull);
  });

  test('non-bus Shanghai tram prefix suppresses formula route', () {
    expect(tu(city: 2900, line: '261101000000'), isNull);
    expect(
      tu(city: 3010, line: '001000000000', terminal: '0000000137000003'),
      isNull,
    );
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

  test('Shanghai alias reads the database, including historical 3719', () {
    final boundary = DateTime.utc(2019, 8, 9, 20);
    expect(
      tu(
        city: 2900,
        line: '371900000000',
        date: boundary.subtract(const Duration(milliseconds: 1)),
      )?.display,
      '隧道九线',
    );
    expect(
      tu(city: 2900, line: '371900000000', date: boundary)?.display,
      '浦东73',
    );
    expect(
      tu(
        city: 2900,
        line: '371900000000',
        date: DateTime.utc(2018),
        language: 3,
      )?.display,
      'Suidao 9',
    );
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

  test('TU Shenzhen old terminal wins only when it contains the formula', () {
    const terminal = '0000000224000002';
    final old = DateTime.utc(2024, 12, 31, 19, 59, 59);
    final matched = tu(
      city: 5840,
      line: '001500000000',
      terminal: terminal,
      date: old,
    );
    expect(matched?.display, 'M292');
    expect(matched?.historicalEntry?.sourceField, 'M0.K.a');
    expect(matched?.staticEntry?.triplet?.line, '西部公汽');
    expect(matched?.routeName, 'M292');
    expect(
      tu(
        city: 5840,
        line: '002000000000',
        terminal: terminal,
        date: old,
      )?.display,
      '3',
    );
    expect(
      tu(
        city: 5840,
        line: '001500000000',
        terminal: terminal,
        date: DateTime.utc(2024, 12, 31, 20),
      )?.display,
      '2',
    );
  });

  test('Shenzhen tram masks the bus operator placeholder', () {
    const terminal = '0000000236000000';
    expect(tu(city: 5840, line: '001500000000', terminal: terminal), isNull);
    expect(
      bus.lookupCu(
        cuCityCode: 5180,
        txCuPos: '000036000000',
        carrier: 1,
        date: current,
        shenzhenCard: true,
      ),
      isNull,
    );
  });

  test(
    'Chengdu BRT looks up the terminal suffix without using route bytes',
    () {
      final result = tu(
        city: 6510,
        line: 'AABBCCDDEEFF',
        terminal: 'DEAD000100212401',
        carrier: 13,
      );
      expect(result?.display, '府南新区');
      expect(result?.staticEntry?.key, '000100212401');
      expect(
        tu(city: 6510, line: 'AABBCCDDEEFF', terminal: 'DEAD000100212401'),
        isNull,
      );
    },
  );

  test('CU, LNT and TU line keys stay in their respective namespaces', () {
    final cu = bus.lookupCu(
      cuCityCode: 2000,
      txCuPos: '2000260101A0',
      carrier: 13,
      date: current,
    );
    expect(cu?.staticEntry?.key, '2000260101');
    expect(cu?.display, '南桥汽车站');
    final lnt = bus.lookupLnt(txCuPos: '010000170000');
    expect(lnt?.staticEntry?.key, '01000017');
    expect(lnt?.staticEntry?.triplet?.line, '');
    expect(bus.lookupLnt(txCuPos: '2000260101A0'), isNull);
    expect(
      bus.lookupCu(
        cuCityCode: 2000,
        txCuPos: '010000170000',
        carrier: 1,
        date: current,
      ),
      isNull,
    );
  });

  test(
    'CU Shenzhen old terminal is dated and has no TU arithmetic fallback',
    () {
      BusLookupResult? lookup(DateTime date) => bus.lookupCu(
        cuCityCode: 5180,
        txCuPos: '000024000002',
        carrier: 1,
        date: date,
        shenzhenCard: true,
      );
      expect(lookup(DateTime.utc(2024, 12, 31, 19))?.display, 'M292');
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
