import 'dart:collection';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/trips/annual_footprints.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';

class _Reads<T> extends ListBase<T> {
  _Reads(this.data);
  final List<T> data;
  int count = 0;
  @override
  int get length => data.length;
  @override
  T operator [](int i) {
    count++;
    return data[i];
  }

  @override
  void operator []=(int i, T v) => throw UnsupportedError('read only');
  @override
  set length(int n) => throw UnsupportedError('read only');
}

AnnualFootprintTrip _trip(
  String card,
  int n,
  DateTime at, {
  bool dateOnly = false,
}) => AnnualFootprintTrip(
  id: '$card-$n',
  cards: {card: '卡 $card'},
  clock: AnnualFootprintClock(
    at,
    precision: dateOnly
        ? AnnualFootprintTimePrecision.day
        : AnnualFootprintTimePrecision.second,
  ),
  mode: n.isOdd ? TripModeFilter.bus : TripModeFilter.rail,
  endpoints: [
    for (final station in ['one', n % 3 == 0 ? 'one' : 's${n % 7}'])
      AnnualFootprintEndpoint(
        city: const AnnualFootprintPlace(id: 'city', label: '同城'),
        station: AnnualFootprintPlace(id: station, label: '$station / $card'),
        line: AnnualFootprintPlace(id: 'line${n % 4}', label: '线路${n % 4}'),
      ),
  ],
);

AnnualFootprintYear _packed(
  AnnualFootprintYear year, {
  _Reads<AnnualFootprintTrip>? trips,
}) {
  final ids = <int>[];
  final raw = jsonDecode(jsonEncode(year.toIndex(ids))) as Map<String, dynamic>;
  return AnnualFootprintYear.fromIndex(raw, trips ?? year.trips, ids);
}

void main() {
  test('恢复整年及任意排名的首尾票据，不逐笔展开上万条历史', () {
    final y = AnnualFootprints.fromTrips([
      for (var i = 0; i < 12000; i++)
        _trip('a', i, DateTime.utc(2026, 1, 1).add(Duration(minutes: i))),
    ]).forYear(2026);
    final access = _Reads(y.trips);
    final restored = _packed(y, trips: access);
    expect(restored.tripCount, 12000);
    expect(restored.monthCounts.first, 12000);
    expect(restored.dayCount, 9);
    expect(restored.stations.first.count, 12000);
    expect(restored.stations.first.trips.first.id, 'a-11999');
    expect(restored.stations.first.trips.last.id, 'a-0');
    expect(restored.earliest!.tripId, 'a-0');
    expect(restored.earliest!.tripIds.length, 1440);
    expect(access.count, lessThan(12));
  });
  test('百张卡合并只读年度摘要，最早一趟只展开归属卡，月筛选避开相邻月份', () {
    final start = DateTime.utc(2026, 1, 1);
    final cards = <_Reads<AnnualFootprintTrip>>[];
    final years = <AnnualFootprintYear>[];
    for (var c = 0; c < 100; c++) {
      final year = AnnualFootprints.fromTrips([
        for (var n = 0; n < 365; n++)
          _trip('id$c', n, start.add(Duration(days: n, minutes: c))),
      ]).forYear(2026);
      final access = _Reads(year.trips);
      cards.add(access);
      years.add(_packed(year, trips: access));
    }
    final y = AnnualFootprints.combine(years.reversed).forYear(2026);
    expect(y.tripCount, 36500);
    expect(y.earliest!.tripId, 'id0-0');
    expect(y.earliest!.tripIds.length, 100);
    expect(cards.fold<int>(0, (a, v) => a + v.count), 0);
    expect(y.earliest!.trip?.id, 'id0-0');
    expect(cards.where((v) => v.count > 0), [cards.first]);
    final june = y.inMonth(6);
    expect(june, hasLength(3000));
    expect(june.first.clock.date, DateTime.utc(2026, 6, 30));
    expect(june.last.clock.date, DateTime.utc(2026, 6, 1));
    expect(cards.fold<int>(0, (a, v) => a + v.count), lessThan(220));
  });
  test('多卡归并保持同日去重、排名顺序、同名地点、最早时间精度与月筛选', () {
    final raw = [
      for (final id in ['a', 'b', 'c'])
        for (var i = 0; i < 121; i++)
          _trip(
            id,
            i,
            DateTime.utc(2026, 1, 1).add(Duration(days: i, hours: i % 9)),
            dateOnly: id == 'b' && i == 0,
          ),
      _trip('d', 1, DateTime.utc(2025, 10, 1)),
    ];
    final expected = AnnualFootprints.fromTrips(raw);
    final pieces = [
      for (final id in ['a', 'b', 'c', 'd'])
        _packed(
          AnnualFootprints.fromTrips(raw.where((t) => t.cards.containsKey(id)))
              .forYear(id == 'd' ? 2025 : 2026),
        ),
    ];
    final combined = AnnualFootprints.combine(
      pieces.reversed,
      readableCardIds: ['empty'],
      unreadableCardIds: ['partial'],
    );
    expect(combined.years, [2026, 2025]);
    expect(combined.readableCardIds, {'a', 'b', 'c', 'd', 'empty'});
    expect(combined.unreadableCardIds, {'partial'});
    final y = combined.forYear(2026), control = expected.forYear(2026);
    expect(y.tripCount, 363);
    expect(y.dayCount, 121);
    expect(y.earliest!.tripId, isNull);
    expect(y.earliest!.tripIds, control.earliest!.tripIds);
    expect(
      y.earliestTrips.map((t) => t.id),
      control.earliest!.tripIds.reversed,
    );
    expect(y.stationCountsByCity, control.stationCountsByCity);
    expect(y.monthCounts, control.monthCounts);
    expect(y.modeCounts, control.modeCounts);
    for (final month in [1, 2, 3, 4, 5, 6, 12]) {
      expect(
        y.inMonth(month).map((t) => t.id),
        control.trips
            .where((t) => t.clock.value.month == month)
            .map((t) => t.id),
      );
    }
    expect(y.trips.map((e) => e.id), control.trips.map((e) => e.id));
    for (final (a, b) in [
      (y.cities, control.cities),
      (y.lines, control.lines),
      (y.stations, control.stations),
    ]) {
      expect(a.map((r) => r.place.label), b.map((r) => r.place.label));
      for (final (i, item) in a.indexed) {
        expect(item.tripIds, b[i].tripIds);
        expect(item.latestDate, b[i].latestDate);
      }
    }
    expect(() => y.trips.removeLast(), throwsUnsupportedError);
  });
  test('跨卡年度索引保留同码最近核实名和最后到访日，地区占位名不覆盖城市名', () {
    AnnualFootprintTrip ride(String card, int month, String label) =>
        AnnualFootprintTrip(
          id: '$card-$month',
          cards: {card: card},
          clock: AnnualFootprintClock(DateTime.utc(2026, month)),
          mode: TripModeFilter.bus,
          endpoints: [
            AnnualFootprintEndpoint(
              city: AnnualFootprintPlace(id: 'tu:3100', label: label),
            ),
          ],
        );
    final a = [ride('a', 1, '上海市'), ride('a', 12, '地区 3100')];
    final b = [ride('b', 6, '上海')];
    final c = [ride('c', 9, '3100')];
    AnnualFootprintYear year(List<AnnualFootprintTrip> rides) =>
        AnnualFootprints.fromTrips(rides).forYear(2026);
    final aYear = _packed(year(a));
    expect(aYear.cities.single.place.label, '上海市');
    expect(aYear.cities.single.latestDate, DateTime.utc(2026, 12));
    final bYear = _packed(year(b));
    final cYear = _packed(year(c));
    for (final report in [
      year([...a, ...b, ...c]),
      AnnualFootprints.combine([aYear, bYear, cYear]).forYear(2026),
      AnnualFootprints.combine([cYear, bYear, aYear]).forYear(2026),
    ]) {
      final city = report.cities.single;
      expect(city.place.label, '上海');
      expect(city.latestDate, DateTime.utc(2026, 12));
      expect(city.tripIds, ['a-12', 'c-9', 'b-6', 'a-1']);
    }
  });

  test('传入不完整的排名目录或错配的行数不得发布半份报告', () {
    final y = AnnualFootprints.fromTrips([
      _trip('a', 1, DateTime.utc(2026, 1, 1)),
    ]).forYear(2026);
    final ids = <int>[];
    final raw = y.toIndex(ids);
    expect(
      () => AnnualFootprintYear.fromIndex(raw, [], ids),
      throwsFormatException,
    );
    expect(
      () => AnnualFootprintYear.fromIndex(raw, y.trips, []),
      throwsFormatException,
    );
  });
}
