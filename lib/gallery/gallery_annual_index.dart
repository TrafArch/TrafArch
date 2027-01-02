part of 'gallery_app.dart';

/// Use the same witness and occurrence identity for indexed, legacy and
/// freshly projected rides. An ambiguous import is resolved before this step.
Iterable<(String, GalleryRecord, _AnnualObservedRide)> _identifiedAnnualRides(
  String id,
  _AnnualLedgerCapture capture,
) sync* {
  final occurrences = <String, int>{};
  for (final MapEntry(key: row, value: ride) in capture.rides.entries) {
    final ordinal = occurrences.update(
      ride.key,
      (n) => n + 1,
      ifAbsent: () => 0,
    );
    yield (jsonEncode([id, ride.key, ordinal]), row, ride);
  }
}

void _appendAnnualRides(
  String id,
  String name,
  _AnnualLedgerCapture capture,
  List<AnnualFootprintTrip> trips,
  Map<String, GalleryRecord> records,
) {
  for (final (rideId, row, ride) in _identifiedAnnualRides(id, capture)) {
    records[rideId] = Map.unmodifiable(row);
    trips.add(
      AnnualFootprintTrip(
        id: rideId,
        cards: {id: name},
        clock: ride.clock,
        mode: ride.mode,
        endpoints: ride.endpoints,
      ),
    );
  }
}

/// Tickets are held in the same validated revision as the summary. Resolving
/// an arbitrary row, including one reached from a ranking, requires no I/O.
class _StoredAnnualTrip extends AnnualFootprintTrip {
  _StoredAnnualTrip({
    required super.id,
    required super.cards,
    required super.clock,
    required super.mode,
    required super.endpoints,
    required this.tickets,
    required this.index,
  });

  final List<GalleryRecord> tickets;
  final int index;
}

GalleryRecord _annualRecord(
  AnnualFootprintTrip trip,
  Map<String, GalleryRecord> records,
) => trip is _StoredAnnualTrip ? trip.tickets[trip.index] : records[trip.id]!;

class _AnnualPages {
  // A single ride without a known stop can also show the recorded balance
  // in its subtitle, including on the year's earliest ticket.
  static const _balanceFields = [
    ('balanceAfter', 'excludedBalanceAfter'),
    ('sub', 'excludedSub'),
  ];

  static Uint8List write(
    GalleryRecord metadata,
    _AnnualLedgerCapture capture,
    _AnnualLedgerCapture? excluded,
  ) {
    final header = metadata['header'] as GalleryRecord;
    final id = header['id'] as String;
    final tickets = <String, GalleryRecord>{};
    final rides = <AnnualFootprintTrip>[];
    _appendAnnualRides(id, header['name'] as String, capture, rides, tickets);
    // Match the two wallet projections by ride identity before sorting. A
    // mixed card can contain CU rides that do not carry the TU allowance.
    final alternatives = excluded == null
        ? null
        : {
            for (final (rideId, row, _) in _identifiedAnnualRides(id, excluded))
              rideId: row,
          };
    if (alternatives != null &&
        (alternatives.length != tickets.length ||
            !tickets.keys.every(alternatives.containsKey))) {
      throw const FormatException('年度余额对应的行程不一致');
    }
    final report = AnnualFootprints.fromTrips(rides);
    final writer = ArchiveProjectionWriter();
    final summaries = <GalleryRecord>[];
    for (final year in report.years) {
      final summary = report.forYear(year);
      final positions = <int>[];
      final data = summary.toIndex(positions);
      summaries.add({...data, 'links': positions.length});
      _RankPositions.write(writer, year, positions);
      writer.add('rides-$year', summary.tripCount, (i) {
        final trip = summary.trips[i];
        return [
          i,
          trip.id,
          trip.clock.value.millisecondsSinceEpoch,
          trip.clock.precision.name,
          trip.mode.name,
          [
            for (final point in trip.endpoints)
              [
                _ArchiveDisplayCodec._writePlace(point.city),
                _ArchiveDisplayCodec._writePlace(point.line),
                _ArchiveDisplayCodec._writePlace(point.station),
              ],
          ],
        ];
      });
      writer.add('tickets-$year', summary.tripCount, (i) {
        final rideId = summary.trips[i].id;
        final ticket = _ArchiveDisplayCodec._writeRecord(tickets[rideId]!)
          ..remove('events')
          ..remove('rawHex')
          ..remove('infoFields');
        if (alternatives?[rideId] case final other?) {
          for (final (key, alternate) in _balanceFields) {
            if (other[key] != ticket[key]) ticket[alternate] = other[key];
          }
        }
        return ticket;
      });
    }
    return writer.finish({...metadata, 'years': summaries});
  }

  static ({GalleryCard card, List<AnnualFootprintYear> years}) read(
    ArchiveDisplayEntry entry,
    bool overdraft,
  ) {
    final pages = ArchiveProjectionPages.open(entry.body);
    final metadata = pages.metadata;
    _ArchiveDisplayCodec.checkOwner(entry, metadata);
    final card = _ArchiveDisplayCodec.readHeader(
      entry.key.id,
      metadata['header'] as GalleryRecord,
      overdraft,
    );
    final years = <AnnualFootprintYear>[];
    final seen = <int>{};
    for (final data in (metadata['years'] as List).cast<GalleryRecord>()) {
      final year = data['year'] as int;
      final tickets = pages.rows('tickets-$year', (v) => _ticket(v, overdraft));
      final rows = pages.rows(
        'rides-$year',
        (value) => _trip(value, tickets, card),
      );
      final summary = AnnualFootprintYear.fromIndex(
        data,
        rows,
        _RankPositions(pages, year, data['links'] as int),
      );
      if (!seen.add(year) ||
          tickets.length != rows.length ||
          summary.cards.length != 1 ||
          summary.cards[card.id] != card.name) {
        throw const FormatException('年度档案与票据不一致');
      }
      years.add(summary);
    }
    return (card: card, years: years);
  }

  static GalleryRecord _ticket(Object? value, bool overdraft) {
    final row = _ArchiveDisplayCodec._readRecord(value as GalleryRecord);
    for (final (key, alternate) in _balanceFields) {
      if (!row.containsKey(alternate)) continue;
      final excluded = row.remove(alternate);
      if (!overdraft) row[key] = excluded as String?;
    }
    return Map.unmodifiable(row);
  }

  static AnnualFootprintTrip _trip(
    Object? value,
    List<GalleryRecord> tickets,
    GalleryCard card,
  ) {
    final v = value as List;
    return _StoredAnnualTrip(
      tickets: tickets,
      index: v[0] as int,
      id: v[1] as String,
      cards: {card.id: card.name},
      clock: _ArchiveDisplayCodec._readRideClock(v),
      mode: TripModeFilter.values.byName(v[4] as String),
      endpoints: _ArchiveDisplayCodec._readRideEndpoints(v),
    );
  }
}

/// All rankings share one dense list of offsets into that year's timeline.
/// Group small integer references together to limit the directory size.
class _RankPositions extends ListBase<int> {
  static const _width = 128;
  static int _blocks(int length) => (length + _width - 1) ~/ _width;

  static void write(
    ArchiveProjectionWriter writer,
    int year,
    List<int> values,
  ) {
    writer.add(
      'links-$year',
      _blocks(values.length),
      (i) =>
          values.sublist(i * _width, math.min((i + 1) * _width, values.length)),
    );
  }

  _RankPositions(ArchiveProjectionPages pages, int year, this.length)
    : _values = pages.rows('links-$year', (row) => (row as List).cast<int>()) {
    if (length < 0 || _blocks(length) != _values.length) {
      throw const FormatException('年度排名目录不完整');
    }
  }

  final List<List<int>> _values;
  @override
  final int length;

  @override
  int operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return _values[index ~/ _width][index % _width];
  }

  @override
  void operator []=(int index, int value) => throw UnsupportedError('只读排名');
  @override
  set length(int value) => throw UnsupportedError('只读排名');
}
