import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_spending.dart';

class _CountedDebits extends ListBase<GallerySpendingEntry> {
  _CountedDebits(this.rows);
  final List<GallerySpendingEntry> rows;
  int reads = 0;
  @override
  int get length => rows.length;
  @override
  GallerySpendingEntry operator [](int i) {
    reads++;
    return rows[i];
  }

  @override
  void operator []=(int i, GallerySpendingEntry entry) =>
      throw UnsupportedError('read only');
  @override
  set length(int value) => throw UnsupportedError('read only');
}

class _TimedDebit extends MapView<String, dynamic> {
  _TimedDebit(String time) : super({'kind': 'bus', 'time': time});
  int timeReads = 0;
  @override
  dynamic operator [](Object? key) {
    if (key == 'time') timeReads++;
    return super[key];
  }
}

void main() {
  test('全年、月和任意日期只取日汇总，明细按排序位置直接定位', () {
    final first = DateTime.utc(2025, 1, 1);
    final source = [
      for (var i = 0; i < 20000; i++)
        GallerySpendingEntry(
          {'kind': i.isOdd ? 'rail' : 'bus', 'time': '10:00'},
          first.add(Duration(days: i ~/ 25)),
          120 + i % 10,
          i,
          rideId: i ~/ 5,
        ),
      const GallerySpendingEntry({'kind': 'bus'}, null, 50, 20000),
    ];
    final original = GallerySpendingSummary.fromEntries(
      GalleryCurrency.cny,
      source,
    );
    final rows = _CountedDebits(original.entries);
    final indexed = GallerySpendingSummary.fromIndexed(
      [(currency: GalleryCurrency.cny, entries: rows)],
      total: original.total,
      rideCount: original.rideCount,
      datedTotal: original.datedTotal,
      undatedCount: 1,
      amountOutOfRange: false,
      daily: original.daily,
      categories: original.categories,
      dayGroups: original.indexDays(),
    );
    for (final range in [
      GallerySpendingSelection.forPeriod(
        GallerySpendingPeriod.year,
        DateTime.utc(2026),
      ),
      GallerySpendingSelection.forPeriod(
        GallerySpendingPeriod.month,
        DateTime.utc(2025, 2),
      ),
      GallerySpendingSelection.between(
        DateTime.utc(2025, 7, 1),
        DateTime.utc(2026, 12, 8),
      ),
      GallerySpendingSelection.between(
        DateTime.utc(2024, 12, 14),
        DateTime.utc(2024, 12, 31),
      ),
    ]) {
      final expected = original.inRange(range);
      rows.reads = 0;
      final actual = indexed.inRange(range);
      expect(actual.total, expected.total);
      expect(actual.categories, expected.categories);
      expect(actual.daily, expected.daily);
      expect(actual.rideCount, expected.rideCount);
      expect(actual.undatedCount, 1);
      expect(actual.entries.length, expected.entries.length);
      expect(rows.reads, 0);
      expect(actual.entries.firstOrNull, expected.entries.firstOrNull);
      expect(actual.entries.lastOrNull, expected.entries.lastOrNull);
      expect(rows.reads, lessThanOrEqualTo(2));
    }
  });

  test('同一行程的多笔扣款跨日期时不跨日累加乘车次数', () {
    final source = GallerySpendingSummary.fromEntries(GalleryCurrency.cny, [
      for (var n = 1; n <= 2; n++)
        GallerySpendingEntry(
          {'kind': 'rail'},
          DateTime.utc(2026, 1, n),
          100,
          n,
          rideId: 2,
        ),
    ]);
    expect(source.indexDays(), isNull);
    expect(
      source
          .inRange(
            GallerySpendingSelection.forPeriod(
              GallerySpendingPeriod.year,
              DateTime.utc(2026),
            ),
          )
          .rideCount,
      1,
    );
  });

  test('冷开已归档的消费概览无需重读或重排每笔扣款，筛选仍按乘车来源计数', () {
    final first = DateTime.utc(2026, 11, 1);
    final last = DateTime.utc(2026, 11, 2);
    final later = _TimedDebit('09:00');
    final earlier = _TimedDebit('08:00');
    final entries = [
      GallerySpendingEntry(later, last, 300, 1, rideId: 8),
      GallerySpendingEntry(earlier, last, 200, 0, rideId: 8),
      GallerySpendingEntry(earlier, first, 100, 2),
      GallerySpendingEntry(earlier, null, 50, 3),
    ];
    final all = GallerySpendingSummary.fromIndexed(
      [(currency: GalleryCurrency.cny, entries: entries)],
      total: 650,
      rideCount: 3,
      datedTotal: 600,
      undatedCount: 1,
      amountOutOfRange: false,
      daily: {first: 100, last: 500},
      categories: const {'公共汽电车': 650},
    );
    expect(all.total, 650);
    expect(all.dailyAverage, 300);
    expect(all.rideCount, 3);
    expect(all.buckets.map((b) => b.amount), [100, 500]);
    expect(all.entries.first, same(entries.first));
    expect(later.timeReads + earlier.timeReads, 0);
    final day = all.inRange(GallerySpendingSelection.between(last, last));
    expect(day.total, 500);
    expect(day.rideCount, 1);
    expect(day.undatedCount, 1);
    expect(day.entries.map((e) => e.index), [1, 0]);
  });

  test('查看千笔消费的总额与趋势无需排序明细，展开明细时保持时间顺序', () {
    final records = List.generate(
      1000,
      (i) => _TimedDebit(i.isEven ? '08:00' : '09:00'),
    );
    final day = DateTime.utc(2026, 12, 7);
    final summary = GallerySpendingSummary.fromEntries(GalleryCurrency.cny, [
      for (final (i, record) in records.indexed)
        GallerySpendingEntry(record, day, 200, i),
    ]);
    expect(summary.total, 200000);
    expect(summary.buckets.single.amount, 200000);
    expect(records.fold<int>(0, (sum, r) => sum + r.timeReads), 0);
    expect(summary.entries.first.record, same(records[1]));
    expect(summary.entries.last.record, same(records[998]));
  });
  GalleryRecord debit(
    String? day, {
    String amount = '−¥2.00',
    String kind = 'rail',
  }) => {'isoDate': ?day, 'kind': kind, 'amount': amount};

  test('日均以整数最小单位四舍五入，大额记录不会丢失最后一分', () {
    final day = DateTime.utc(2026, 11, 1);
    const fen = 9007199254740993;
    final all = GallerySpendingSummary.fromEntries(GalleryCurrency.cny, [
      GallerySpendingEntry(const {'kind': 'bus'}, day, fen, 0),
    ]);
    expect(all.dailyAverage, fen);
    final both = all.inRange(
      GallerySpendingSelection.between(day, DateTime.utc(2026, 11, 2)),
    );
    expect(both.dailyAverage, 4503599627370497);
  });

  test('all history includes undated spending without inventing dates', () {
    final rows = [
      debit('2026-10-01'),
      debit(null),
      debit('2026-10-03', kind: 'shop'),
      debit('2026-10-02', amount: '+¥20.00'),
      debit('2026-10-02', kind: 'event'),
    ];
    final original = jsonEncode(rows);
    final summary = GallerySpendingSummary(GalleryCurrency.cny, rows);
    expect(summary.total, 600);
    expect(summary.datedTotal, 400);
    expect(summary.rideCount, 2);
    expect(summary.dailyAverage, 133);
    expect(summary.undatedCount, 1);
    expect(summary.entries.last.date, isNull);
    expect(summary.categories, {'轨道交通': 400, '其他': 200});
    expect(summary.buckets.map((entry) => entry.amount), [200, 0, 200]);
    expect(jsonEncode(rows), original);
  });

  test(
    'date ranges include both boundaries and retain the original records',
    () {
      final rows = [
        debit('2026-10-01'),
        debit('2026-10-02'),
        debit('2026-10-03'),
        debit('2026-10-04'),
        debit(null),
      ];
      final summary = GallerySpendingSummary(
        GalleryCurrency.cny,
        rows,
        selection: GallerySpendingSelection.between(
          DateTime(2026, 10, 2),
          DateTime(2026, 10, 3),
        ),
      );
      expect(summary.total, 400);
      expect(summary.entries.map((entry) => entry.date!.day), [3, 2]);
      expect(summary.entries.first.record, same(rows[2]));
      expect(summary.dailyAverage, 200);
      expect(summary.undatedCount, 1);
      expect(
        () =>
            GallerySpendingSelection.between(DateTime(2026, 2), DateTime(2026)),
        throwsArgumentError,
      );
    },
  );

  test(
    'calendar navigation handles weeks, leap months, years and custom spans',
    () {
      final week = GallerySpendingSelection.forPeriod(
        GallerySpendingPeriod.week,
        DateTime(2027, 1, 1),
      );
      expect(week.start, DateTime.utc(2026, 12, 28));
      expect(week.end, DateTime.utc(2027, 1, 3));
      expect(week.shift(1).start, DateTime.utc(2027, 1, 4));
      final february = GallerySpendingSelection.forPeriod(
        GallerySpendingPeriod.month,
        DateTime(2028, 2, 29),
      );
      expect(february.end, DateTime.utc(2028, 2, 29));
      expect(february.shift(-1).end, DateTime.utc(2028, 1, 31));
      final year = GallerySpendingSelection.forPeriod(
        GallerySpendingPeriod.year,
        DateTime(2028, 2),
      );
      expect(year.shift(-1).end, DateTime.utc(2027, 12, 31));
      final custom = GallerySpendingSelection.between(
        DateTime(2026, 12, 30),
        DateTime(2027, 1, 2),
      ).shift(1);
      expect(custom.start, DateTime.utc(2027, 1, 3));
      expect(custom.end, DateTime.utc(2027, 1, 6));
    },
  );

  test('invalid dates and other currencies never become dated spending', () {
    final rows = [
      debit('2026-02-30'),
      debit('2026-10-27T00:00:00Z'),
      debit(null, amount: '−HK\$2.00'),
      debit('2026-10-27', amount: '—'),
    ];
    final summary = GallerySpendingSummary(GalleryCurrency.cny, rows);
    expect(summary.total, 400);
    expect(summary.undatedCount, 2);
    expect(summary.dailyAverage, isNull);
    expect(summary.buckets, isEmpty);
    expect(GallerySpendingSummary(null, rows).format(0), '暂不可用');
  });

  test('monthly and yearly buckets sum retained minor units accurately', () {
    final selection = GallerySpendingSelection.forPeriod(
      GallerySpendingPeriod.year,
      DateTime(2028),
    );
    final summary = GallerySpendingSummary(GalleryCurrency.hkd, [
      debit('2028-02-29', amount: '−HK\$10.60'),
      debit('2028-12-31', amount: '−HK\$1.01'),
    ], selection: selection);
    expect(summary.total, 1161);
    expect(summary.buckets.length, 12);
    expect(summary.buckets[1].amount, 1060);
    expect(summary.buckets.last.amount, 101);
    final years = GallerySpendingSummary(GalleryCurrency.jpy, [
      debit('2025-01-01', amount: '−157 JPY'),
      debit('2027-01-01', amount: '−180 JPY'),
    ]);
    expect(years.buckets.map((entry) => entry.amount), [157, 0, 180]);
    expect(years.format(years.total), 'JP￥337');
  });

  test('undated frozen Suica and Octopus history remains visible in all', () {
    final data = GalleryData(
      jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
          as GalleryRecord,
    );
    final original = jsonEncode(data.json);
    expect(
      GallerySpendingSummary(GalleryCurrency.jpy, data.ledger('suica')).total,
      337,
    );
    expect(
      GallerySpendingSummary(GalleryCurrency.hkd, data.ledger('octopus')).total,
      1060,
    );
    expect(jsonEncode(data.json), original);
  });
}
