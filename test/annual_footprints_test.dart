import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/trips/annual_footprints.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';

const _cityA = AnnualFootprintPlace(id: 'city:a', label: '甲城');
const _cityB = AnnualFootprintPlace(id: 'city:b', label: '乙城');
const _stationA = AnnualFootprintPlace(id: 'tu:a:1', label: '人民广场');
const _stationB = AnnualFootprintPlace(id: 'tu:b:1', label: '人民广场');
const _lineA = AnnualFootprintPlace(id: 'tu:a:bus:1', label: '1路');
const _lineB = AnnualFootprintPlace(id: 'tu:b:bus:1', label: '1路');

AnnualFootprintTrip _trip(
  String id,
  DateTime date, {
  AnnualFootprintTimePrecision precision = AnnualFootprintTimePrecision.day,
  TripModeFilter mode = TripModeFilter.rail,
  Map<String, String> cards = const {'a': '甲卡'},
  List<AnnualFootprintEndpoint> endpoints = const [],
}) => AnnualFootprintTrip(
  id: id,
  cards: cards,
  clock: AnnualFootprintClock(date, precision: precision),
  mode: mode,
  endpoints: endpoints,
);

void main() {
  test('年度按提供的民用日期分组，同日多张卡仍只算一天', () {
    final report = AnnualFootprints.fromTrips([
      _trip('older', DateTime(2025, 12, 31, 23, 55)),
      _trip(
        'arrival',
        DateTime.utc(2026, 1, 1, 0, 3),
        precision: AnnualFootprintTimePrecision.minute,
        cards: {'a': '甲卡', 'import': '关联档案'},
      ),
      _trip(
        'other-card',
        DateTime(2026, 1, 1, 20, 33),
        cards: {'b': '乙卡'},
        mode: TripModeFilter.bus,
      ),
      _trip('december', DateTime(2026, 12, 31, 23, 59)),
    ]);
    expect(report.years, [2026, 2025]);
    expect(report.defaultYear(2026), 2026);
    expect(report.defaultYear(2027), 2026);
    expect(report.defaultYear(2024), 2024);
    final year = report.forYear(2026);
    expect(year.tripCount, 3);
    expect(year.dayCount, 2);
    expect(year.monthCounts, [2, ...List.filled(10, 0), 1]);
    expect(year.modeCounts, {TripModeFilter.rail: 2, TripModeFilter.bus: 1});
    expect(year.cards, {'a': '甲卡', 'import': '关联档案', 'b': '乙卡'});
    expect(year.trips.map((trip) => trip.id), [
      'december',
      'arrival',
      'other-card',
    ]);
    expect(report.forYear(2025).trips.single.id, 'older');
  });

  test('跨城行程保持一趟，同一趟同一站只计一次，同名不同站分开', () {
    final year = AnnualFootprints.fromTrips([
      _trip(
        'cross-city',
        DateTime(2026, 2, 1),
        endpoints: const [
          AnnualFootprintEndpoint(city: _cityA, station: _stationA),
          AnnualFootprintEndpoint(city: _cityB, station: _stationB),
        ],
      ),
      _trip(
        'same-station',
        DateTime(2026, 2, 5),
        endpoints: const [
          AnnualFootprintEndpoint(city: _cityA, station: _stationA),
          AnnualFootprintEndpoint(city: _cityA, station: _stationA),
        ],
      ),
    ]).forYear(2026);
    expect(year.tripCount, 2);
    expect(year.stations.map((station) => station.place.id), [
      _stationA.id,
      _stationB.id,
    ]);
    expect(year.stations.first.tripIds, ['same-station', 'cross-city']);
    expect(year.stations.first.latestDate, DateTime.utc(2026, 2, 5));
    expect(year.stations.last.tripIds, ['cross-city']);
    expect(year.cities.map((city) => city.count), [2, 1]);
    expect(year.stationCountsByCity, {_cityA.id: 1, _cityB.id: 1});
  });

  test('仅公交的年报保留可核实线路，不凭空创建站点或合并同名线路', () {
    final report = AnnualFootprints.fromTrips([
      _trip(
        'bus-a',
        DateTime(2026, 2, 1),
        mode: TripModeFilter.bus,
        endpoints: const [
          AnnualFootprintEndpoint(city: _cityA, line: _lineA),
          AnnualFootprintEndpoint(city: _cityA, line: _lineA),
        ],
      ),
      _trip(
        'bus-b',
        DateTime(2026, 2, 1),
        mode: TripModeFilter.bus,
        endpoints: const [AnnualFootprintEndpoint(city: _cityB, line: _lineB)],
      ),
    ]);
    final year = report.forYear(2026);
    expect(year.stations, isEmpty);
    expect(year.lines.map((line) => line.place.id), [_lineA.id, _lineB.id]);
    expect(year.lines.map((line) => line.count), [1, 1]);
    expect(year.modeCounts, {TripModeFilter.bus: 2});
    expect(year.stationCountsByCity, {_cityA.id: 0, _cityB.id: 0});
  });

  test('时钟截断到可信精度，不做时区换算', () {
    final value = DateTime(2026, 1, 1, 0, 19, 20, 345);
    AnnualFootprintClock clock(AnnualFootprintTimePrecision precision) =>
        AnnualFootprintClock(value, precision: precision);
    expect(clock(AnnualFootprintTimePrecision.day).value, DateTime.utc(2026));
    expect(
      clock(AnnualFootprintTimePrecision.minute).value,
      DateTime.utc(2026, 1, 1, 0, 19),
    );
    expect(
      clock(AnnualFootprintTimePrecision.second).value,
      DateTime.utc(2026, 1, 1, 0, 19, 20),
    );
  });

  for (final (label, trips, expected)
      in <(String, List<AnnualFootprintTrip>, String?)>[
        ('日期唯一即为最早记录', [_trip('a', DateTime(2026, 1, 1))], 'a'),
        (
          '时间区间不重叠时确定最早一趟',
          [
            _trip('a', DateTime(2026, 1, 1, 9), precision: .minute),
            _trip('b', DateTime(2026, 1, 1, 9, 1), precision: .second),
          ],
          'a',
        ),
        (
          '日期级记录与同日其他趟重叠时只确定最早日期',
          [
            _trip('a', DateTime(2026, 1, 1, 9)),
            _trip('b', DateTime(2026, 1, 1, 10), precision: .second),
          ],
          null,
        ),
        (
          '同分钟内的分钟级与秒级证据重叠时不强排',
          [
            _trip('a', DateTime(2026, 1, 1, 9), precision: .minute),
            _trip('b', DateTime(2026, 1, 1, 9, 0, 30), precision: .second),
          ],
          null,
        ),
        (
          '完全相同的时刻不能由身份证明先后',
          [
            _trip('a', DateTime(2026, 1, 1, 9), precision: .second),
            _trip('b', DateTime(2026, 1, 1, 9), precision: .second),
          ],
          null,
        ),
      ]) {
    test(label, () {
      final earliest = AnnualFootprints.fromTrips([
        _trip('later', DateTime(2026, 1, 2)),
        ...trips.reversed,
      ]).forYear(2026).earliest!;
      expect(earliest.date, DateTime.utc(2026));
      expect(earliest.tripIds, unorderedEquals(trips.map((trip) => trip.id)));
      expect(earliest.tripId, expected);
    });
  }

  test('区分空卡包、无可统计行程、能读部分批次和档案读取失败', () {
    final empty = AnnualFootprints.fromTrips([]);
    expect(empty.defaultYear(2026), 2026);
    expect(empty.years, isEmpty);
    expect(empty.readableCardIds, isEmpty);
    expect(empty.unreadableCardIds, isEmpty);
    expect(empty.forYear(2026).monthCounts, List.filled(12, 0));
    expect(empty.forYear(2026).earliest, isNull);

    final partial = AnnualFootprints.fromTrips(
      [_trip('a', DateTime(2025))],
      readableCardIds: ['no-trip', 'partly-readable'],
      unreadableCardIds: ['partly-readable', 'unreadable'],
    );
    expect(partial.readableCardIds, {'a', 'no-trip', 'partly-readable'});
    expect(partial.unreadableCardIds, {'partly-readable', 'unreadable'});
    expect(partial.forYear(2026).tripCount, 0);
    expect(partial.forYear(2025).tripCount, 1);
  });

  test('相同内容但不同身份的行程不误合并，重复身份必须由投影先核实', () {
    final date = DateTime(2026);
    final a = _trip('a', date);
    final b = _trip('b', date, cards: {'b': '乙卡'});
    expect(AnnualFootprints.fromTrips([a, b]).forYear(2026).tripCount, 2);
    expect(() => AnnualFootprints.fromTrips([a, a]), throwsArgumentError);
  });
}
