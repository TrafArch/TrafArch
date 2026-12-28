import 'dart:collection';

import '../features/trips/trip_filters.dart';
import 'gallery_calendar.dart';
import 'gallery_data.dart';

export 'gallery_calendar.dart';

enum GallerySpendingPeriod { all, week, month, year, custom }

DateTime? galleryRecordedDate(GalleryRecord record) {
  final text = record['isoDate'];
  if (text is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) {
    return null;
  }
  final parsed = DateTime.tryParse('${text}T00:00:00Z');
  return parsed != null && parsed.toIso8601String().startsWith('${text}T')
      ? parsed
      : null;
}

class GallerySpendingSelection {
  const GallerySpendingSelection.all()
    : period = GallerySpendingPeriod.all,
      start = null,
      end = null;

  GallerySpendingSelection.between(DateTime first, DateTime last)
    : period = GallerySpendingPeriod.custom,
      start = galleryCalendarDay(first),
      end = galleryCalendarDay(last) {
    if (end!.isBefore(start!)) throw ArgumentError('End precedes start');
  }

  const GallerySpendingSelection._(this.period, this.start, this.end);

  factory GallerySpendingSelection.forPeriod(
    GallerySpendingPeriod period,
    DateTime reference,
  ) {
    final day = galleryCalendarDay(reference);
    final monday = day.subtract(Duration(days: day.weekday - 1));
    return switch (period) {
      GallerySpendingPeriod.all => const GallerySpendingSelection.all(),
      GallerySpendingPeriod.week => GallerySpendingSelection._(
        period,
        monday,
        monday.add(const Duration(days: 6)),
      ),
      GallerySpendingPeriod.month => GallerySpendingSelection._(
        period,
        DateTime.utc(day.year, day.month),
        DateTime.utc(day.year, day.month + 1, 0),
      ),
      GallerySpendingPeriod.year => GallerySpendingSelection._(
        period,
        DateTime.utc(day.year),
        DateTime.utc(day.year, 12, 31),
      ),
      GallerySpendingPeriod.custom => GallerySpendingSelection.between(
        day,
        day,
      ),
    };
  }

  final GallerySpendingPeriod period;
  final DateTime? start, end;

  GallerySpendingSelection shift(int direction) {
    if (start == null) return this;
    return switch (period) {
      GallerySpendingPeriod.month => GallerySpendingSelection.forPeriod(
        period,
        DateTime.utc(start!.year, start!.month + direction),
      ),
      GallerySpendingPeriod.year => GallerySpendingSelection.forPeriod(
        period,
        DateTime.utc(start!.year + direction),
      ),
      GallerySpendingPeriod.week => GallerySpendingSelection.forPeriod(
        period,
        start!.add(Duration(days: 7 * direction)),
      ),
      GallerySpendingPeriod.custom => GallerySpendingSelection.between(
        start!.add(
          Duration(days: (end!.difference(start!).inDays + 1) * direction),
        ),
        end!.add(
          Duration(days: (end!.difference(start!).inDays + 1) * direction),
        ),
      ),
      GallerySpendingPeriod.all => this,
    };
  }

  bool contains(DateTime? date) =>
      period == GallerySpendingPeriod.all ||
      date != null && !date.isBefore(start!) && !date.isAfter(end!);
}

class GallerySpendingEntry {
  const GallerySpendingEntry(
    this.record,
    this.date,
    this.amount,
    this.index, {
    this.rideId,
  });
  final GalleryRecord record;
  final DateTime? date;
  final int amount, index;
  final int? rideId;
  String get category =>
      tripModeLabels[switch (record['kind']) {
        'rail' => TripModeFilter.rail,
        'bus' => TripModeFilter.bus,
        _ => TripModeFilter.other,
      }]!;
}

typedef GallerySpendingBucket = ({DateTime date, String label, int amount});
typedef GallerySpendingGroup = ({
  GalleryCurrency? currency,
  List<GallerySpendingEntry> entries,
});

/// The aggregation a trend bar represents; it follows the selected range.
enum GallerySpendingBucketUnit { day, month, year }

typedef GallerySpendingDay = ({
  DateTime date,
  int start,
  int count,
  int rides,
  Map<String, int> categories,
});

class _DebitRange extends ListBase<GallerySpendingEntry> {
  _DebitRange(this._entries, this._start, this.length);
  final List<GallerySpendingEntry> _entries;
  final int _start;
  @override
  final int length;
  @override
  GallerySpendingEntry operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return _entries[_start + index];
  }

  @override
  void operator []=(int index, GallerySpendingEntry value) =>
      throw UnsupportedError('只读消费明细');
  @override
  set length(int value) => throw UnsupportedError('只读消费明细');
}

/// A read-only projection of retained debits. No inferred dates or currencies.
class GallerySpendingSummary {
  factory GallerySpendingSummary(
    GalleryCurrency? currency,
    Iterable<GalleryRecord> records, {
    GallerySpendingSelection selection = const GallerySpendingSelection.all(),
  }) => GallerySpendingSummary.fromEntries(
    currency,
    _sampleEntries(currency, records),
    selection: selection,
  );

  /// Keep incompatible amounts apart. A date range may select just one
  /// currency even when the complete history cannot be totalled.
  factory GallerySpendingSummary.fromGroups(
    Iterable<GallerySpendingGroup> groups, {
    GallerySpendingSelection selection = const GallerySpendingSelection.all(),
  }) {
    final active =
        groups.length < 2 || selection.period == GallerySpendingPeriod.all
        ? groups
        : groups.where(
            (group) =>
                group.entries.any((entry) => selection.contains(entry.date)),
          );
    final selected = active.toList(growable: false);
    if (selected.length > 1 ||
        (selected.isNotEmpty && selected.single.currency == null)) {
      return GallerySpendingSummary._unavailable(selected, selection);
    }
    final group = selected.singleOrNull;
    return GallerySpendingSummary.fromEntries(
      group?.currency,
      group?.entries ?? const [],
      selection: selection,
    );
  }

  GallerySpendingSummary._unavailable(
    this._groups,
    this.selection, {
    this.amountOutOfRange = false,
  }) : currency = null {
    firstDay = selection.start;
    lastDay = selection.end;
  }

  factory GallerySpendingSummary.fromEntries(
    GalleryCurrency? currency,
    Iterable<GallerySpendingEntry> debits, {
    GallerySpendingSelection selection = const GallerySpendingSelection.all(),
  }) {
    final result = GallerySpendingSummary._single(currency, selection);
    if (result._accumulate(debits)) return result;
    // An in-range month or day can still be selected from the original
    // debits. Never publish partial totals from an overflowing range.
    return GallerySpendingSummary._unavailable(
      [(currency: currency, entries: result._debits)],
      selection,
      amountOutOfRange: true,
    );
  }

  GallerySpendingSummary._single(this.currency, this.selection)
    : _groups = const [],
      amountOutOfRange = false;

  /// Store contiguous calendar slices when each ride is confined to one day.
  /// A shared ride spanning days must still be counted only once per range.
  List<GallerySpendingDay>? indexDays() {
    if (currency == null || _groups.isNotEmpty) return null;
    final days = <GallerySpendingDay>[];
    var rides = 0;
    var start = 0;
    while (start < entries.length) {
      final date = entries[start].date;
      var end = start + 1;
      while (end < entries.length && entries[end].date == date) {
        end++;
      }
      final group = GallerySpendingSummary.fromEntries(
        currency,
        entries.getRange(start, end),
      );
      rides += group.rideCount;
      if (date != null) {
        days.add((
          date: date,
          start: start,
          count: end - start,
          rides: group.rideCount,
          categories: group.categories,
        ));
      }
      start = end;
    }
    return rides == rideCount ? days : null;
  }

  /// Restore an all-time projection in descending calendar and clock order.
  factory GallerySpendingSummary.fromIndexed(
    List<GallerySpendingGroup> groups, {
    required bool amountOutOfRange,
    required int total,
    required int datedTotal,
    required int rideCount,
    required int undatedCount,
    required Map<DateTime, int> daily,
    required Map<String, int> categories,
    List<GallerySpendingDay>? dayGroups,
  }) {
    const all = GallerySpendingSelection.all();
    if (amountOutOfRange ||
        groups.length > 1 ||
        (groups.isNotEmpty && groups.single.currency == null)) {
      return GallerySpendingSummary._unavailable(
        groups,
        all,
        amountOutOfRange: amountOutOfRange,
      );
    }
    final group = groups.singleOrNull;
    final summary = GallerySpendingSummary._single(group?.currency, all)
      .._sorted = group?.entries ?? const []
      .._days = dayGroups
      ..total = total
      ..datedTotal = datedTotal
      ..rideCount = rideCount
      ..undatedCount = undatedCount
      ..daily.addAll(daily)
      ..categories.addAll(categories);
    DateTime? start, end;
    for (final day in daily.keys) {
      if (start == null || day.isBefore(start)) start = day;
      if (end == null || day.isAfter(end)) end = day;
    }
    summary.firstDay = start;
    summary.lastDay = end;
    if (dayGroups != null) {
      var offset = 0;
      DateTime? previous;
      for (final day in dayGroups) {
        if (day.start != offset ||
            day.count <= 0 ||
            previous != null && !day.date.isBefore(previous) ||
            daily[day.date] !=
                day.categories.values.fold<int>(0, (a, b) => a + b)) {
          throw const FormatException('消费日期分组与明细不一致');
        }
        offset += day.count;
        previous = day.date;
      }
      if (dayGroups.length != daily.length ||
          offset + undatedCount != summary.entries.length) {
        throw const FormatException('消费分组数量不符');
      }
    }
    return summary;
  }

  bool _accumulate(Iterable<GallerySpendingEntry> debits) {
    DateTime? earliest, latest;
    final countedRides = <int>{};
    var overflow = false;
    for (final entry in debits) {
      final record = entry.record;
      final date = entry.date;
      final amount = entry.amount;
      if (currency == null || amount <= 0) continue;
      if (date == null) undatedCount++;
      if (!selection.contains(date)) continue;
      _debits.add(entry);
      if (overflow || amount > 0x7fffffffffffffff - total) {
        overflow = true;
        continue;
      }
      total += amount;
      if (const {'rail', 'bus', 'facility'}.contains(record['kind']) &&
          (entry.rideId == null || countedRides.add(entry.rideId!))) {
        rideCount++;
      }
      categories.update(
        entry.category,
        (sum) => sum + amount,
        ifAbsent: () => amount,
      );
      if (date != null) {
        if (earliest == null || date.isBefore(earliest)) earliest = date;
        if (latest == null || date.isAfter(latest)) latest = date;
        datedTotal += amount;
        daily.update(date, (sum) => sum + amount, ifAbsent: () => amount);
      }
    }
    firstDay = selection.start ?? earliest;
    lastDay = selection.end ?? latest;
    return !overflow;
  }

  final List<GallerySpendingGroup> _groups;
  final bool amountOutOfRange;

  /// Preserve each monetary unit and ride association in the archive index.
  /// The displayed total alone loses mixed-currency and overflow ranges.
  Iterable<GallerySpendingGroup> get debitGroups sync* {
    if (_groups.isNotEmpty) {
      yield* _groups;
    } else if (_debits.isNotEmpty) {
      yield (currency: currency, entries: _debits);
    }
  }

  bool get hasMixedCurrencies => _groups.length > 1;

  // An unsupported unit still establishes activity in the selected period.
  bool get hasDebits =>
      _debits.isNotEmpty ||
      _groups.any(
        (group) => group.entries.any((entry) => selection.contains(entry.date)),
      );

  List<GallerySpendingDay>? _days;
  List<GallerySpendingEntry>? _sorted;
  late final List<GallerySpendingEntry> _debits = _sorted ?? [];
  // Totals, charts and date filtering do not need a chronological list.
  late final List<GallerySpendingEntry> entries =
      _sorted ??
      (_debits..sort((a, b) {
        if (a.date == null && b.date != null) return 1;
        if (a.date != null && b.date == null) return -1;
        final date = a.date == null ? 0 : b.date!.compareTo(a.date!);
        if (date != 0) return date;
        if (a.date != null) {
          final time = (b.record['time'] as String? ?? '').compareTo(
            a.record['time'] as String? ?? '',
          );
          if (time != 0) return time;
        }
        return a.index.compareTo(b.index);
      }));

  /// Apply a date filter to the already interpreted debits of the entire card.
  GallerySpendingSummary inRange(GallerySpendingSelection range) {
    assert(selection.period == GallerySpendingPeriod.all);
    if (range.period == GallerySpendingPeriod.all) return this;
    if (_groups.isNotEmpty) {
      return GallerySpendingSummary.fromGroups(_groups, selection: range);
    }
    if (_days case final days?) {
      final result = GallerySpendingSummary._single(currency, range)
        ..firstDay = range.start
        ..lastDay = range.end
        ..undatedCount = undatedCount;
      int? start;
      var length = 0;
      for (final day in days) {
        if (day.date.isBefore(range.start!)) break;
        if (day.date.isAfter(range.end!)) continue;
        start ??= day.start;
        length += day.count;
        result.rideCount += day.rides;
        final amount = daily[day.date]!;
        result.daily[day.date] = amount;
        result.total += amount;
        for (final e in day.categories.entries) {
          result.categories[e.key] = (result.categories[e.key] ?? 0) + e.value;
        }
      }
      result.datedTotal = result.total;
      result._sorted = _DebitRange(entries, start ?? 0, length);
      return result;
    }
    return GallerySpendingSummary.fromEntries(
      currency,
      _debits,
      selection: range,
    );
  }

  static Iterable<GallerySpendingEntry> _sampleEntries(
    GalleryCurrency? currency,
    Iterable<GalleryRecord> records,
  ) sync* {
    var index = 0;
    for (final record in records) {
      final position = index++;
      if (record['kind'] == 'event') continue;
      final amount = currency?.debit(record['amount'] as String? ?? '');
      if (amount == null || amount <= 0) continue;
      yield GallerySpendingEntry(
        record,
        galleryRecordedDate(record),
        amount,
        position,
      );
    }
  }

  final GalleryCurrency? currency;
  final GallerySpendingSelection selection;
  final categories = <String, int>{};
  final daily = <DateTime, int>{};
  int total = 0, datedTotal = 0, rideCount = 0, undatedCount = 0;
  late final DateTime? firstDay, lastDay;

  int? get dailyAverage {
    if (firstDay == null || currency == null) return null;
    final days = lastDay!.difference(firstDay!).inDays + 1;
    // Round the remainder to avoid both double precision loss and adding
    // half a day to a total that may be near the integer limit.
    return datedTotal ~/ days + (datedTotal % days * 2 >= days ? 1 : 0);
  }

  String format(int value) => currency?.format(value) ?? '暂不可用';

  GallerySpendingBucketUnit get bucketUnit {
    if (firstDay == null) return GallerySpendingBucketUnit.day;
    if (selection.period == GallerySpendingPeriod.year) {
      return GallerySpendingBucketUnit.month;
    }
    final span = lastDay!.difference(firstDay!).inDays + 1;
    if (span > 366) return GallerySpendingBucketUnit.year;
    if (span > 31) return GallerySpendingBucketUnit.month;
    return GallerySpendingBucketUnit.day;
  }

  List<GallerySpendingBucket> get buckets {
    if (firstDay == null || currency == null) return [];
    final unit = bucketUnit;
    DateTime key(DateTime date) => switch (unit) {
      GallerySpendingBucketUnit.year => DateTime.utc(date.year),
      GallerySpendingBucketUnit.month => DateTime.utc(date.year, date.month),
      GallerySpendingBucketUnit.day => date,
    };
    final amounts = <DateTime, int>{};
    for (final entry in daily.entries) {
      amounts.update(
        key(entry.key),
        (sum) => sum + entry.value,
        ifAbsent: () => entry.value,
      );
    }
    final result = <GallerySpendingBucket>[];
    var date = key(firstDay!);
    final end = key(lastDay!);
    while (!date.isAfter(end)) {
      result.add((
        date: date,
        label: switch (unit) {
          GallerySpendingBucketUnit.year => '${date.year}年',
          GallerySpendingBucketUnit.month => '${date.year}/${date.month}',
          GallerySpendingBucketUnit.day =>
            selection.period == GallerySpendingPeriod.week
                ? ['周一', '周二', '周三', '周四', '周五', '周六', '周日'][date.weekday - 1]
                : '${date.month}/${date.day}',
        },
        amount: amounts[date] ?? 0,
      ));
      date = switch (unit) {
        GallerySpendingBucketUnit.year => DateTime.utc(date.year + 1),
        GallerySpendingBucketUnit.month => DateTime.utc(
          date.year,
          date.month + 1,
        ),
        GallerySpendingBucketUnit.day => date.add(const Duration(days: 1)),
      };
    }
    return result;
  }
}
