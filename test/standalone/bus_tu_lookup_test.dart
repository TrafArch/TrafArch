import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../standalone/bus_tu/bus_tu.dart';
import '../support/online_reference_fixture.dart';

void main() {
  late BusTuDatabase bus;
  final current = DateTime.utc(2025, 1, 1);

  BusLookupResult? tu(
    int city,
    String line, {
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

  BusLookupResult? lookupRecord(
    List<int> bytes, {
    int carrier = 1,
    int? classification,
    bool showStop = false,
  }) => bus.lookupTuRecord(
    bytes,
    carrier: carrier,
    classification: classification,
    amountCents: -200,
    date: current,
    showBeijingBusStop: showStop,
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
        1000,
        '0443000A0001',
        terminal: '000000000000ABCD',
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
      expect(tu(5810, field)?.display, 'TU位置');
    },
  );

  test('an empty prefix remains a match and masks fallback', () {
    final result = tu(2900, '260FFFFFFFFF');
    expect(result?.staticEntry?.key, '2900260');
    expect(result?.staticEntry?.triplet?.station, '');
    expect(result?.display, isNull);
  });

  test('Shanghai formula uses date, bus carrier classification and display setting', () {
    final boundary = DateTime.utc(2019, 10, 25, 20);
    expect(
      tu(
        2900,
        '083500000000',
        date: boundary.subtract(const Duration(milliseconds: 1)),
      )?.display,
      '835',
    );
    expect(tu(2900, '083500000000', date: boundary)?.display, '71 T2');
    expect(tu(2900, '000100000000', classification: 2, carrier: 2), isNull);
    expect(tu(2900, '000100000000', showBusNo: false), isNull);
  });

  test('Shanghai names only come from the installed package', () {
    expect(tu(2900, '311400000000')?.display, '示例支线');
    expect(tu(2900, '311400000000', language: 3)?.display, isNull);
  });

  test('ordinary fallback respects rail lookup misses and hits', () {
    expect(tu(2900, '083500000000', classification: 2)?.display, '71 T2');
    expect(tu(2900, '000100000000', classification: 2), isNull);
    expect(
      tu(2900, '083500000000', classification: 1, carrier: 8)?.display,
      '71 T2',
    );
  });

  test('accepts the explicitly assigned generic fallback city', () {
    expect(tu(-2, '004200000000')?.display, '42');
    expect(tu(-2, '004200000000', carrier: 13), isNull);
    expect(tu(0, '004200000000'), isNull);
  });

  test('Beijing numbered stop is optional and uses the UI language', () {
    final result = tu(
      1000,
      '002A000A0001',
      showBeijingBusStop: true,
      uiLanguage: 3,
    );
    expect(result?.display, '42');
    expect(result?.numberedStop, 10);
    expect(result?.secondaryDisplay, 'Stop 10');
    expect(tu(1000, '002A000A0001')?.numberedStop, isNull);
    expect(
      tu(1000, '002A010A0001', showBeijingBusStop: true)?.numberedStop,
      isNull,
    );
    expect(
      tu(1000, '0443000A0001', showBeijingBusStop: true)?.numberedStop,
      isNull,
    );
  });

  test('raw TU Beijing forwards the numbered-stop setting', () {
    final bytes = List<int>.filled(48, 0)
      ..[11] = 0x2a
      ..[13] = 0x0a
      ..[15] = 0x01
      ..[32] = 0x10;
    final result = lookupRecord(bytes, classification: 1, showStop: true);
    expect(result?.display, '42');
    expect(result?.numberedStop, 10);
    expect(result?.secondaryDisplay, '站点10');
  });

  test('深圳历史线路名只补充完整匹配的数字线路号', () {
    BusLookupResult? lookup(String head) => tu(
      5840,
      '${head}00000000',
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
        5840,
        '001500000000',
        terminal: '0000000224ABCD02',
        date: DateTime.utc(2024, 1, 1),
      )?.display,
      'M02路',
    );
  });

  final historyTime = DateTime.utc(2024);
  for (final suffix in ['24F00001', '24F00002']) {
    final terminal = '00000002$suffix';
    test('深圳同一终端按卡内完整线路号核对所有有效候选 $suffix', () {
      for (final (number, field, name) in [
        ('2', '001500000000', 'M02路'),
        ('12', '007900000000', 'M12路'),
      ]) {
        expect(
          bus.lookupRouteName(
            '5840',
            terminal,
            historyTime,
            routeNumber: number,
          ),
          name,
        );
        final result = tu(5840, field, terminal: terminal, date: historyTime);
        expect(result?.display, name);
        expect(result?.historicalEntry?.key, suffix);
        expect(result?.historicalEntry?.routeName, name);
      }
    });

    test('深圳未解出线路号时不从多个历史名称中任选一个 $suffix', () {
      expect(bus.lookupRouteName('5840', terminal, historyTime), isNull);
      expect(
        tu(5840, '000000000000', terminal: terminal, date: historyTime),
        isNull,
      );
    });
  }

  test('深圳同一线路号有多个有效名称时保留数字，过期后同名重复不冲突', () {
    const terminal = '0000000224F00003';
    final before = historyTime.subtract(const Duration(milliseconds: 1));
    final conflict = tu(5840, '001500000000', terminal: terminal, date: before);
    expect(conflict?.display, '2');
    expect(conflict?.historicalEntry, isNull);
    expect(
      bus.lookupRouteName('5840', terminal, before, routeNumber: '2'),
      isNull,
    );
    expect(bus.lookupRouteName('5840', terminal, historyTime), '快2路');
    expect(
      bus.lookupRouteName('5840', terminal, historyTime, routeNumber: '2'),
      '快2路',
    );
    expect(bus.lookupRouteName('5840', terminal, current), isNull);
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
    expect(lookupRecord(bytes, classification: 1)?.display, '71 T2');
    expect(lookupRecord(bytes.sublist(0, 47), classification: 1), isNull);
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
      expect(lookupRecord(bytes)?.display, '71 T2');
      expect(lookupRecord(bytes, carrier: 13), isNull);
    },
  );
}
