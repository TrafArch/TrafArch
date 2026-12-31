part of 'annual_footprints.dart';

/// The input of a saved year is already ordered and deduplicated. Store
/// original positions, not copies of an entire ride for each ranking.
Map<String, dynamic> _writeYear(AnnualFootprintYear year, List<int> refs) {
  final positions = {for (final (i, trip) in year.trips.indexed) trip.id: i};
  List<Object> section(List<AnnualFootprintRank> values) {
    final data = <Object>[];
    for (final rank in values) {
      data.add([
        rank.place.id,
        rank.place.label,
        rank.place.subtitle,
        rank._latest.millisecondsSinceEpoch,
        rank._labelId,
        refs.length,
        rank.count,
        if (rank._labelTime != rank._latest)
          rank._labelTime.millisecondsSinceEpoch,
      ]);
      for (final trip in rank.trips) {
        refs.add(positions[trip.id]!);
      }
    }
    return data;
  }

  final first = year.earliest!;
  return {
    'year': year.year,
    'count': year.tripCount,
    'cards': year.cards,
    'months': year.monthCounts,
    'modes': {
      for (final item in year.modeCounts.entries) item.key.name: item.value,
    },
    'days': [for (final day in year._days) day.millisecondsSinceEpoch],
    'cities': section(year.cities),
    'stations': section(year.stations),
    'lines': section(year.lines),
    'byCity': {
      for (final e in year._stationsByCity.entries) e.key: e.value.toList(),
    },
    'firstDay': first.tripIds.length,
    'firstAt': first._clock.value.millisecondsSinceEpoch,
    'precision': first._clock.precision.name,
    'firstTrip': first.tripId,
  };
}

AnnualFootprintYear _readYear(
  Map<String, dynamic> data,
  List<AnnualFootprintTrip> rows,
  List<int> refs,
) {
  final year = data['year'] as int;
  final months = List<int>.unmodifiable(data['months'] as List);
  final firstDay = data['firstDay'] as int;
  if (year < 1 ||
      year > 9999 ||
      rows.isEmpty ||
      rows.length != data['count'] ||
      months.length != 12 ||
      months.any((n) => n < 0) ||
      months.reduce((a, b) => a + b) != rows.length ||
      firstDay < 1 ||
      firstDay > rows.length) {
    throw const FormatException('年度行程总数或时间范围不一致');
  }
  final trips = UnmodifiableListView(rows);
  final days = <DateTime>{
    for (final epoch in (data['days'] as List).cast<int>())
      DateTime.fromMillisecondsSinceEpoch(epoch, isUtc: true),
  };
  if (days.isEmpty ||
      days.length > 366 ||
      days.any((day) => day.year != year)) {
    throw const FormatException('年度出行日期不一致');
  }
  var offset = 0;
  List<AnnualFootprintRank> ranks(String key) {
    final result = <AnnualFootprintRank>[];
    for (final row in (data[key] as List).cast<List>()) {
      final start = row[5] as int;
      final length = row[6] as int;
      if (start != offset ||
          length < 1 ||
          length > trips.length ||
          length > refs.length - start) {
        throw const FormatException('年度排名指向无效行程');
      }
      offset += length;
      result.add(
        AnnualFootprintRank._(
          AnnualFootprintPlace(
            id: row[0] as String,
            label: row[1] as String,
            subtitle: row[2] as String?,
          ),
          DateTime.fromMillisecondsSinceEpoch(row[3] as int, isUtc: true),
          row[4] as String,
          _ReadOnlyRows(length, (i) => trips[refs[start + i]]),
          labelTime: row.length > 7
              ? DateTime.fromMillisecondsSinceEpoch(row[7] as int, isUtc: true)
              : null,
        ),
      );
    }
    return List.unmodifiable(result);
  }

  final clock = AnnualFootprintClock(
    DateTime.fromMillisecondsSinceEpoch(data['firstAt'] as int, isUtc: true),
    precision: AnnualFootprintTimePrecision.values.byName(
      data['precision'] as String,
    ),
  );
  final result = AnnualFootprintYear._indexed(year)
    ..trips = trips
    ..cards = Map<String, String>.unmodifiable(data['cards'] as Map)
    .._days = days
    ..monthCounts = months
    ..modeCounts = Map.unmodifiable({
      for (final e in (data['modes'] as Map).entries)
        TripModeFilter.values.byName(e.key as String): e.value as int,
    })
    ..cities = ranks('cities')
    ..stations = ranks('stations')
    ..lines = ranks('lines')
    .._stationsByCity = {
      for (final e in (data['byCity'] as Map).entries)
        e.key as String: Set<String>.from(e.value as List),
    }
    ..earliest = AnnualFootprintEarliest._(
      clock,
      data['firstTrip'] as String?,
      _ReadOnlyRows(firstDay, (i) => trips[trips.length - 1 - i].id),
      () => trips.last,
    );
  if (offset != refs.length ||
      result.cards.isEmpty ||
      result.modeCounts.values.fold<int>(0, (a, b) => a + b) != trips.length ||
      !days.contains(clock.date) ||
      days.any((day) => day.isBefore(clock.date))) {
    throw const FormatException('年度索引不完整');
  }
  return result;
}

/// Merge only distinct days and place summaries on open. Membership and the
/// full timeline use the same ordering as a direct projection.
AnnualFootprintYear _joinYears(List<AnnualFootprintYear> parts) {
  final days = <DateTime>{};
  final stations = <String, Set<String>>{};
  final modes = <TripModeFilter, int>{};
  final months = List.filled(12, 0);
  for (final p in parts) {
    days.addAll(p._days);
    for (final e in p._stationsByCity.entries) {
      (stations[e.key] ??= {}).addAll(e.value);
    }
    for (final e in p.modeCounts.entries) {
      modes[e.key] = (modes[e.key] ?? 0) + e.value;
    }
    for (var i = 0; i < 12; i++) {
      months[i] += p.monthCounts[i];
    }
  }
  List<AnnualFootprintRank> mergeRanks(
    List<AnnualFootprintRank> Function(AnnualFootprintYear) get, {
    bool city = false,
  }) {
    final grouped = <String, List<AnnualFootprintRank>>{};
    for (final p in parts) {
      for (final rank in get(p)) {
        (grouped[rank.place.id] ??= []).add(rank);
      }
    }
    final result = <AnnualFootprintRank>[];
    for (final same in grouped.values) {
      if (same.length == 1) {
        result.add(same.single);
        continue;
      }
      final latest = same
          .map((r) => r._latest)
          .reduce((a, b) => a.isAfter(b) ? a : b);
      final named = same.reduce((a, b) {
        if (city) {
          final absent = annualCityPlaceholder(a.place.label);
          if (absent != annualCityPlaceholder(b.place.label)) {
            return absent ? b : a;
          }
        }
        final time = a._labelTime.compareTo(b._labelTime);
        return time > 0 || time == 0 && a._labelId.compareTo(b._labelId) < 0
            ? a
            : b;
      });
      result.add(
        AnnualFootprintRank._(
          named.place,
          latest,
          named._labelId,
          _orderedTrips([for (final r in same) r.trips]),
          labelTime: named._labelTime,
        ),
      );
    }
    return _sortedRanks(result);
  }

  final trips = _orderedTrips([for (final part in parts) part.trips]);
  // Compare the earliest time intervals from the summaries. A local tie
  // stays ambiguous, as does overlap with the first trip of any other card.
  final starts = [for (final part in parts) part.earliest!];
  final first = starts.reduce(
    (a, b) => a._clock.value.isBefore(b._clock.value) ? a : b,
  );
  final unique =
      first.tripId != null &&
      starts.every(
        (other) =>
            identical(other, first) ||
            !first._clock._next.isAfter(other._clock.value),
      );
  final sameDayCount = starts.fold<int>(
    0,
    (n, p) => n + (p.date == first.date ? p.tripIds.length : 0),
  );
  return AnnualFootprintYear._indexed(parts.first.year)
    .._parts = parts
    ..trips = trips
    ..cards = Map.unmodifiable({for (final p in parts) ...p.cards})
    .._days = days
    ..modeCounts = Map.unmodifiable(modes)
    ..monthCounts = List.unmodifiable(months)
    ..cities = mergeRanks((p) => p.cities, city: true)
    ..stations = mergeRanks((p) => p.stations)
    ..lines = mergeRanks((p) => p.lines)
    .._stationsByCity = stations
    ..earliest = AnnualFootprintEarliest._(
      first._clock,
      unique ? first.tripId : null,
      _ReadOnlyRows(sameDayCount, (i) => trips[trips.length - 1 - i].id),
      first._resolve,
    );
}

class _ReadOnlyRows<T> extends ListBase<T> {
  _ReadOnlyRows(this.length, this._value);
  @override
  final int length;
  final T Function(int index) _value;
  @override
  T operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return _value(index);
  }

  @override
  set length(int value) => throw UnsupportedError('只读行程');
  @override
  void operator []=(int index, T value) => throw UnsupportedError('只读行程');
}

/// A bidirectional merge is important: the main page needs the earliest
/// observation, while lists open at the newest end. Neither scans the middle.
List<AnnualFootprintTrip> _orderedTrips(List<List<AnnualFootprintTrip>> lists) {
  if (lists.isEmpty) return const [];
  if (lists.length == 1) return lists.single;
  final length = lists.fold<int>(0, (n, l) => n + l.length);
  final head = _MergeCursor(lists, false);
  final tail = _MergeCursor(lists, true);
  return _ReadOnlyRows(
    length,
    (i) => i < length ~/ 2 ? head.at(i) : tail.at(length - 1 - i),
  );
}

class _MergeCursor {
  _MergeCursor(this.lists, this.reverse);
  final List<List<AnnualFootprintTrip>> lists;
  final bool reverse;
  final _seen = <AnnualFootprintTrip>[];
  late final _queue = _start();

  SplayTreeMap<AnnualFootprintTrip, (List<AnnualFootprintTrip>, int)> _start() {
    final queue =
        SplayTreeMap<AnnualFootprintTrip, (List<AnnualFootprintTrip>, int)>(
          (a, b) => reverse ? _latestFirst(b, a) : _latestFirst(a, b),
        );
    for (final list in lists) {
      final i = reverse ? list.length - 1 : 0;
      queue[list[i]] = (list, i);
    }
    return queue;
  }

  AnnualFootprintTrip at(int index) {
    while (_seen.length <= index) {
      final next = _queue.firstKey()!;
      final (list, position) = _queue.remove(next)!;
      _seen.add(next);
      final i = position + (reverse ? -1 : 1);
      if (i >= 0 && i < list.length) _queue[list[i]] = (list, i);
    }
    return _seen[index];
  }
}
