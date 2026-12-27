import 'trip_filters.dart';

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
  AnnualFootprintRank._(this.place, this.latestDate, Iterable<String> tripIds)
    : tripIds = List.unmodifiable(tripIds);

  final AnnualFootprintPlace place;
  final DateTime latestDate;
  final List<String> tripIds;

  int get count => tripIds.length;
}

class AnnualFootprintEarliest {
  AnnualFootprintEarliest._(this.date, this.tripId, Iterable<String> tripIds)
    : tripIds = List.unmodifiable(tripIds);

  final DateTime date;

  /// Absent if overlapping time precision makes the earliest ride ambiguous.
  final String? tripId;

  /// Every ride on [date], including those without a usable time of day.
  final List<String> tripIds;
}

class AnnualFootprintYear {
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
        _addRank(cityRanks, endpoint.city, row, date);
        _addRank(stationRanks, endpoint.station, row, date);
        _addRank(lineRanks, endpoint.line, row, date);
        if (endpoint.city case final city?) {
          if (endpoint.station case final station?) {
            (stationsByCity[city.id] ??= {}).add(station.id);
          }
        }
      }
    }
    trips = List.unmodifiable(rows);
    cards = Map.unmodifiable(summaries);
    dayCount = days.length;
    modeCounts = Map.unmodifiable(modeTotals);
    monthCounts = List.unmodifiable(months);
    cities = _rankings(cityRanks);
    stations = _rankings(stationRanks);
    lines = _rankings(lineRanks);
    stationCountsByCity = Map.unmodifiable({
      for (final city in cityRanks.keys)
        city: stationsByCity[city]?.length ?? 0,
    });
    earliest = _earliest(rows);
  }

  final int year;

  /// Deterministic newest-day-first order for lists, not evidence that riders
  /// with insufficient clock precision can be ordered within one day.
  late final List<AnnualFootprintTrip> trips;
  late final Map<String, String> cards;
  late final int dayCount;
  late final Map<TripModeFilter, int> modeCounts;
  late final List<int> monthCounts;
  late final List<AnnualFootprintRank> cities;
  late final List<AnnualFootprintRank> stations;
  late final List<AnnualFootprintRank> lines;
  late final Map<String, int> stationCountsByCity;
  late final AnnualFootprintEarliest? earliest;

  int get tripCount => trips.length;
}

class AnnualFootprints {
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
  _RankBuilder(this.place, this.date);

  final AnnualFootprintPlace place;
  final DateTime date;
  final ids = <String>{};
}

void _addRank(
  Map<String, _RankBuilder> table,
  AnnualFootprintPlace? place,
  AnnualFootprintTrip trip,
  DateTime date,
) {
  if (place == null) return;
  table.putIfAbsent(place.id, () => _RankBuilder(place, date)).ids.add(trip.id);
}

List<AnnualFootprintRank> _rankings(Map<String, _RankBuilder> table) {
  final ranks =
      [
        for (final rank in table.values)
          AnnualFootprintRank._(rank.place, rank.date, rank.ids),
      ]..sort((a, b) {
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
  final sameDay = trips.reversed.takeWhile((trip) => trip.clock.date == date);
  final second = sameDay.skip(1).firstOrNull;
  // The range is [clock.value, clock._next). If the earliest two ranges
  // overlap, a precise-looking clock alone does not establish true ordering.
  final ordered =
      second == null || !first.clock._next.isAfter(second.clock.value);
  return AnnualFootprintEarliest._(
    date,
    ordered ? first.id : null,
    sameDay.map((trip) => trip.id),
  );
}
