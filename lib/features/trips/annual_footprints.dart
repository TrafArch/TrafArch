import 'dart:collection';

import 'trip_filters.dart';

part 'annual_footprint_index.dart';

enum AnnualFootprintTimePrecision { day, minute, second }

/// A date or time in the record's own civil clock, not a UTC instant.
///
/// UTC is only a container for the copied calendar fields, so aggregating or
/// displaying them cannot swap dates when the phone's time zone changes.
class AnnualFootprintClock {
  AnnualFootprintClock(
    DateTime value, {
    this.precision = AnnualFootprintTimePrecision.day,
  }) : value = DateTime.utc(
         value.year,
         value.month,
         value.day,
         precision == AnnualFootprintTimePrecision.day ? 0 : value.hour,
         precision == AnnualFootprintTimePrecision.day ? 0 : value.minute,
         precision == AnnualFootprintTimePrecision.second ? value.second : 0,
       );

  final DateTime value;
  final AnnualFootprintTimePrecision precision;

  DateTime get date => DateTime.utc(value.year, value.month, value.day);

  DateTime get _next => value.add(switch (precision) {
    AnnualFootprintTimePrecision.day => const Duration(days: 1),
    AnnualFootprintTimePrecision.minute => const Duration(minutes: 1),
    AnnualFootprintTimePrecision.second => const Duration(seconds: 1),
  });
}

/// A verified place with an opaque identity, qualified by system and city as
/// needed. Display text is not part of its identity.
class AnnualFootprintPlace {
  const AnnualFootprintPlace({
    required this.id,
    required this.label,
    this.subtitle,
  });

  final String id;
  final String label;
  final String? subtitle;
}

final _cityPlaceholder = RegExp(r'^(?:地区\s+[A-Za-z0-9]+|[A-Za-z0-9:_-]+)$');

bool annualCityPlaceholder(String label) {
  final text = label.trim();
  return text.isEmpty || _cityPlaceholder.hasMatch(text);
}

class AnnualFootprintEndpoint {
  const AnnualFootprintEndpoint({this.city, this.station, this.line});

  final AnnualFootprintPlace? city;
  final AnnualFootprintPlace? station;
  final AnnualFootprintPlace? line;
}

/// One eligible, already reconciled ride. [clock] is the recorded arrival of
/// a completed ride, or the effective date/time of a confirmed single ride.
class AnnualFootprintTrip {
  AnnualFootprintTrip({
    required this.id,
    required Map<String, String> cards,
    required this.clock,
    required this.mode,
    List<AnnualFootprintEndpoint> endpoints = const [],
  }) : cards = Map.unmodifiable(cards),
       endpoints = List.unmodifiable(endpoints);

  final String id;
  final Map<String, String> cards;
  final AnnualFootprintClock clock;
  final TripModeFilter mode;
  final List<AnnualFootprintEndpoint> endpoints;
}

class AnnualFootprintRank {
  AnnualFootprintRank._(
    this.place,
    this._latest,
    this._labelId,
    this.trips, {
    DateTime? labelTime,
  }) : _labelTime = labelTime ?? _latest;

  final AnnualFootprintPlace place;
  final DateTime _latest;
  // A subsequent visit can have the same code but no verified name.
  final DateTime _labelTime;
  final String _labelId;
  DateTime get latestDate =>
      DateTime.utc(_latest.year, _latest.month, _latest.day);
  final List<AnnualFootprintTrip> trips;
  late final List<String> tripIds = _ReadOnlyRows(
    trips.length,
    (i) => trips[i].id,
  );

  int get count => trips.length;
}

class AnnualFootprintEarliest {
  AnnualFootprintEarliest._(
    this._clock,
    this.tripId,
    this.tripIds,
    this._resolve,
  );

  final AnnualFootprintClock _clock;
  DateTime get date => _clock.date;
  final AnnualFootprintTrip Function() _resolve;
  AnnualFootprintTrip? get trip => tripId == null ? null : _resolve();

  /// Absent if overlapping time precision makes the earliest ride ambiguous.
  final String? tripId;

  /// Every ride on [date], including those without a usable time of day.
  final List<String> tripIds;
}

class AnnualFootprintYear {
  AnnualFootprintYear._indexed(this.year);

  AnnualFootprintYear._(this.year, List<AnnualFootprintTrip> rows) {
    final modeTotals = <TripModeFilter, int>{};
    final months = List.filled(12, 0);
    final days = <DateTime>{};
    final summaries = <String, String>{};
    final cityRanks = <String, _RankBuilder>{};
    final stationRanks = <String, _RankBuilder>{};
    final lineRanks = <String, _RankBuilder>{};
    final stationsByCity = <String, Set<String>>{};
    rows.sort(_latestFirst);
    for (final row in rows) {
      final date = row.clock.date;
      days.add(date);
      months[date.month - 1]++;
      modeTotals.update(row.mode, (count) => count + 1, ifAbsent: () => 1);
      for (final card in row.cards.entries) {
        summaries.putIfAbsent(card.key, () => card.value);
      }
      for (final endpoint in row.endpoints) {
        _addRank(cityRanks, endpoint.city, row, city: true);
        _addRank(stationRanks, endpoint.station, row);
        _addRank(lineRanks, endpoint.line, row);
        if (endpoint.city case final city?) {
          if (endpoint.station case final station?) {
            (stationsByCity[city.id] ??= {}).add(station.id);
          }
        }
      }
    }
    trips = List.unmodifiable(rows);
    cards = Map.unmodifiable(summaries);
    _days = days;
    modeCounts = Map.unmodifiable(modeTotals);
    monthCounts = List.unmodifiable(months);
    cities = _rankings(cityRanks);
    stations = _rankings(stationRanks);
    lines = _rankings(lineRanks);
    _stationsByCity = stationsByCity;
    earliest = _earliest(rows);
  }

  final int year;

  /// Deterministic newest-day-first order for lists, not evidence that riders
  /// with insufficient clock precision can be ordered within one day.
  late final List<AnnualFootprintTrip> trips;
  late final Map<String, String> cards;
  late final Set<DateTime> _days;
  int get dayCount => _days.length;
  late final Map<TripModeFilter, int> modeCounts;
  late final List<int> monthCounts;
  late final List<AnnualFootprintRank> cities;
  late final List<AnnualFootprintRank> stations;
  late final List<AnnualFootprintRank> lines;
  late final Map<String, Set<String>> _stationsByCity;
  late final Map<String, int> stationCountsByCity = Map.unmodifiable({
    for (final city in cities)
      city.place.id: _stationsByCity[city.place.id]?.length ?? 0,
  });
  late final AnnualFootprintEarliest? earliest;
  List<AnnualFootprintYear>? _parts;

  int get tripCount => trips.length;

  /// Rows are newest first. The month and first day are contiguous slices.
  List<AnnualFootprintTrip> inMonth(int month) {
    if (month < 1 || month > 12) return const [];
    if (_parts case final parts?) {
      return _orderedTrips([
        for (final part in parts)
          if (part.monthCounts[month - 1] > 0) part.inMonth(month),
      ]);
    }
    final start = monthCounts.skip(month).fold<int>(0, (a, b) => a + b);
    return _ReadOnlyRows(monthCounts[month - 1], (i) => trips[start + i]);
  }

  List<AnnualFootprintTrip> get earliestTrips {
    if (_parts case final parts?) {
      return _orderedTrips([
        for (final part in parts)
          if (part.earliest?.date == earliest?.date) part.earliestTrips,
      ]);
    }
    final count = earliest?.tripIds.length ?? 0;
    return _ReadOnlyRows(count, (i) => trips[tripCount - count + i]);
  }

  Map<String, dynamic> toIndex(List<int> positions) =>
      _writeYear(this, positions);

  factory AnnualFootprintYear.fromIndex(
    Map<String, dynamic> data,
    List<AnnualFootprintTrip> trips,
    List<int> positions,
  ) => _readYear(data, trips, positions);
}

class AnnualFootprints {
  /// Inputs have already passed archive ownership and companion matching.
  /// Only distinct card identities may be combined for the same year.
  factory AnnualFootprints.combine(
    Iterable<AnnualFootprintYear> years, {
    Iterable<String> readableCardIds = const [],
    Iterable<String> unreadableCardIds = const [],
  }) {
    final grouped = <int, List<AnnualFootprintYear>>{};
    final owners = <(int, String)>{};
    final readable = {...readableCardIds};
    for (final year in years) {
      if (year.tripCount == 0) continue;
      for (final id in year.cards.keys) {
        if (!owners.add((year.year, id))) {
          throw const FormatException('同一年度的档案重复');
        }
        readable.add(id);
      }
      (grouped[year.year] ??= []).add(year);
    }
    return AnnualFootprints._(
      Map.unmodifiable({
        for (final entry in grouped.entries)
          entry.key: entry.value.length == 1
              ? entry.value.single
              : _joinYears(entry.value),
      }),
      Set.unmodifiable(readable),
      Set.unmodifiable(unreadableCardIds),
    );
  }

  factory AnnualFootprints.fromTrips(
    Iterable<AnnualFootprintTrip> trips, {
    Iterable<String> readableCardIds = const [],
    Iterable<String> unreadableCardIds = const [],
  }) {
    final split = <int, List<AnnualFootprintTrip>>{};
    final seen = <String>{};
    final readable = {...readableCardIds};
    for (final trip in trips) {
      if (!seen.add(trip.id)) {
        throw ArgumentError.value(trip.id, 'trips', 'Duplicate ride identity');
      }
      readable.addAll(trip.cards.keys);
      (split[trip.clock.value.year] ??= []).add(trip);
    }
    return AnnualFootprints._(
      Map.unmodifiable({
        for (final entry in split.entries)
          entry.key: AnnualFootprintYear._(entry.key, entry.value),
      }),
      Set.unmodifiable(readable),
      Set.unmodifiable(unreadableCardIds),
    );
  }

  AnnualFootprints._(
    this._summaries,
    this.readableCardIds,
    this.unreadableCardIds,
  ) : years = List.unmodifiable(
        _summaries.keys.toList()..sort((a, b) => b.compareTo(a)),
      );

  final Map<int, AnnualFootprintYear> _summaries;
  final Set<String> readableCardIds;

  /// May overlap [readableCardIds] if only part of a card could be read.
  final Set<String> unreadableCardIds;
  final List<int> years;

  int defaultYear(int currentYear) {
    if (_summaries.containsKey(currentYear)) return currentYear;
    return years.firstWhere(
      (year) => year < currentYear,
      orElse: () => currentYear,
    );
  }

  AnnualFootprintYear forYear(int year) =>
      _summaries[year] ?? AnnualFootprintYear._(year, []);
}

int _latestFirst(AnnualFootprintTrip a, AnnualFootprintTrip b) {
  final byTime = b.clock.value.compareTo(a.clock.value);
  return byTime != 0 ? byTime : a.id.compareTo(b.id);
}

class _RankBuilder {
  _RankBuilder(this.place, this.labelSource);

  AnnualFootprintPlace place;
  AnnualFootprintTrip labelSource;
  final visits = <String, AnnualFootprintTrip>{};
}

void _addRank(
  Map<String, _RankBuilder> table,
  AnnualFootprintPlace? place,
  AnnualFootprintTrip trip, {
  bool city = false,
}) {
  if (place == null) return;
  final rank = table[place.id] ??= _RankBuilder(place, trip);
  // Rides are newest first. Replace only a placeholder, including when
  // the opposite end of this same ride has the verified name.
  if (city &&
      rank.place.label != place.label &&
      annualCityPlaceholder(rank.place.label) &&
      !annualCityPlaceholder(place.label)) {
    rank.place = place;
    rank.labelSource = trip;
  }
  rank.visits[trip.id] = trip;
}

List<AnnualFootprintRank> _rankings(Map<String, _RankBuilder> table) {
  return _sortedRanks([
    for (final rank in table.values)
      AnnualFootprintRank._(
        rank.place,
        rank.visits.values.first.clock.value,
        rank.labelSource.id,
        List.unmodifiable(rank.visits.values),
        labelTime: rank.labelSource.clock.value,
      ),
  ]);
}

List<AnnualFootprintRank> _sortedRanks(List<AnnualFootprintRank> ranks) {
  ranks.sort((a, b) {
    final byCount = b.count.compareTo(a.count);
    if (byCount != 0) return byCount;
    final byLabel = a.place.label.compareTo(b.place.label);
    return byLabel != 0 ? byLabel : a.place.id.compareTo(b.place.id);
  });
  return List.unmodifiable(ranks);
}

AnnualFootprintEarliest? _earliest(List<AnnualFootprintTrip> trips) {
  if (trips.isEmpty) return null;
  final first = trips.last;
  final date = first.clock.date;
  final length = trips.reversed
      .takeWhile((trip) => trip.clock.date == date)
      .length;
  final second = length > 1 ? trips[trips.length - 2] : null;
  // The range is [clock.value, clock._next). If the earliest two ranges
  // overlap, a precise-looking clock alone does not establish true ordering.
  final ordered =
      second == null || !first.clock._next.isAfter(second.clock.value);
  return AnnualFootprintEarliest._(
    first.clock,
    ordered ? first.id : null,
    _ReadOnlyRows(length, (i) => trips[trips.length - 1 - i].id),
    () => first,
  );
}
