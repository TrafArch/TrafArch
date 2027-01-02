part of 'gallery_app.dart';

class _AnnualArchiveProjection {
  const _AnnualArchiveProjection({
    required this.report,
    required this.recordsById,
    required this.cardsById,
    required this.savedCardCount,
    required this.unresolvedCardIds,
  });

  final AnnualFootprints report;
  final Map<String, GalleryRecord> recordsById;
  final Map<String, GalleryCard> cardsById;
  final int savedCardCount;
  final Set<String> unresolvedCardIds;
}

Future<_AnnualArchiveProjection> _projectAnnualArchives(
  ArchiveReportInput input,
  CardRepository repository,
  Future<void> Function(ArchiveDisplayKey) discard,
  bool overdraft,
) async {
  try {
    return await compute(_annualArchiveProjection, (
      input,
      overdraft,
    ), debugLabel: 'TrafArch annual archives');
  } on _InvalidAnnualIndex catch (error) {
    try {
      for (final key in error.keys) {
        await discard(key);
      }
      // Reacquire a coherent snapshot. A damaged card should not require
      // reading the full capture history of every other card in the wallet.
      return await compute(_annualArchiveProjection, (
        await repository.reportInput(),
        overdraft,
      ), debugLabel: 'TrafArch annual index recovery');
    } on Object {
      // A damaged derived index is not evidence of a damaged archive.
    }
  } on FormatException {
    // A broken envelope still needs the checked legacy scalar and diagnostics.
  }
  return compute(_annualArchiveProjection, (
    await repository.reportInput(full: true),
    overdraft,
  ), debugLabel: 'TrafArch annual archive recovery');
}

class _InvalidAnnualIndex implements Exception {
  const _InvalidAnnualIndex(this.keys);
  final List<ArchiveDisplayKey> keys;
}

Future<_AnnualArchiveProjection> _annualArchiveProjection(
  (ArchiveReportInput, bool) request,
) async {
  final (input, overdraft) = request;
  final rows = input.decodeRows();
  final captures = _PreparedCaptures();
  if (rows.isNotEmpty) await captures.prepare(rows, overdraft);
  final slots = captures.slots;
  final histories = <String, ArchiveHistoryResult>{};
  final unreadable = <String>{};
  final readable = <String>{};
  final unresolved = <String>{};
  final cards = <String, GalleryCard>{};
  final byFingerprint = <String, Set<String>>{};
  final importIds = <String>{};
  for (final row in rows) {
    final card = row.card;
    if (card == null) continue;
    final id = card.id;
    if (row.documentReadIssue != null) {
      unreadable.add(id);
      // The repository deliberately supplies no untrusted document batches
      // here. Its separately indexed legacy scalar can still be decoded.
      if (card.sessionDataJson == null && row.batches.isEmpty) continue;
    }
    try {
      final history = ArchiveHistory.project(row, batchRecords: slots);
      cards[id] = _LiveArchiveCard.header(overdraft, card, history, null);
      if (history.cardExtensions['tuReaderDatabase'] is Map &&
          (card.identificationSource == 'tu_reader' ||
              card.cardType == CardTypes.importedTuReader) &&
          history.batches.every((batch) => batch.decoded.snapshot == null)) {
        importIds.add(id);
        for (final key in tuReaderCardFingerprints(history.cardExtensions)) {
          (byFingerprint[key] ??= {}).add(id);
        }
      }
      histories[id] = history;
      if (history.batches.any((batch) => batch.decoded.snapshot == null) ||
          history.batches.any(
            (batch) => batch.decoded.status == SnapshotDecodeStatus.partial,
          ) ||
          (history.latestCapture != null &&
              history.latestCapture!.snapshot == null)) {
        unreadable.add(id);
      }
      if (!unreadable.contains(id) ||
          history.importedRecords.isNotEmpty ||
          history.batches.any((batch) => batch.decoded.snapshot != null)) {
        readable.add(id);
      }
    } on Object {
      unreadable.add(id);
    }
  }

  final nativeChoices = <String, Set<String>>{};
  final importChoices = <String, Set<String>>{};
  for (final entry in histories.entries) {
    if (importIds.contains(entry.key)) continue;
    final history = entry.value;
    final keys = {
      history.card!.cardFingerprint,
      ...tuReaderCuCaptureFingerprints(
        _snapshotApplications(history.latestCapture),
      ),
    };
    final matches = {for (final key in keys) ...?byFingerprint[key]};
    for (final id in matches) {
      (importChoices[id] ??= {}).add(entry.key);
    }
    nativeChoices[entry.key] = matches;
  }

  final trips = <AnnualFootprintTrip>[];
  final records = <String, GalleryRecord>{};
  final prepared = <AnnualFootprintYear>[];
  final damaged = <ArchiveDisplayKey>[];
  var indexedCount = 0;
  for (final entry in input.indexed) {
    try {
      final id = entry.key.id;
      if (ArchiveProjectionPages.matches(entry.body)) {
        final view = _AnnualPages.read(entry, overdraft);
        cards[id] = view.card;
        prepared.addAll(view.years);
      } else {
        final view = _ArchiveDisplayCodec.annual(entry);
        cards[id] = view.card;
        _appendAnnualRides(id, view.card.name, view.capture, trips, records);
      }
      readable.add(id);
      indexedCount++;
    } on Object {
      damaged.add(entry.key);
    }
  }
  if (damaged.isNotEmpty) throw _InvalidAnnualIndex(damaged);
  final competingImports = {
    for (final ids in byFingerprint.values)
      if (ids.length > 1) ...ids,
  };
  for (final entry in histories.entries) {
    final id = entry.key;
    final history = entry.value;
    if (competingImports.contains(id)) {
      unresolved.add(id);
      continue;
    }
    if (importChoices[id] case final owners?) {
      // An import that could belong to more than one physical archive must
      // not be counted separately or attached to every possible owner.
      if (owners.singleOrNull case final owner?
          when nativeChoices[owner]?.singleOrNull == id &&
              histories[owner]?.cardExtensions['tuReaderDatabase'] is! Map) {
        continue;
      }
      unresolved.add(id);
      continue;
    }
    final companion = nativeChoices[id]?.singleOrNull;
    final linked =
        companion != null &&
            !competingImports.contains(companion) &&
            importChoices[companion]?.singleOrNull == id &&
            history.cardExtensions['tuReaderDatabase'] is! Map
        ? companion
        : null;
    final capture = _AnnualLedgerCapture();
    try {
      _galleryRecords(
        linked == null
            ? history
            : _includeTuReaderHistory(history, histories[linked]!),
        overdraft,
        annual: capture,
        batchRecords: slots,
        prepared: captures.bySlots,
      );
    } on Object {
      unreadable.add(id);
      readable.remove(id);
      if (linked != null) unreadable.add(linked);
      if (linked != null) readable.remove(linked);
      continue;
    }
    if (capture.partial) unreadable.add(id);
    if (capture.unresolvedImport) unresolved.add(linked ?? id);
    _appendAnnualRides(id, cards[id]!.name, capture, trips, records);
  }

  final remaining = AnnualFootprints.fromTrips(trips);
  final report = AnnualFootprints.combine(
    [...prepared, for (final year in remaining.years) remaining.forYear(year)],
    readableCardIds: readable,
    unreadableCardIds: unreadable,
  );
  // Prime the most recent milestone while still on the report worker.
  // Ambiguous dates need no individual ticket.
  if (report.years.firstOrNull case final latest?) {
    final first = report.forYear(latest).earliest?.trip;
    if (first != null) _annualRecord(first, records);
  }
  return _AnnualArchiveProjection(
    report: report,
    recordsById: Map.unmodifiable(records),
    cardsById: Map.unmodifiable(cards),
    savedCardCount: indexedCount + rows.where((row) => row.card != null).length,
    unresolvedCardIds: Set.unmodifiable(unresolved),
  );
}

String? _annualText(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

String? _annualCode(Object? value) {
  final code = switch (value) {
    final int number when number > 0 => number.toString(),
    final String text => text.trim().toUpperCase(),
    _ => null,
  };
  if (code == null ||
      !RegExp(r'^[A-Z0-9]+$').hasMatch(code) ||
      RegExp(r'^0+$|^F+$').hasMatch(code)) {
    return null;
  }
  return code;
}

DateTime? _annualIsoDay(String? text) {
  if (text == null || !RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(text)) return null;
  final day = DateTime.tryParse('${text}T00:00:00Z');
  return day?.toIso8601String().substring(0, 10) == text ? day : null;
}

AnnualFootprintEndpoint _annualEndpoint(
  String system,
  String? city,
  Object? cityLabel, {
  required TripModeFilter mode,
  Object? operator,
  Object? line,
  Object? lineLabel,
  Object? station,
  Object? stationLabel,
  Object? stableStation,
}) {
  if (city == null) return const AnnualFootprintEndpoint();
  final cityName = _annualText(cityLabel) ?? '地区 $city';
  final lineName = _annualText(lineLabel);
  final stationName = _annualText(stationLabel);
  final namespace = [system, city, mode.name, _annualCode(operator)];
  final lineCode = _annualCode(line);
  final stationCode = _annualCode(station);
  final stationKey = _annualText(stableStation);
  return AnnualFootprintEndpoint(
    city: AnnualFootprintPlace(id: '$system:$city', label: cityName),
    line: lineCode == null || lineName == null
        ? null
        : AnnualFootprintPlace(
            id: jsonEncode([...namespace, lineCode]),
            label: lineName,
            subtitle: cityName,
          ),
    station:
        stationName == null ||
            (stationKey == null && (lineCode == null || stationCode == null))
        ? null
        : AnnualFootprintPlace(
            id: jsonEncode([
              ...namespace,
              if (stationKey != null)
                stationKey
              else ...[
                lineCode,
                stationCode,
              ],
            ]),
            label: stationName,
            subtitle: [cityName, ?lineName].join(' · '),
          ),
  );
}

AnnualFootprintEndpoint _annualTuEndpoint(
  JourneyPresentation<TripCardPresentation<ArchiveRecordKind>> journey,
  JourneyEventRole role,
  JourneyEndpoint? endpoint,
  Map<TripCardPresentation<ArchiveRecordKind>, ArchiveJourneyObservation>
  observations,
) {
  if (endpoint == null) return const AnnualFootprintEndpoint();
  final witnesses = journey.events.where(
    (event) => event.role == role && event.endpoint.time == endpoint.time,
  );
  final preferred = witnesses
      .where((event) => identical(event.endpoint, endpoint))
      .firstOrNull;
  final city =
      _annualCode(endpoint.locationCityCode) ??
      _annualCode(preferred?.displayCityCode) ??
      {for (final event in witnesses) ?_annualCode(event.displayCityCode)}
          .singleOrNull;
  final cityLabel =
      _annualText(endpoint.locationCityLabel) ??
      _annualText(preferred?.displayCityLabel) ??
      {
        for (final event in witnesses)
          if (_annualCode(event.displayCityCode) == city)
            ?_annualText(event.displayCityLabel),
      }.singleOrNull;
  final fallback = _annualEndpoint('tu', city, cityLabel, mode: journey.mode);
  if (city == null) return fallback;

  // Read codes from the endpoint's own archived witness. A code-looking
  // placeholder from the ticket is never a resolved name or station identity.
  final locations = <AnnualFootprintEndpoint>[];
  for (final event in witnesses) {
    final observation = observations[event.payload];
    if (observation == null || _annualCode(event.displayCityCode) != city) {
      continue;
    }
    final fields = observation.record.fields;
    final side = observation.side;
    final record = observation.record;
    var lineLabel = record.capturedDisplay('line', side: side);
    var stationLabel = record.capturedDisplay('station', side: side);
    Object? line;
    Object? station;
    Object? operator;
    switch (record.kind) {
      case ArchiveRecordKind.transaction:
        final location = fields['location'];
        if (location is Map && _annualCode(location['cityCode']) == city) {
          line = location['lineCode'];
          station = location['stationCode'];
          operator = location['operatorCode'];
          if (fields['stationConfidence'] == 'exact') {
            lineLabel ??= _annualText(fields['lineLabel']);
            stationLabel ??= _annualText(fields['stationLabel']);
          }
        }
        final cycle = fields['matchedProcess'];
        if (line == null && cycle is Map) {
          final codes = _annualTuCycleCodes(cycle);
          (line, station, operator) = codes;
        }
      case ArchiveRecordKind.process:
        (line, station, operator) = _annualTuCycleCodes(fields);
      case ArchiveRecordKind.rail:
        if (side == null) continue;
        line = fields['${side}LineCode'];
        station = fields['${side}StationId'];
        stationLabel ??= _annualText(fields['${side}StationName']);
      case ArchiveRecordKind.bus:
        if (side == null) continue;
        line = fields['${side}LineCode'];
        station = fields['${side}StationCode'];
        operator = fields['${side}OperatorCode'];
    }
    final captured = _annualEndpoint(
      'tu',
      city,
      cityLabel,
      mode: journey.mode,
      line: line,
      lineLabel: lineLabel,
      operator: operator,
      station: station,
      stationLabel: stationLabel,
    );
    if (captured.station != null || captured.line != null) {
      locations.add(captured);
    }
  }
  final stationLocations = locations
      .where((location) => location.station != null)
      .toList();
  final candidates = stationLocations.isEmpty ? locations : stationLocations;
  if (candidates.isEmpty) return fallback;
  // Already-verified aliases can encode an endpoint differently. Prefer the
  // real selected endpoint's label; omit a conflicting location rather than
  // treating its aliases as additional visits.
  final compatible = candidates
      .where(
        (candidate) =>
            candidate.station?.label == endpoint.station ||
            (candidate.station == null &&
                candidate.line?.label == endpoint.line),
      )
      .toList();
  final ranked = compatible.isEmpty ? candidates : compatible;
  final labels = {
    for (final candidate in ranked)
      candidate.station?.label ?? candidate.line?.label,
  };
  return labels.length == 1 ? ranked.first : fallback;
}

(String?, String?, String?) _annualTuCycleCodes(Map fields) {
  final raw = _annualCode(fields['lineStationCode']);
  if (raw == null || raw.length < 12 || fields['appTypeCode'] == 0x0a) {
    return (null, null, null);
  }
  return (raw.substring(0, 4), raw.substring(4, 8), raw.substring(8, 12));
}

AnnualFootprintEndpoint _annualCuEndpoint(
  JourneyEvent<TripCardPresentation<CuTripSourceFilter>> event,
  CuTransactionView source,
) {
  final location = source.location.value;
  return _annualEndpoint(
    'cu',
    _annualCode(event.displayCityCode),
    event.displayCityLabel,
    mode: event.mode,
    line: location?.lineCode ?? location?.lineKey,
    lineLabel: location?.line,
    stationLabel: location?.station,
    stableStation: location?.sourceKey ?? location?.code,
  );
}

AnnualFootprintEndpoint _annualSuicaEndpoint(
  JourneyEndpoint endpoint,
  Object? raw,
) {
  if (raw is! Map || raw['status'] != 'available') {
    return const AnnualFootprintEndpoint();
  }
  final (area, line, station) = (
    raw['areaCode'],
    raw['lineCode'],
    raw['stationCode'],
  );
  if (area is! int ||
      line is! int ||
      station is! int ||
      [area, line, station].any((code) => code < 0 || code > 255)) {
    return const AnnualFootprintEndpoint();
  }
  final name = _annualText(endpoint.station);
  return AnnualFootprintEndpoint(
    // The FeliCa area is not a city. No municipality is inferred from it.
    station:
        name == null || name.startsWith('站点数据不可用（') || name.startsWith('站点未收录（')
        ? null
        : AnnualFootprintPlace(
            id: 'suica:$area:$line:$station',
            label: name,
            subtitle: endpoint.line,
          ),
    line: endpoint.line == null
        ? null
        : AnnualFootprintPlace(id: 'suica:$area:$line', label: endpoint.line!),
  );
}

typedef _AnnualObservedRide = ({
  String key,
  AnnualFootprintClock clock,
  TripModeFilter mode,
  List<AnnualFootprintEndpoint> endpoints,
});

class _AnnualLedgerCapture {
  final rides = Map<GalleryRecord, _AnnualObservedRide>.identity();
  bool partial = false;
  bool unresolvedImport = false;

  void replaceRecord(GalleryRecord before, GalleryRecord after) {
    if (rides.remove(before) case final ride?) rides[after] = ride;
  }

  void _add(
    GalleryRecord row,
    String key,
    DateTime? time,
    TripModeFilter mode,
    List<AnnualFootprintEndpoint> endpoints, {
    AnnualFootprintTimePrecision precision =
        AnnualFootprintTimePrecision.second,
  }) {
    if (mode == TripModeFilter.other ||
        time == null ||
        time.year < 1 ||
        time.year > 9999) {
      return;
    }
    rides[row] = (
      key: key,
      clock: AnnualFootprintClock(time, precision: precision),
      mode: mode,
      endpoints: endpoints,
    );
  }

  void tunion(
    GalleryRecord row,
    JourneyPresentation<TripCardPresentation<ArchiveRecordKind>> journey,
    Map<TripCardPresentation<ArchiveRecordKind>, ArchiveJourneyObservation>
    observations,
  ) {
    if (journey.mode == TripModeFilter.other) return;
    final completed = journey.state == JourneyState.completed;
    final single = journey.events.where(
      (event) =>
          event.role == JourneyEventRole.single &&
          !event.payload.info.isRecharge,
    );
    if (!completed &&
        (journey.state != JourneyState.single || single.isEmpty)) {
      return;
    }
    final sources = <(String, String, String?)>{
      for (final event in journey.events)
        if (observations[event.payload] case final observation?)
          for (final source in observation.record.sources)
            (source.batchId, source.path, observation.side),
    };
    final witnesses = sources.toList()..sort((a, b) => '$a'.compareTo('$b'));
    _add(
      row,
      jsonEncode(['tu', if (witnesses.isNotEmpty) '${witnesses.first}']),
      completed ? journey.end?.time : single.first.endpoint.time,
      journey.mode,
      [
        if (completed) ...[
          if (!journey.startsWithFareAdjustment)
            _annualTuEndpoint(
              journey,
              JourneyEventRole.entry,
              journey.start,
              observations,
            ),
          _annualTuEndpoint(
            journey,
            JourneyEventRole.exit,
            journey.end,
            observations,
          ),
        ] else
          _annualTuEndpoint(
            journey,
            JourneyEventRole.single,
            single.first.endpoint,
            observations,
          ),
      ],
    );
  }

  // A bus terminal also records cancellations, card issuance and ticket
  // purchases. Only the captured 090F process establishes a ride.
  static const _suicaRideProcesses = {
    0x01, 0x13, // Railway fare, Shinkansen fare
    0x0c, 0x0d, 0x0f, 0x1b, 0x1d, // Tram and bus rides
  };

  void suica(GalleryRecord row, SuicaArchiveRecord record) {
    final trip = record.presentation;
    final event = trip.entry.journeyEvent;
    final details = record.fields['details'];
    if (trip.entry.info.isRecharge ||
        event == null ||
        details is! Map ||
        !_suicaRideProcesses.contains(record.processCode) ||
        (details['kind'] != 'rail' && details['kind'] != 'bus')) {
      return;
    }
    final source = record.sources.firstOrNull;
    _add(
      row,
      jsonEncode(['suica', source?.batchId, source?.path]),
      trip.journey.end?.time ?? event.endpoint.time,
      trip.entry.mode,
      [
        _annualSuicaEndpoint(
          trip.journey.start ?? event.endpoint,
          details['entryStation'],
        ),
        if (trip.journey.end case final end?)
          _annualSuicaEndpoint(end, details['exitStation']),
      ],
      precision: details['hasTime'] == true
          ? AnnualFootprintTimePrecision.minute
          : AnnualFootprintTimePrecision.day,
    );
  }

  void cityUnion(
    GalleryRecord row,
    JourneyPresentation<TripCardPresentation<CuTripSourceFilter>> journey,
    CuArchiveProjection projection,
    Map<TripCardPresentation<CuTripSourceFilter>, CuTransactionView>
    sourceByEntry,
  ) {
    final entries = [
      for (final event in journey.events)
        if (sourceByEntry[event.payload] case final source?) (event, source),
    ];
    if (entries.isEmpty ||
        entries.any((pair) => pair.$1.payload.info.isRecharge)) {
      return;
    }
    final completed = journey.state == JourneyState.completed;
    final first = entries.first.$2;
    if (!completed &&
        (journey.mode != TripModeFilter.bus ||
            entries.length != 1 ||
            !CityUnionFileParser.hasVerifiableWalletFields(first.record))) {
      return;
    }
    final sources = [
      for (final (_, view) in entries) ...?projection.sources[view],
    ];
    final source = sources.firstOrNull;
    final time = completed
        ? journey.end?.time
        : entries.single.$1.endpoint.time;
    _add(
      row,
      jsonEncode(['cu', source?.batchId, source?.path]),
      time ?? (completed ? null : _annualIsoDay(first.recordedDay)),
      journey.mode,
      [for (final (event, view) in entries) _annualCuEndpoint(event, view)],
      precision: time == null
          ? AnnualFootprintTimePrecision.day
          : AnnualFootprintTimePrecision.second,
    );
  }

  void local(
    GalleryRecord row,
    LocalCardHistoryRecord record, {
    required TripModeFilter mode,
    required bool provenDebit,
    required DateTime? clock,
    required AnnualFootprintTimePrecision precision,
    required String? cityCode,
  }) {
    if (!provenDebit) return;
    _add(
      row,
      jsonEncode(['local', record.batchId, record.fields['recordNumber']]),
      clock,
      mode,
      [
        if (cityCode == '6100')
          const AnnualFootprintEndpoint(
            city: AnnualFootprintPlace(id: 'local-tft:6100', label: '成都'),
          ),
      ],
      precision: precision,
    );
  }

  void imported(
    GalleryRecord row,
    Map<String, dynamic> imported,
    int index,
    Set<TuReaderWalletKey> nativeKeys,
  ) {
    final candidates = <TuReaderWalletKey, TUnionTripRecord>{};
    final originals = <TuReaderWalletKey>{};
    for (final original in tuReaderOriginals(imported)) {
      final aid = tuReaderHex(original['selectedAid']);
      final hex = tuReaderHex(original['hex']);
      final sfi = tuReaderSfi(original['sfi']);
      if (aid == null || hex == null || sfi == null) {
        continue;
      }
      originals.add((aid, sfi, hex));
      if (tuReaderProtocolForAid(aid) != 'TU' || sfi != 0x1e) continue;
      final cycle = const TUnionProcessParser().parseCycleTrip([
        for (var i = 0; i < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ]);
      if (cycle == null ||
          !cycle.isBus ||
          (cycle.journeyTypeCode != 5 && cycle.journeyTypeCode != 6)) {
        continue;
      }
      candidates[(aid, 0x1e, hex)] = cycle;
    }
    if (candidates.isEmpty) return;
    if (candidates.length != 1 || originals.any(nativeKeys.contains)) {
      // The exact row has a native candidate but did not satisfy the existing
      // one-to-one import match; don't count an unconfirmed second ride.
      unresolvedImport = true;
      return;
    }
    final cycle = candidates.values.single;
    final city = _annualCode(cycle.cityCode);
    final matchingCity =
        city == _annualCode(imported['tu_reader_match_city_code']);
    final endpoint = _annualEndpoint(
      'tu',
      city,
      matchingCity ? imported['tu_reader_match_city'] : null,
      mode: TripModeFilter.bus,
      line: cycle.lineCode,
      lineLabel: matchingCity ? imported['tu_reader_match_line'] : null,
      station: cycle.stationCode,
      stationLabel: matchingCity && imported['tu_reader_status'] == 'station'
          ? imported['tu_reader_match_station']
          : null,
      operator: cycle.operatorCode,
    );
    _add(
      row,
      jsonEncode(['tu-reader', index]),
      cycle.time,
      TripModeFilter.bus,
      [endpoint],
    );
  }
}
