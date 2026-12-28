import 'dart:convert';

import '../../../shared/domain/remote_card_use.dart';
import '../../../protocols/transit/tunion/tunion_models.dart';
import '../../../protocols/transit/tunion/tunion_trip_matcher.dart';
import '../../transit_analysis/tunion_record_context.dart';
import '../../reference_data/domain/tu_transit_facility.dart';
import '../../transit_analysis/balance_interpretation.dart';
import '../../transit_analysis/shanghai_balance_display.dart';
import '../../transit_analysis/tunion_analysis_models.dart'
    show kWalletAnchoredBalanceParseVersion;
import '../../trips/journey_presentation.dart';
import '../../trips/trip_card_presentation.dart';
import '../../trips/trip_entry_presenter.dart';
import '../../trips/trip_filters.dart';
import '../application/archive_history.dart';
import '../domain/archive_context.dart';
import '../domain/captured_archive_time.dart';
import '../domain/captured_cycle_money.dart';
import 'archive_record_presenter.dart';
import 'archive_journey_merge.dart';
import 'archive_journey_identity.dart';
import 'archive_legacy_process_witness.dart';
import 'archive_partial_capture_merge.dart';

TripModeFilter archiveRecordMode(ArchiveHistoryRecord record) =>
    _ArchiveEvent(record).mode;

/// Calendar coordinate used by archived wallet debits and journey endpoints.
/// A zero legacy timestamp alone does not establish a transaction date.
DateTime? archiveTransactionCivilTime(ArchiveHistoryRecord record) {
  final fields = record.fields;
  final time = _archiveClock(fields, 'time', record.context).time;
  return time != null && time.year >= 1 && time.year <= 9999 ? time : null;
}

/// Shared by saved journey cards and the spending summary, including legacy
/// snapshots that retain a numeric bus label without the matched cycle.
TuTransitFacility? archiveTransactionFacility(ArchiveHistoryRecord record) {
  if (record.kind != ArchiveRecordKind.transaction ||
      record.fields['consume'] != true ||
      record.isTunionRecharge) {
    return null;
  }
  final event = _ArchiveEvent(record);
  final cycle = event.matchedProcess;
  final appType = record.fields['appTypeName'] ?? record.fields['appTypeCode'];
  return facilityForBusTransaction(
    isBusPurchase: cycle?.isBus ?? (appType == '公共汽电车' || appType == 0x02),
    matchedCycle: cycle,
    cityCode: event.city,
    line:
        event.capturedDisplay('line') ??
        event.text('lineLabel') ??
        event.text('lineName'),
  );
}

/// A charge captured independently of a wallet transaction.
typedef ArchiveJourneyFare = ({
  int amount,
  String currency,
  int digits,
  DateTime? time,
  TripModeFilter mode,
  String title,
  bool facility,
  List<ArchiveRecordSource> sources,
});

typedef _FareEvidence = (
  ArchiveHistoryRecord,
  JourneyEvent<TripEntryInfo>,
  List<ArchiveRecordSource>,
);

/// Captured record underlying one projected operation, before display aliases.
typedef ArchiveJourneyObservation = ({
  ArchiveHistoryRecord record,
  String? side,
});

/// Saved-history projection plus the visible record counts. Captured display
/// links merge individual 1E/1A sides into 0x18. Independent 1E/1A payloads remain
/// available for evidence-backed journey folding; raw history stays untouched.
class ArchiveTripProjection extends ArchiveJourneyProjection {
  const ArchiveTripProjection({
    required this.entries,
    required this.transactionCount,
    required this.processRecordCount,
    required this.mergedRecordCount,
    super.journeys,
    super.observations,
    super.fareEvidence,
    super.walletFareSources,
  });

  final List<TripCardPresentation<ArchiveRecordKind>> entries;
  final int transactionCount;
  final int processRecordCount;
  final int mergedRecordCount;

  String get summaryText =>
      '交易 $transactionCount 条 · 过程及应用记录 $processRecordCount 条'
      '${mergedRecordCount == 0 ? '' : '（$mergedRecordCount 条已合并展示）'}';
}

/// The journey list and its source evidence, without an extra set of cards
/// for the aggregate transaction and process records.
class ArchiveJourneyProjection {
  const ArchiveJourneyProjection({
    this.journeys = const [],
    this._observations = const {},
    this._fareEvidence = const {},
    this._walletFareSources = const {},
  });

  final List<ArchiveJourney> journeys;
  final Map<ArchiveJourneyEntry, ArchiveTransactionObservation> _observations;
  final Map<ArchiveJourneyEntry, _FareEvidence> _fareEvidence;
  final Set<(String, String)> _walletFareSources;

  /// Include wallet evidence so a field export can retain a single signed
  /// amount across all the observations of each fare.
  Iterable<ArchiveJourneyFare> observedFares(
    List<ArchiveHistoryRecord> records,
  ) => _groupedFares(records, null).map((item) => item.$2);

  Map<ArchiveJourney, List<ArchiveJourneyFare>> independentFares(
    List<ArchiveHistoryRecord> records,
  ) {
    final result = <ArchiveJourney, List<ArchiveJourneyFare>>{};
    for (final (journey, fare) in _groupedFares(records, {
      ..._walletFareSources,
    })) {
      (result[journey] ??= []).add(fare);
    }
    return result;
  }

  Iterable<(ArchiveJourney, ArchiveJourneyFare)> _groupedFares(
    List<ArchiveHistoryRecord> records,
    Set<(String, String)>? covered,
  ) sync* {
    final candidates = [
      for (final journey in journeys)
        for (final fare in _journeyFares(journey, covered)) (journey, fare),
    ];
    if (candidates.isEmpty) return;
    // The archive already groups exact repeated records. Preserve two identical
    // slots in one capture by aligning each occurrence separately across reads.
    final occurrence = <(String, String), (ArchiveHistoryRecord, int)>{};
    for (final record in records) {
      if (record.sources.length < 2 ||
          record.kind == ArchiveRecordKind.transaction) {
        continue;
      }
      final byBatch = <String, int>{};
      for (final source in record.sources) {
        final ordinal = byBatch.update(
          source.batchId,
          (n) => n + 1,
          ifAbsent: () => 1,
        );
        occurrence[(source.batchId, source.path)] = (record, ordinal);
      }
    }
    final keys = [
      for (final (_, fare) in candidates)
        {
          for (final source in fare.sources)
            ?occurrence[(source.batchId, source.path)],
        },
    ];
    final byOccurrence = <(ArchiveHistoryRecord, int), List<int>>{};
    for (final (i, facts) in keys.indexed) {
      for (final fact in facts) {
        (byOccurrence[fact] ??= []).add(i);
      }
    }
    final paid = {
      if (covered != null)
        for (final source in covered) ?occurrence[source],
    };
    final visited = <int>{};
    for (final (i, (journey, fare)) in candidates.indexed) {
      if (!visited.add(i)) continue;
      // Different captures may retain different aliases of the same charge.
      final group = [i];
      var wallet = false;
      for (var n = 0; n < group.length; n++) {
        for (final fact in keys[group[n]]) {
          wallet |= paid.contains(fact);
          group.addAll(
            (byOccurrence.remove(fact) ?? const <int>[]).where(visited.add),
          );
        }
      }
      if (wallet) continue;
      if (covered == null) {
        // _journeyFares builds a fresh source list for each observation.
        for (final index in group.skip(1)) {
          fare.sources.addAll(candidates[index].$2.sources);
        }
      }
      yield (journey, fare);
    }
  }

  /// A merged operation can retain its wallet, cycle and application
  /// observations, plus rereads. A wallet operation is counted by the wallet
  /// ledger. For other operations, use the captured monetary fields once.
  List<ArchiveJourneyFare> _journeyFares(
    ArchiveJourney journey,
    Set<(String, String)>? covered,
  ) {
    final fares = <ArchiveJourneyFare>[];
    final evidence = [
      for (final event in journey.events) ?_fareEvidence[event.payload],
    ];
    for (final role in evidence.map((item) => item.$2.role).toSet()) {
      if (role == JourneyEventRole.entry) continue;
      final operation = evidence.where((item) => item.$2.role == role);
      if (covered != null &&
          operation.any(
            (item) => item.$1.kind == ArchiveRecordKind.transaction,
          )) {
        for (final (record, _, sources) in operation) {
          if (record.kind != ArchiveRecordKind.transaction) {
            covered.addAll(sources.map((s) => (s.batchId, s.path)));
          }
        }
        continue;
      }
      ArchiveJourneyFare? fare;
      var conflict = false;
      final sources = <ArchiveRecordSource>[];
      for (final (record, event, witnesses) in operation) {
        if (!event.payload.isConsume) continue;
        final fields = record.fields;
        final amount = switch (record.kind) {
          // For fields, include the paying wallet in every proven debit.
          // independentFares has already excluded wallet operations above.
          ArchiveRecordKind.transaction
              when !record.isTunionRecharge &&
                  ((role == JourneyEventRole.single &&
                          event.payload.facility != null) ||
                      (fields['isEntry'] != true &&
                          (role == JourneyEventRole.exit ||
                              role == JourneyEventRole.single ||
                              role == JourneyEventRole.fareAdjustment))) =>
            fields['amountFen'],
          ArchiveRecordKind.process =>
            verifiedArchivedCycleMoney(fields, record.context)?.amountFen ??
                fields['amountFen'],
          ArchiveRecordKind.rail when role == JourneyEventRole.exit =>
            fields['exitAmountFen'],
          ArchiveRecordKind.bus
              when role == JourneyEventRole.exit ||
                  role == JourneyEventRole.single =>
            fields['amountFen'],
          _ => null,
        };
        final currency = record.context.currencyCode;
        final digits = record.context.minorUnitDigits;
        if (amount is! int ||
            amount <= 0 ||
            currency == null ||
            digits == null) {
          continue;
        }
        sources.addAll(witnesses);
        if (fare != null) {
          if (fare.amount != amount ||
              fare.currency != currency ||
              fare.digits != digits) {
            conflict = true;
          }
          continue;
        }
        final facility = event.payload.facility;
        fare = (
          amount: amount,
          currency: currency,
          digits: digits,
          time: event.endpoint.time,
          mode: event.mode,
          title: facility?.nameLabel ?? event.endpoint.station ?? '消费',
          facility: facility != null,
          sources: sources,
        );
      }
      if (!conflict && fare != null) fares.add(fare);
    }
    return fares;
  }

  /// These are separate debits but one completed ride. Only the existing
  /// journey pairing binds them together, never the amounts or civil dates.
  Set<(String, String)> adjustedRideSources(ArchiveJourney journey) {
    if (!journey.startsWithFareAdjustment ||
        journey.state != JourneyState.completed) {
      return const {};
    }
    return {
      for (final event in journey.events)
        if (_fareEvidence[event.payload] case (_, _, final sources))
          for (final source in sources) (source.batchId, source.path),
    };
  }

  /// Within an already merged journey, an entry and exit are still separate
  /// operations. Count a repeat only for the same captured transaction facts
  /// across distinct batches. The merge orders the preferred capture first.
  Set<(String, String)> repeatedTransactionSources(ArchiveJourney journey) {
    final operations = <String, List<ArchiveRecordSource>>{};
    for (final event in journey.events) {
      final observation = _observations[event.payload];
      if (observation != null) {
        (operations[observation.identity] ??= []).addAll(observation.sources);
      }
    }
    return {
      for (final sources in operations.values)
        if (sources.length > 1 &&
            sources.map((s) => s.batchId).toSet().length == sources.length)
          for (final source in sources.skip(1)) (source.batchId, source.path),
    };
  }
}

/// Keep aggregate records/counts intact, but match journeys inside each original
/// capture when batches are available. No live scan/reference lookup is used.
/// Repeated presentations retain their individual captured details and sources.
ArchiveTripProjection presentArchiveTrips(
  List<ArchiveHistoryRecord> records, {
  void Function(ArchiveHistoryRecord)? onDiagnostics,
  List<ArchiveBatchEvidence> batches = const [],
  bool includeShanghaiOverdraft = true,
  String? cardType,
}) {
  final linked = <ArchiveJourneyEntry, List<_ArchiveEvent>>{};
  final aggregate = _presentArchiveRecords(
    records,
    onDiagnostics: onDiagnostics,
    includeShanghaiOverdraft: includeShanghaiOverdraft,
    cardType: cardType,
    onEvent: (entry, witnesses) => linked[entry] = witnesses,
  );
  if (batches.isEmpty) {
    return ArchiveTripProjection(
      entries: aggregate.entries,
      transactionCount: aggregate.transactionCount,
      processRecordCount: aggregate.processRecordCount,
      mergedRecordCount: aggregate.mergedRecordCount,
      observations: aggregate._observations,
      fareEvidence: aggregate._fareEvidence,
      walletFareSources: aggregate._walletFareSources,
      journeys: _journeysWithLinkedSides(aggregate.journeys, linked),
    );
  }
  final captured = presentArchiveJourneys(
    records,
    batches: batches,
    onDiagnostics: onDiagnostics,
    includeShanghaiOverdraft: includeShanghaiOverdraft,
    cardType: cardType,
  );
  return ArchiveTripProjection(
    entries: aggregate.entries,
    transactionCount: aggregate.transactionCount,
    processRecordCount: aggregate.processRecordCount,
    mergedRecordCount: aggregate.mergedRecordCount,
    observations: captured._observations,
    fareEvidence: captured._fareEvidence,
    walletFareSources: captured._walletFareSources,
    journeys: captured.journeys,
  );
}

/// Work local to one physical capture. The cross-batch matcher still sees
/// every event, wallet reference and witness in their original order.
class ArchiveBatchJourneys {
  ArchiveBatchJourneys(this._records, this._overdraft, this._cardType) {
    _projection = _presentArchiveRecords(
      _records,
      onDiagnostics: null,
      includeShanghaiOverdraft: _overdraft,
      cardType: _cardType,
      onWalletFare: _wallet.add,
      onEvent: (entry, sources) {
        _events[entry] = sources;
        _operations[entry] = _captureOperations(entry, sources, const {});
      },
    );
  }

  final List<ArchiveHistoryRecord> _records;
  final bool _overdraft;
  final String? _cardType;
  final _wallet = <ArchiveHistoryRecord>[];
  final _events = <ArchiveJourneyEntry, List<_ArchiveEvent>>{};
  final _operations = <ArchiveJourneyEntry, Set<String>>{};
  late final ArchiveTripProjection _projection;

  bool _matches(
    List<ArchiveHistoryRecord> records,
    bool overdraft,
    String? cardType,
    Map<(String, String), Map<(String, String), String>> labels,
  ) {
    if (!identical(records, _records) ||
        _overdraft != overdraft ||
        _cardType != cardType) {
      return false;
    }
    // A label agreed across captures may fill a missing bus endpoint. In
    // that case pair this batch with the complete set of labels instead.
    if (labels.isEmpty) return true;
    for (final row in records) {
      if (row.kind != ArchiveRecordKind.bus) continue;
      final source = row.sources.singleOrNull;
      if (source == null) continue;
      final shared = labels[(source.batchId, source.path)];
      if (shared != null &&
          shared.keys.any(
            (key) => row.capturedDisplay(key.$2, side: key.$1) == null,
          )) {
        return false;
      }
    }
    return true;
  }
}

Set<String> _captureOperations(
  ArchiveJourneyEntry entry,
  List<_ArchiveEvent> sources,
  Set<String> clockVariants,
) {
  final operations = <String>{};
  for (final (index, source) in sources.indexed) {
    if (source.record.kind == ArchiveRecordKind.transaction) continue;
    final key = archiveJourneyOperationKey(
      source.record,
      side: source.side,
      event: index == 0
          ? entry.journeyEvent!
          : source.journeyEvent(source.info),
      deviceClockAliases: clockVariants.contains(source.record.fields['rawHex'])
          ? operations
          : null,
    );
    if (key != null) operations.add(key);
  }
  return operations;
}

/// Detail and spending consume the original captures only. Presenting the
/// aggregate as another capture would compute a second, unused journey list.
ArchiveJourneyProjection presentArchiveJourneys(
  List<ArchiveHistoryRecord> records, {
  void Function(ArchiveHistoryRecord)? onDiagnostics,
  required List<ArchiveBatchEvidence> batches,
  ArchiveBatchRecords? batchRecords,
  Map<List<ArchiveHistoryRecord>, ArchiveBatchJourneys>? prepared,
  bool includeShanghaiOverdraft = true,
  String? cardType,
  Map<ArchiveJourneyEntry, ArchiveJourneyObservation>? observations,
}) {
  if (batches.isEmpty) {
    final linked = <ArchiveJourneyEntry, List<_ArchiveEvent>>{};
    final projection = _presentArchiveRecords(
      records,
      onDiagnostics: onDiagnostics,
      includeShanghaiOverdraft: includeShanghaiOverdraft,
      cardType: cardType,
      onEvent: (entry, witnesses) {
        linked[entry] = witnesses;
        _retainObservation(observations, entry, witnesses.first);
      },
    );
    return ArchiveJourneyProjection(
      observations: projection._observations,
      fareEvidence: projection._fareEvidence,
      walletFareSources: projection._walletFareSources,
      journeys: _journeysWithLinkedSides(
        projection.journeys,
        linked,
        observations,
      ),
    );
  }
  final keys = <ArchiveJourneyEntry, Set<String>>{};
  final transactions = <ArchiveJourneyEntry, ArchiveHistoryRecord>{};
  final captures = <ArchiveJourney>[];
  final fareEvidence = <ArchiveJourneyEntry, _FareEvidence>{};
  final walletFareSources = <(String, String)>{};
  final linked = <ArchiveJourneyEntry, List<_ArchiveEvent>>{};
  final clockVariants = archiveApplicationClockVariants(records);
  // A single-batch event keeps its own identity and fare evidence. Only its
  // endpoint display labels may draw on identical bus records from other reads.
  final busLabelsBySource = <(String, String), Map<(String, String), String>>{};
  for (final record in records) {
    if (record.kind != ArchiveRecordKind.bus || record.sources.length < 2) {
      continue;
    }
    final labels = {
      for (final side in const ['entry', 'exit'])
        for (final key in const [
          'station',
          'line',
          'locationCityCode',
          'locationCityName',
        ])
          (side, key): ?record.agreedBusLabel(key, side: side),
    };
    if (labels.isEmpty) continue;
    for (final source in record.sources) {
      busLabelsBySource[(source.batchId, source.path)] = labels;
    }
  }
  for (final batch in batches) {
    final slots =
        batchRecords?[batch] ??
        ArchiveHistory.projectRecords([batch], preserveOccurrences: true);
    final paired = prepared?[slots];
    final projection = _presentArchiveRecords(
      slots,
      prepared: paired,
      onDiagnostics: onDiagnostics,
      includeShanghaiOverdraft: includeShanghaiOverdraft,
      cardType: cardType,
      busLabelsBySource: busLabelsBySource,
      onWalletFare: (record) {
        for (final source in record.sources) {
          walletFareSources.add((source.batchId, source.path));
        }
      },
      onEvent: (entry, sources) {
        linked[entry] = sources;
        _retainObservation(observations, entry, sources.first);
        if (entry.source == ArchiveRecordKind.transaction) {
          transactions[entry] = sources.first.record;
        }
        // Only cross-capture device clock aliases require the complete set.
        final known = paired?._operations[entry];
        keys[entry] = known != null && clockVariants.isEmpty
            ? {...known}
            : _captureOperations(entry, sources, clockVariants);
      },
    );
    captures.addAll(projection.journeys);
    fareEvidence.addAll(projection._fareEvidence);
  }
  final transactionObservations =
      <ArchiveJourneyEntry, ArchiveTransactionObservation>{};
  for (final witness in repeatedArchiveTransactions(transactions)) {
    if (witness.operationKey case final key?) keys[witness.entry]!.add(key);
    if (witness.observation case final observation?) {
      transactionObservations[witness.entry] = observation;
    }
  }
  return ArchiveJourneyProjection(
    observations: transactionObservations,
    fareEvidence: fareEvidence,
    walletFareSources: walletFareSources,
    journeys: _journeysWithLinkedSides(
      mergeArchiveJourneys(
        captures,
        keys,
        transactionObservations: transactionObservations,
      ),
      linked,
      observations,
    ),
  );
}

void _retainObservation(
  Map<ArchiveJourneyEntry, ArchiveJourneyObservation>? observations,
  ArchiveJourneyEntry entry,
  _ArchiveEvent source,
) {
  observations?[entry] = (record: source.record, side: source.side);
}

/// Keep pairing and spending on the original events. After merge, restore the
/// consumed 1E/1A sides so one trip card can show the remaining valid source.
/// Metro rides that already have 1E hide 1A; 1A remains when 1E is absent.
List<ArchiveJourney> _journeysWithLinkedSides(
  List<ArchiveJourney> journeys,
  Map<ArchiveJourneyEntry, List<_ArchiveEvent>> linked, [
  Map<ArchiveJourneyEntry, ArchiveJourneyObservation>? observations,
]) => [
  for (final journey in journeys)
    _journeyWithLinkedSides(journey, linked, observations),
];

ArchiveJourney _journeyWithLinkedSides(
  ArchiveJourney journey,
  Map<ArchiveJourneyEntry, List<_ArchiveEvent>> linked,
  Map<ArchiveJourneyEntry, ArchiveJourneyObservation>? observations,
) {
  final seen = <(ArchiveRecordKind, JourneyEventRole, String?, String?)>{
    for (final event in journey.events)
      (
        event.payload.source,
        event.role,
        event.payload.info.rawHex,
        event.payload.info.timeText,
      ),
  };
  final extra = <JourneyEvent<ArchiveJourneyEntry>>[];
  for (final event in journey.events) {
    for (final witness in linked[event.payload] ?? const <_ArchiveEvent>[]) {
      if (witness.record.kind == ArchiveRecordKind.transaction) continue;
      final presented = witness.present(null);
      final candidate = presented.journeyEvent;
      if (candidate == null) continue;
      final key = (
        presented.source,
        candidate.role,
        presented.info.rawHex,
        presented.info.timeText,
      );
      if (!seen.add(key)) continue;
      _retainObservation(observations, presented, witness);
      extra.add(candidate.withPayload(presented));
    }
  }
  extra.sort((left, right) {
    final source = _linkedSideRank(left.payload.source)
        .compareTo(_linkedSideRank(right.payload.source));
    if (source != 0) return source;
    return left.role.index.compareTo(right.role.index);
  });
  final events = extra.isEmpty
      ? journey.events
      : <JourneyEvent<ArchiveJourneyEntry>>[...journey.events, ...extra];
  final start = _filledJourneyEndpoint(
    journey.start,
    events,
    JourneyEventRole.entry,
  );
  final end = _filledJourneyEndpoint(
    journey.end,
    events,
    JourneyEventRole.exit,
  );
  if (identical(events, journey.events) &&
      identical(start, journey.start) &&
      identical(end, journey.end)) {
    return journey;
  }
  return JourneyPresentation(
    events: events,
    mode: journey.mode,
    state: journey.state,
    cityLabel: journey.cityLabel,
    start: start,
    end: end,
    duration: journey.duration ?? _endpointDuration(start, end),
    amountText: journey.amountText,
    fareAdjustmentAmountText: journey.fareAdjustmentAmountText,
    balanceAfterText: journey.balanceAfterText,
    seatLabel: journey.seatLabel,
  );
}

int _linkedSideRank(ArchiveRecordKind source) => switch (source) {
  ArchiveRecordKind.transaction => 0,
  ArchiveRecordKind.process => 1,
  ArchiveRecordKind.rail || ArchiveRecordKind.bus => 2,
};

/// City-rail rides keep 1E as the process source shown on the card. 1A stays
/// on the accounting events and is shown only when that ride has no 1E side.
/// Intercity and suburban rail keep their own 1A sides on screen.
List<JourneyEvent<ArchiveJourneyEntry>> displayedArchiveJourneyEvents(
  ArchiveJourney journey,
) {
  if (!_hideMetroApplicationSides(journey)) return journey.events;
  return [
    for (final event in journey.events)
      if (event.payload.source != ArchiveRecordKind.rail) event,
  ];
}

bool _hideMetroApplicationSides(ArchiveJourney journey) {
  if (journey.mode != TripModeFilter.rail) return false;
  if (!journey.events.any(
    (event) => event.payload.source == ArchiveRecordKind.process,
  )) {
    return false;
  }
  return !journey.events.any(
    (event) => event.railAppTypeCode == 0x0A || event.railAppTypeCode == 0x0E,
  );
}

JourneyEndpoint? _filledJourneyEndpoint(
  JourneyEndpoint? current,
  List<JourneyEvent<ArchiveJourneyEntry>> events,
  JourneyEventRole role,
) {
  final sides = [
    for (final event in events)
      if (event.role == role) event.endpoint,
  ];
  if (sides.isEmpty) return current;
  if (current == null) return _bestJourneyEndpoint(sides);
  final station = _betterJourneyLabel(
    current.station,
    sides.map((side) => side.station),
  );
  final line = _betterJourneyLabel(
    current.line,
    sides.map((side) => side.line),
  );
  if (station == current.station && line == current.line) return current;
  for (final side in sides) {
    if (side.station == station && side.line == line) return side;
  }
  return JourneyEndpoint(
    line: line,
    station: station,
    time: current.time ?? sides.first.time,
    timeText: current.timeText ?? sides.first.timeText,
    locationCityCode: current.locationCityCode ?? sides.first.locationCityCode,
    locationCityLabel:
        current.locationCityLabel ?? sides.first.locationCityLabel,
  );
}

JourneyEndpoint _bestJourneyEndpoint(List<JourneyEndpoint> sides) {
  for (final side in sides) {
    if (_decodedJourneyLabel(side.station) && _decodedJourneyLabel(side.line)) {
      return side;
    }
  }
  for (final side in sides) {
    if (_decodedJourneyLabel(side.station) || _decodedJourneyLabel(side.line)) {
      return side;
    }
  }
  return sides.first;
}

String? _betterJourneyLabel(String? current, Iterable<String?> candidates) {
  if (_decodedJourneyLabel(current)) return current;
  for (final candidate in candidates) {
    if (_decodedJourneyLabel(candidate)) return candidate;
  }
  if (current != null && current.trim().isNotEmpty) return current;
  for (final candidate in candidates) {
    if (candidate != null && candidate.trim().isNotEmpty) return candidate;
  }
  return current;
}

bool _decodedJourneyLabel(String? value) {
  final label = value?.trim();
  if (label == null || label.isEmpty) return false;
  return !RegExp(r'^[0-9A-Fa-f]{6,}$').hasMatch(label);
}

Duration? _endpointDuration(JourneyEndpoint? start, JourneyEndpoint? end) {
  final from = start?.time;
  final to = end?.time;
  if (from == null || to == null || to.isBefore(from)) return null;
  return to.difference(from);
}

ArchiveTripProjection _presentArchiveRecords(
  List<ArchiveHistoryRecord> records, {
  ArchiveBatchJourneys? prepared,
  required void Function(ArchiveHistoryRecord)? onDiagnostics,
  required bool includeShanghaiOverdraft,
  required String? cardType,
  void Function(ArchiveJourneyEntry, List<_ArchiveEvent>)? onEvent,
  Map<(String, String), Map<(String, String), String>> busLabelsBySource =
      const {},
  void Function(ArchiveHistoryRecord)? onWalletFare,
}) {
  if (prepared != null &&
      onDiagnostics == null &&
      prepared._matches(
        records,
        includeShanghaiOverdraft,
        cardType,
        busLabelsBySource,
      )) {
    if (onWalletFare != null) prepared._wallet.forEach(onWalletFare);
    if (onEvent != null) prepared._events.forEach(onEvent);
    return prepared._projection;
  }
  final transactionProcesses = _archiveTransactionProcessLinks(records);
  final verifiedExits = <ArchiveHistoryRecord>{};
  final applicationLinks = _archiveApplicationLinks(
    records,
    transactionProcesses,
    verifiedExits,
  );
  _ArchiveEvent eventFor(ArchiveHistoryRecord record, {String? side}) {
    final display = record.context.minorUnitDigits != 2
        ? const ShanghaiBalanceDisplay()
        : ShanghaiBalanceDisplay.forCard(
            includeShanghaiOverdraft: includeShanghaiOverdraft,
            parserId: record.context.systemId,
            applicationId: record.context.applicationId,
            cardType: record.context.displayCardType ?? cardType,
            currencyCode: record.context.currencyCode,
          );
    final links = transactionProcesses[record];
    JourneyEventRole? verifiedRole = verifiedExits.contains(record)
        ? JourneyEventRole.exit
        : null;
    if (links != null &&
        record.sources.isNotEmpty &&
        record.sources.every((source) => links.containsKey(source.batchId))) {
      final mode = _ArchiveEvent(record).mode;
      final roles = {
        for (final process in links.values)
          ?_archiveProcessRole(_processFromFields(process.fields), mode),
      };
      verifiedRole = roles.singleOrNull;
    }
    final source = record.kind == ArchiveRecordKind.bus
        ? record.sources.singleOrNull
        : null;
    return _ArchiveEvent(
      record,
      side: side,
      matchingBusLabels: source == null
          ? null
          : busLabelsBySource[(source.batchId, source.path)],
      balanceDisplay: display,
      verifiedRole: verifiedRole,
    );
  }

  // 保存时生成的关联按来源批次消费；不跨批次重新按 POS 配对。
  final links = <String, List<(String, int?, ArchiveHistoryRecord)>>{};
  final fallbackCycles = <ArchiveHistoryRecord, _ArchiveEvent>{};
  final fallbackApplications = <ArchiveHistoryRecord, ArchiveHistoryRecord>{};
  final independentExits = <String, ArchiveHistoryRecord>{};
  for (final record in records) {
    if (record.kind != ArchiveRecordKind.transaction) continue;
    if (record.fields['displayProcessKey'] == null &&
        record.fields['displayApplicationKey'] == null &&
        record.fields['matchedProcess'] == null) {
      continue;
    }
    final appType = eventFor(record).railAppTypeCode;
    for (final source in record.sources) {
      final keys = links.putIfAbsent(source.batchId, () => []);
      for (final field in ['displayProcessKey', 'displayApplicationKey']) {
        final key = record.fields[field];
        if (key is String) keys.add((key, appType, record));
      }
      if (record.fields['displayProcessKey'] == null) {
        final matched = record.fields['matchedProcess'];
        if (matched is Map<String, dynamic>) {
          final process = _processFromFields(matched);
          if (process != null) {
            keys.add((cycleDisplayKey(process), appType, record));
          }
        }
      }
    }
  }
  bool consume(
    ArchiveHistoryRecord record,
    String key, {
    bool fareSide = false,
    TUnionTripRecord? cycle,
    ({int time, int amount})? exitFare,
  }) {
    final batches = record.sources.map((s) => s.batchId).toSet();
    // An intercity 1A alias may already be folded into this 1E operation.
    // Only an exact, unique transaction witness can also hide the 1E side.
    if (record.kind == ArchiveRecordKind.process &&
        !record.isTunionRecharge &&
        record.fields['appTypeCode'] == 0x0A &&
        !batches.every(
          (batch) =>
              transactionProcesses.values
                  .where((links) => links[batch] == record)
                  .length ==
              1,
        )) {
      return false;
    }
    final appType = eventFor(record).railAppTypeCode;
    bool matches((String, int?, ArchiveHistoryRecord) link) =>
        link.$1 == key &&
        link.$3.isTunionRecharge == record.isTunionRecharge &&
        (cycle == null ||
            canRepresentCycleDebit(
              cycle,
              archiveTransactionCivilTime(link.$3),
              archiveTransactionCivilTime(record),
            )) &&
        (exitFare == null || link.$3.fields['time'] == exitFare.time) &&
        (link.$2 == null || appType == null || link.$2 == appType);
    if (batches.isEmpty ||
        !batches.every((b) => links[b]?.any(matches) == true)) {
      return false;
    }
    for (final batch in batches) {
      final keys = links[batch]!;
      final wallet = keys.removeAt(keys.indexWhere(matches)).$3;
      if (fareSide && archiveCycleSuppliesFare(wallet, record)) {
        fallbackCycles[wallet] = eventFor(record);
      } else if (exitFare != null) {
        final unpriced =
            wallet.fields['consume'] != true ||
            wallet.context.currencyCode == null ||
            wallet.context.currencyCode == 'XXX';
        if (unpriced) fallbackApplications[wallet] = record;
        if (unpriced ||
            exitFare.amount != wallet.fields['amountFen'] ||
            record.context.currencyCode != wallet.context.currencyCode ||
            record.context.minorUnitDigits != wallet.context.minorUnitDigits) {
          // A display link is not proof of payment. An independent cycle
          // may still verify this application's fare in its own currency.
          independentExits[_archiveApplicationId(record)] = record;
        } else {
          onWalletFare?.call(record);
        }
      } else if (fareSide) {
        onWalletFare?.call(record);
      }
    }
    return true;
  }

  var transactionCount = 0;
  var processRecordCount = 0;
  var mergedRecordCount = 0;
  final intercityExits = <ArchiveHistoryRecord, List<ArchiveRecordSource>>{};
  final intercityAliases = _archiveIntercityAliases(records, intercityExits);
  final events = <_ArchiveEvent>[];
  for (final record in records) {
    if (record.kind == ArchiveRecordKind.process) {
      final process = _processFromFields(record.fields);
      if (process != null &&
          consume(
            record,
            cycleDisplayKey(process),
            fareSide: true,
            cycle: process,
          )) {
        mergedRecordCount++;
        continue;
      }
      processRecordCount++;
    } else if (record.kind == ArchiveRecordKind.transaction) {
      transactionCount++;
    } else {
      processRecordCount++;
    }
    if (record.kind == ArchiveRecordKind.rail ||
        record.kind == ArchiveRecordKind.bus) {
      final sides = _archiveApplicationSides(record);
      if (sides.isEmpty) {
        events.add(eventFor(record));
      } else {
        final exitAmount =
            record.fields[record.kind == ArchiveRecordKind.rail
                ? 'exitAmountFen'
                : 'amountFen'];
        final visible = sides.where((side) {
          if (intercityAliases.contains((record, side))) return false;
          if (!consume(
            record,
            _archiveApplicationKey(record, side),
            fareSide: side == 'exit',
            // A saved POS-only display link can refer to a different day's debit.
            exitFare: side == 'exit' && exitAmount is int && exitAmount > 0
                ? (time: record.fields['exitTime'] as int, amount: exitAmount)
                : null,
          )) {
            return true;
          }
          return false;
        }).toList();
        if (visible.isEmpty) {
          processRecordCount--;
          mergedRecordCount++;
        }
        events.addAll(visible.map((side) => eventFor(record, side: side)));
      }
    } else {
      events.add(eventFor(record));
    }
  }
  // Keep history order on ties, but place each side on its own event date.
  final indexed = events.indexed.toList()
    ..sort((a, b) {
      final time = (b.$2.epoch ?? -8640000000000000).compareTo(
        a.$2.epoch ?? -8640000000000000,
      );
      return time != 0 ? time : a.$1.compareTo(b.$1);
    });
  final processPositions = _archiveProcessPositions(records);
  for (final transaction in transactionProcesses.entries) {
    processPositions[transaction.key] = Map.unmodifiable({
      for (final batch in transaction.value.entries)
        batch.key: ?processPositions[batch.value]?[batch.key],
    });
  }
  final entries = <ArchiveJourneyEntry>[];
  final fareEvidence = <ArchiveJourneyEntry, _FareEvidence>{};
  for (final (_, event) in indexed) {
    final entry = event.present(
      onDiagnostics,
      linkedApplicationId: applicationLinks[event.record],
      processPositions: processPositions[event.record] ?? const {},
    );
    entries.add(entry);
    final cycleFare = fallbackCycles[event.record];
    final application = fallbackApplications[event.record];
    // A charged 1A exit is still independent evidence when the linked
    // wallet has no debit and the corresponding cycle has rolled out.
    final fallback =
        cycleFare ??
        (application == null ? null : eventFor(application, side: 'exit'));
    final record = fallback?.record ?? event.record;
    // A unique 0x18 → 0x1E match may hide the cycle itself. Keep the
    // receiver-verified intercity exit aliases on that same operation.
    final walletCycle = transactionProcesses[record]?.values
        .toSet()
        .singleOrNull;
    final exits = intercityExits[walletCycle ?? record];
    // Use only the cycle's own one-to-one match to an unpaid, hidden exit.
    final hidden = record.kind == ArchiveRecordKind.process
        ? independentExits[applicationLinks[record]]
        : null;
    final sameExit =
        hidden != null && hidden.fields['exitTime'] == record.fields['time'];
    fareEvidence[entry] = (
      record,
      fallback == null
          ? entry.journeyEvent!
          : fallback.journeyEvent(fallback.info),
      exits == null && !sameExit
          ? record.sources
          : [...record.sources, ...?exits, if (sameExit) ...hidden.sources],
    );
    if (onEvent != null) {
      final witnesses = <_ArchiveEvent>[event];
      final operation = entry.journeyEvent!;
      for (final process
          in transactionProcesses[event.record]?.values.toSet() ??
              <ArchiveHistoryRecord>{}) {
        witnesses.add(eventFor(process));
      }
      // Only exact, one-to-one links verified inside this capture may witness
      // a hidden 1A side. POS-only display consumption is not identity proof.
      final applicationId = applicationLinks[event.record];
      if (applicationId != null) {
        for (final application in records) {
          if ((application.kind != ArchiveRecordKind.rail &&
                  application.kind != ArchiveRecordKind.bus) ||
              _archiveApplicationId(application) != applicationId) {
            continue;
          }
          for (final side in ['entry', 'exit']) {
            final witness = eventFor(application, side: side);
            final candidate = witness.journeyEvent(witness.info);
            if (_sameArchiveOperation(event, operation, witness, candidate)) {
              witnesses.add(witness);
            }
          }
        }
      }
      onEvent(entry, witnesses);
    }
  }
  return ArchiveTripProjection(
    entries: entries,
    fareEvidence: fareEvidence,
    journeys: projectJourneys([
      for (final entry in entries) entry.journeyEvent!.withPayload(entry),
    ]),
    transactionCount: transactionCount,
    processRecordCount: processRecordCount,
    mergedRecordCount: mergedRecordCount,
  );
}

/// Fold only one-to-one, receiver/layout-verified intercity sides inside every
/// original capture. Raw city codes, application records and saved JSON remain
/// unchanged; the 1E source supplies the visible transport and location.
Set<(ArchiveHistoryRecord, String)> _archiveIntercityAliases(
  List<ArchiveHistoryRecord> records,
  Map<ArchiveHistoryRecord, List<ArchiveRecordSource>> exits,
) {
  if (!records.any((r) => r.kind == ArchiveRecordKind.rail)) return const {};
  // Only rails and intercity cycles from the same capture can be aliases.
  final byBatch = <String, List<ArchiveHistoryRecord>>{};
  for (final record in records) {
    if (record.kind != ArchiveRecordKind.rail &&
        !(record.kind == ArchiveRecordKind.process &&
            record.fields['appTypeCode'] == 0x0A)) {
      continue;
    }
    for (final batch in record.sources.map((s) => s.batchId).toSet()) {
      (byBatch[batch] ??= []).add(record);
    }
  }
  final proofBatches = <(ArchiveHistoryRecord, String), Set<String>>{};
  for (final MapEntry(key: batch, value: captured) in byBatch.entries) {
    if (batch.trim().isEmpty) continue;
    final cycles = <ArchiveHistoryRecord, TUnionTripRecord>{
      for (final record in captured)
        if (record.kind == ArchiveRecordKind.process)
          record: ?_processFromFields(record.fields),
    };
    if (cycles.isEmpty) continue;
    final matches = <(ArchiveHistoryRecord, String), ArchiveHistoryRecord>{};
    final uses = <ArchiveHistoryRecord, int>{};
    for (final rail in captured.where(
      (record) => record.kind == ArchiveRecordKind.rail,
    )) {
      for (final side in ['entry', 'exit']) {
        if (side == 'exit' && rail.fields['status'] == 1) continue;
        final application = _ArchiveEvent(rail, side: side);
        final event = application.journeyEvent(application.info);
        final amount = rail.fields['${side}AmountFen'];
        final line = rail.fields['${side}LineCode'];
        final candidates = cycles.entries.where((entry) {
          final source = _ArchiveEvent(entry.key);
          final cycleEvent = source.journeyEvent(source.info);
          return event.scopeKey != null &&
              event.scopeKey == cycleEvent.scopeKey &&
              matchesTunionJourneySide(
                isEntry: side == 'entry',
                isRail: true,
                time: application.epoch == null
                    ? null
                    : DateTime.fromMillisecondsSinceEpoch(
                        application.epoch!,
                        isUtc: true,
                      ),
                cityCode: application.city,
                terminalId: application.text('${side}TerminalId'),
                amountFen: amount is int ? amount : null,
                stationId: application.text('${side}StationId'),
                lineCode: line is int ? line : null,
                agencyId: application.text('${side}AgencyId'),
                cycle: entry.value,
              );
        }).toList();
        if (candidates.length != 1) continue;
        final cycle = candidates.single.key;
        matches[(rail, side)] = cycle;
        uses.update(cycle, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    for (final match in matches.entries) {
      if (uses[match.value] == 1) {
        proofBatches.putIfAbsent(match.key, () => {}).add(batch);
        // The folded exit never becomes a separate event. Keep its exact
        // source alongside the cycle for accounting, without relabelling
        // either record or attributing an entry to an exit charge.
        if (match.key.$2 == 'exit') {
          (exits[match.value] ??= []).addAll(
            match.key.$1.sources.where((source) => source.batchId == batch),
          );
        }
      }
    }
  }
  return {
    for (final proof in proofBatches.entries)
      if (proof.key.$1.sources.isNotEmpty &&
          proof.key.$1.sources.every(
            (source) => proof.value.contains(source.batchId),
          ))
        proof.key,
  };
}

TUnionTripRecord? _processFromFields(
  Map<String, dynamic> fields, {
  ArchiveContext? context,
}) {
  final money = context == null
      ? null
      : verifiedArchivedCycleMoney(fields, context);
  final typeCode = fields['typeCode'];
  final terminalId = fields['terminalId'];
  final appTypeCode = fields['appTypeCode'];
  final lineStationCode = fields['lineStationCode'];
  final amountFen = money?.amountFen ?? fields['amountFen'];
  final balanceFen = money?.balanceFen ?? fields['balanceFen'];
  final time = fields['time'];
  if (typeCode is! int ||
      terminalId is! String ||
      appTypeCode is! int ||
      lineStationCode is! String ||
      amountFen is! int ||
      balanceFen is! int ||
      time is! int) {
    return null;
  }
  return TUnionTripRecord(
    typeCode: typeCode,
    terminalId: terminalId,
    appTypeCode: appTypeCode,
    lineStationCode: lineStationCode,
    amountFen: amountFen,
    balanceFen: balanceFen,
    time: DateTime.fromMillisecondsSinceEpoch(time, isUtc: true),
    cityCode: _text(fields['cityCode']),
    acquirerId: _text(fields['acquirerId']),
    rawHex: _text(fields['rawHex']),
  );
}

/// A display link may hide a real debited cycle behind a wallet row that
/// has lost its currency or transaction type. Take the cycle's own facts only
/// when the wallet actually retained that same process and agrees on the fare.
bool archiveCycleSuppliesFare(
  ArchiveHistoryRecord wallet,
  ArchiveHistoryRecord cycle,
) {
  if (cycle.kind != ArchiveRecordKind.process ||
      wallet.isTunionRecharge ||
      wallet.fields['isEntry'] == true) {
    return false;
  }
  final currency = wallet.context.currencyCode;
  final unknownCurrency = currency == null || currency == 'XXX';
  if (!unknownCurrency && wallet.fields['consume'] == true) return false;
  final match = wallet.fields['matchedProcess'];
  if (match is! Map<String, dynamic>) return false;
  final retained = _processFromFields(match);
  final captured = _processFromFields(cycle.fields);
  return retained != null &&
      captured != null &&
      captured.isConsume &&
      captured.amountFen > 0 &&
      captured.amountFen == wallet.fields['amountFen'] &&
      cycle.context.currencyCode != null &&
      (unknownCurrency || currency == cycle.context.currencyCode) &&
      cycle.context.minorUnitDigits != null &&
      (wallet.context.minorUnitDigits == null ||
          wallet.context.minorUnitDigits == cycle.context.minorUnitDigits) &&
      retained.rawHex == captured.rawHex &&
      retained.cityCode == captured.cityCode &&
      retained.acquirerId == captured.acquirerId &&
      retained.appTypeCode == captured.appTypeCode &&
      retained.balanceFen == captured.balanceFen &&
      cycleDisplayKey(retained) == cycleDisplayKey(captured);
}

String? _text(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

List<String> _archiveApplicationSides(ArchiveHistoryRecord record) {
  final entry = archiveRecordEpoch(record.fields, 'entryTime');
  final exit = archiveRecordEpoch(record.fields, 'exitTime');
  // A bus can retain the previous ride's exit and fare after the next boarding.
  final staleExit =
      record.kind == ArchiveRecordKind.bus &&
      archiveExitPredatesEntry(entry, exit);
  return [if (entry != null) 'entry', if (exit != null && !staleExit) 'exit'];
}

String _archiveApplicationKey(ArchiveHistoryRecord record, String side) {
  final fields = record.fields;
  final time = fields['${side}Time'];
  return tunionDisplayKey(
    '1A-${record.kind == ArchiveRecordKind.rail ? 'rail' : 'bus'}-${side == 'entry'}',
    time is int ? DateTime.fromMillisecondsSinceEpoch(time, isUtc: true) : null,
    _text(fields['${side}TerminalId']),
    _text(fields['rawHex']),
  );
}

/// Retain the original 1E coordinates when a saved 0x18 display link represents
/// that exact operation. A POS-only display match never establishes adjacency.
/// Each capture batch is checked independently; array indexes are not slots.
Map<ArchiveHistoryRecord, Map<String, ArchiveHistoryRecord>>
_archiveTransactionProcessLinks(List<ArchiveHistoryRecord> records) {
  final cycles = <String, List<ArchiveHistoryRecord>>{};
  for (final record in records) {
    if (record.kind != ArchiveRecordKind.process) continue;
    final cycle = _processFromFields(record.fields);
    if (cycle == null) continue;
    cycles.putIfAbsent(cycleDisplayKey(cycle), () => []).add(record);
  }
  if (cycles.isEmpty) return const {};
  final matches = <ArchiveHistoryRecord, Map<String, ArchiveHistoryRecord>>{};
  final useCounts = <(ArchiveHistoryRecord, String), int>{};
  for (final record in records) {
    if (record.kind != ArchiveRecordKind.transaction) continue;
    var key = _text(record.fields['displayProcessKey']);
    if (key == null) {
      // Saved display links use captured amounts in their identity. Derived
      // money is for presentation and must not rename an existing link.
      final captured = record.fields['matchedProcess'];
      final cycle = captured is Map<String, dynamic>
          ? _processFromFields(captured)
          : null;
      if (cycle != null) key = cycleDisplayKey(cycle);
    }
    final candidates = cycles[key];
    if (candidates == null) continue;
    final source = _ArchiveEvent(record);
    final event = source.journeyEvent(source.info);
    final compatible = candidates.where((candidate) {
      final other = _ArchiveEvent(candidate);
      final candidateEvent = other.journeyEvent(other.info);
      var sourceEvent = event;
      if (sourceEvent.role == JourneyEventRole.unknown) {
        final role = verifiedLegacyCycleRole(
          record,
          candidate,
          civilTime: sourceEvent.endpoint.time,
        );
        if (role == null) return false;
        final inferred = _ArchiveEvent(record, verifiedRole: role);
        sourceEvent = inferred.journeyEvent(inferred.info);
      }
      return _sameArchiveOperation(
            source,
            sourceEvent,
            other,
            candidateEvent,
          ) &&
          record.fields['amountFen'] is int &&
          record.fields['amountFen'] == candidate.fields['amountFen'];
    }).toList();
    for (final batch in event.sourceIds) {
      final choices = compatible
          .where(
            (candidate) =>
                candidate.sources.any((source) => source.batchId == batch),
          )
          .toList();
      if (choices.length != 1) continue;
      final process = choices.single;
      matches.putIfAbsent(record, () => {})[batch] = process;
      final identity = (process, batch);
      useCounts[identity] = (useCounts[identity] ?? 0) + 1;
    }
  }
  return {
    for (final match in matches.entries)
      match.key: Map.unmodifiable({
        for (final batch in match.value.entries)
          if (useCounts[(batch.value, batch.key)] == 1) batch.key: batch.value,
      }),
  };
}

bool _sameArchiveOperation(
  _ArchiveEvent source,
  JourneyEvent<TripEntryInfo> event,
  _ArchiveEvent other,
  JourneyEvent<TripEntryInfo> candidate,
) =>
    (event.role == JourneyEventRole.entry ||
        event.role == JourneyEventRole.exit ||
        (event.role == JourneyEventRole.single &&
            event.mode == TripModeFilter.bus) ||
        event.role == JourneyEventRole.fareAdjustment) &&
    event.role == candidate.role &&
    event.mode == candidate.mode &&
    (event.railAppTypeCode == null ||
        candidate.railAppTypeCode == null ||
        event.railAppTypeCode == candidate.railAppTypeCode) &&
    event.scopeKey != null &&
    event.scopeKey == candidate.scopeKey &&
    source.epoch == other.epoch &&
    event.endpoint.time != null &&
    event.endpoint.time == candidate.endpoint.time &&
    event.cityCode != null &&
    event.cityCode == candidate.cityCode &&
    event.sourceIds.any(candidate.sourceIds.contains);

/// Saved transaction links and exact, one-to-one 1A/1E side evidence can name
/// the same application record. All original payloads remain in the projection;
/// the journey model folds equivalent source families only for presentation.
Map<ArchiveHistoryRecord, String> _archiveApplicationLinks(
  List<ArchiveHistoryRecord> records,
  Map<ArchiveHistoryRecord, Map<String, ArchiveHistoryRecord>>
  transactionProcesses,
  Set<ArchiveHistoryRecord> verifiedExits,
) {
  final candidates =
      <String, List<(_ArchiveEvent, JourneyEvent<TripEntryInfo>)>>{};
  for (final record in records) {
    if (record.kind != ArchiveRecordKind.rail &&
        record.kind != ArchiveRecordKind.bus) {
      continue;
    }
    for (final side in _archiveApplicationSides(record)) {
      final source = _ArchiveEvent(record, side: side);
      final event = source.journeyEvent(source.info);
      if (event.applicationRecordId == null ||
          event.scopeKey == null ||
          event.endpoint.time == null ||
          event.cityCode == null) {
        continue;
      }
      candidates
          .putIfAbsent(_archiveApplicationKey(record, side), () => [])
          .add((source, event));
    }
  }
  if (candidates.isEmpty) return const {};
  final byEpoch = <int?, List<(_ArchiveEvent, JourneyEvent<TripEntryInfo>)>>{};
  for (final sides in candidates.values) {
    for (final side in sides) {
      (byEpoch[side.$1.epoch] ??= []).add(side);
    }
  }
  final matches =
      <ArchiveHistoryRecord, (_ArchiveEvent, JourneyEvent<TripEntryInfo>)>{};
  final useCounts =
      <(ArchiveHistoryRecord, String, ArchiveRecordKind, String), int>{};
  for (final record in records) {
    final transaction = record.kind == ArchiveRecordKind.transaction;
    if (!transaction && record.kind != ArchiveRecordKind.process) continue;
    final choices = transaction
        ? candidates[_text(record.fields['displayApplicationKey'])]
        : byEpoch[record.fields['time']];
    if (choices == null) continue;
    var source = _ArchiveEvent(record);
    var event = source.journeyEvent(source.info);
    // A legacy wallet can retain the exact 1A exit key without a status
    // label. Propose that role only for a full, unique, charged rail exit.
    // Scope, city, clock, amount and one-to-one use are checked below.
    if (transaction &&
        event.role == JourneyEventRole.unknown &&
        record.fields['rideStatusName'] == null &&
        record.fields['consume'] == true &&
        !record.isTunionRecharge &&
        transactionProcesses[record]?.isNotEmpty != true &&
        choices.length == 1) {
      final (exit, side) = choices.single;
      final amount = exit.fields['exitAmountFen'];
      if (exit.rail &&
          side.role == JourneyEventRole.exit &&
          exit.fields['status'] == 2 &&
          _text(exit.fields['rawHex']) != null &&
          amount is int &&
          amount > 0) {
        source = _ArchiveEvent(record, verifiedRole: JourneyEventRole.exit);
        event = source.journeyEvent(source.info);
      }
    }
    final compatible = choices.where((candidate) {
      final (application, side) = candidate;
      if (!_sameArchiveOperation(source, event, application, side)) {
        return false;
      }
      final amount = !application.rail && application.entry
          ? null
          : application.fields[application.rail
                ? '${application.side}AmountFen'
                : 'amountFen'];
      if (transaction) {
        return amount is! int || record.fields['amountFen'] == amount;
      }
      final cycle = source.process;
      if (cycle == null) return false;
      return matchesTunionJourneySide(
        isEntry: application.entry,
        isRail: application.rail,
        time: application.epoch == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(
                application.epoch!,
                isUtc: true,
              ),
        cityCode: application.city,
        terminalId: application.text('${application.side}TerminalId'),
        amountFen: amount is int ? amount : null,
        stationId: application.text('${application.side}StationId'),
        lineCode: application.fields['${application.side}LineCode'] is int
            ? application.fields['${application.side}LineCode'] as int
            : null,
        agencyId: application.text('${application.side}AgencyId'),
        cycle: cycle,
      );
    }).toList();
    if (compatible.length != 1) continue;
    final match = compatible.single;
    matches[record] = match;
    if (source.verifiedRole == JourneyEventRole.exit) verifiedExits.add(record);
    for (final batch in event.sourceIds.intersection(match.$2.sourceIds)) {
      final identity = (match.$1.record, match.$1.side!, record.kind, batch);
      useCounts[identity] = (useCounts[identity] ?? 0) + 1;
    }
  }
  final result = <ArchiveHistoryRecord, String>{};
  final proofBatches = <ArchiveHistoryRecord, Set<String>>{};
  for (final match in matches.entries) {
    final batches = {
      for (final source in match.key.sources)
        if (useCounts[(
              match.value.$1.record,
              match.value.$1.side!,
              match.key.kind,
              source.batchId,
            )] ==
            1)
          source.batchId,
    };
    if (verifiedExits.contains(match.key) &&
        !match.key.sources.every(
          (source) =>
              batches.contains(source.batchId) &&
              useCounts[(
                    match.value.$1.record,
                    'exit',
                    ArchiveRecordKind.process,
                    source.batchId,
                  )] ==
                  1,
        )) {
      // Never promote a saved display key on its own. Each capture must
      // also have a unique 1E exit independently verified against this 1A.
      verifiedExits.remove(match.key);
      continue;
    }
    if (batches.isEmpty) continue;
    result[match.key] = match.value.$2.applicationRecordId!;
    proofBatches[match.key] = batches;
  }
  for (final transaction in transactionProcesses.entries) {
    final identities = {
      for (final batch in transaction.value.entries)
        if (proofBatches[batch.value]?.contains(batch.key) == true)
          ?result[batch.value],
    };
    if (identities.length != 1) continue;
    final identity = identities.single;
    final previous = result[transaction.key];
    if (previous == null || previous == identity) {
      result[transaction.key] = identity;
    } else {
      result.remove(transaction.key);
    }
  }
  return result;
}

/// The cycle[] JSON array contains only decoded items; its indexes are never
/// physical record slots. Only explicit, reliable capture provenance is used.
Map<ArchiveHistoryRecord, Map<String, int>> _archiveProcessPositions(
  List<ArchiveHistoryRecord> records,
) {
  final slots = <(String, int), int>{};
  final rawCounts = <(String, String), int>{};
  final candidates = <ArchiveHistoryRecord, Map<String, List<(int, String)>>>{};
  String? rawHex(Object? value) {
    if (value is! String) return null;
    final text = value.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    return text.isNotEmpty &&
            text.length.isEven &&
            RegExp(r'^[0-9A-F]+$').hasMatch(text)
        ? text
        : null;
  }

  for (final record in records) {
    if (record.kind != ArchiveRecordKind.process) continue;
    final raw = rawHex(record.fields['rawHex']);
    for (final source in record.sources) {
      final provenance = source.provenance;
      final evidence = provenance is Map ? provenance['record'] : null;
      if (evidence is! Map ||
          evidence['sfi'] != 0x1E ||
          source.batchId.trim().isEmpty) {
        continue;
      }
      final number = evidence['recordNumber'];
      if (number is! int || number <= 0) continue;
      final slot = (source.batchId, number);
      slots[slot] = (slots[slot] ?? 0) + 1;
      final sourceRaw = rawHex(evidence['rawHex']);
      if (sourceRaw == null) continue;
      final rawIdentity = (source.batchId, sourceRaw);
      rawCounts[rawIdentity] = (rawCounts[rawIdentity] ?? 0) + 1;
      if (evidence['recordNumberIsReliable'] != true || raw != sourceRaw) {
        continue;
      }
      candidates
          .putIfAbsent(record, () => {})
          .putIfAbsent(source.batchId, () => [])
          .add((number, sourceRaw));
    }
  }
  return {
    for (final record in candidates.entries)
      record.key: Map.unmodifiable({
        for (final batch in record.value.entries)
          if (batch.value.length == 1 &&
              slots[(batch.key, batch.value.single.$1)] == 1 &&
              rawCounts[(batch.key, batch.value.single.$2)] == 1)
            batch.key: batch.value.single.$1,
      }),
  };
}

class _ArchiveEvent {
  _ArchiveEvent(
    this.record, {
    this.side,
    this.matchingBusLabels,
    this.balanceDisplay = const ShanghaiBalanceDisplay(),
    this.verifiedRole,
  });
  final ArchiveHistoryRecord record;
  final String? side;
  final Map<(String, String), String>? matchingBusLabels;
  final ShanghaiBalanceDisplay balanceDisplay;
  final JourneyEventRole? verifiedRole;
  Map<String, dynamic> get fields => record.fields;
  bool get entry => side == 'entry';
  bool get rail => record.kind == ArchiveRecordKind.rail;
  bool get transaction => record.kind == ArchiveRecordKind.transaction;
  String get timeKey => side == null ? 'time' : '${side}Time';
  int? get epoch => archiveRecordEpoch(fields, timeKey);

  bool get _staleRailExit {
    if (!rail || side != 'exit') return false;
    if (fields['status'] == 1) return true;
    final start = archiveRecordEpoch(fields, 'entryTime');
    return archiveExitPredatesEntry(start, epoch);
  }

  String? text(String key) {
    final value = fields[key];
    return value == null || value == '' ? null : value.toString();
  }

  String? capturedDisplay(String key) =>
      record.capturedDisplay(key, side: side) ??
      matchingBusLabels?[(side, key)];

  /// Journey headings and record details share the captured accepting city.
  /// Application records use their own entry/exit side, never the station
  /// mapping's owner city or a shared name from the other endpoint.
  String? get acceptingCityName =>
      capturedDisplay('cityName') ??
      text(side == null ? 'cityName' : '${side}CityName');

  late final TUnionTripRecord? process =
      record.kind != ArchiveRecordKind.process
      ? null
      : _processFromFields(fields, context: record.context);

  late final TUnionTripRecord? matchedProcess = _matchedProcess();

  TUnionTripRecord? _matchedProcess() {
    final matched = fields['matchedProcess'];
    return matched is Map<String, dynamic>
        ? _processFromFields(matched, context: record.context)
        : null;
  }

  int? get railAppTypeCode => mode != TripModeFilter.rail
      ? null
      : rail
      ? 0x01
      : (process ?? matchedProcess)?.appTypeCode ??
            switch (fields['appTypeName'] ?? fields['appTypeCode']) {
              '城际铁路' || 0x0A => 0x0A,
              '市郊铁路' || 0x0E => 0x0E,
              '城市轨道交通' || 0x01 => 0x01,
              _ => null,
            };

  late final TripModeFilter mode = _mode();

  TripModeFilter _mode() {
    if (record.isTunionRecharge) return TripModeFilter.other;
    if (rail) return TripModeFilter.rail;
    if (record.kind == ArchiveRecordKind.bus) return TripModeFilter.bus;
    final cycle = process ?? matchedProcess;
    if (cycle != null && isTunionBusCycle(cycle)) return TripModeFilter.bus;
    final matched = fields['matchedProcess'];
    final appType =
        fields['appTypeCode'] ??
        (matched is Map ? matched['appTypeCode'] : null);
    return switch (fields['appTypeName'] ?? appType) {
      '城市轨道交通' || '城际铁路' || '市郊铁路' || 1 || 0x0A || 0x0E => TripModeFilter.rail,
      '公共汽电车' || 2 => TripModeFilter.bus,
      _ => switch (fields['stationType']) {
        '公交' || 'BRT' || '公共汽电车' || 'bus' || 'brt' => TripModeFilter.bus,
        '地铁' ||
        '轨道' ||
        '轨道交通' ||
        '城市轨道交通' ||
        '城际铁路' ||
        '市郊铁路' ||
        'metro' ||
        'rail' ||
        'intercity_rail' => TripModeFilter.rail,
        _ => TripModeFilter.other,
      },
    };
  }

  TripCardPresentation<ArchiveRecordKind> present(
    void Function(ArchiveHistoryRecord)? onDiagnostics, {
    String? linkedApplicationId,
    Map<String, int> processPositions = const {},
  }) {
    final details = info;
    return TripCardPresentation(
      info: details,
      source: record.kind,
      mode: mode,
      dateText: dateText,
      remote: remote,
      onDiagnostics: onDiagnostics == null ? null : () => onDiagnostics(record),
      journeyEvent: journeyEvent(
        details,
        linkedApplicationId: linkedApplicationId,
        processPositions: processPositions,
      ),
    );
  }

  JourneyEvent<TripEntryInfo> journeyEvent(
    TripEntryInfo details, {
    String? linkedApplicationId,
    Map<String, int> processPositions = const {},
  }) {
    final clock = _archiveClock(fields, timeKey, record.context);
    final application = rail || record.kind == ArchiveRecordKind.bus;
    final staleExit = _staleRailExit;
    final facility = details.facility;
    final JourneyEventRole role;
    if (record.isTunionRecharge) {
      role = JourneyEventRole.unknown;
    } else if (facility != null) {
      role = JourneyEventRole.single;
    } else if (application) {
      role = side == null || epoch == null || staleExit
          ? JourneyEventRole.unknown
          : entry
          ? JourneyEventRole.entry
          : JourneyEventRole.exit;
    } else if (transaction) {
      role =
          _archiveStatusRole(text('rideStatusName'), mode) ??
          _archiveProcessRole(matchedProcess, mode) ??
          (fields['isEntry'] == true
              ? JourneyEventRole.entry
              : mode == TripModeFilter.bus && fields['consume'] == true
              ? JourneyEventRole.single
              : verifiedRole ?? JourneyEventRole.unknown);
    } else {
      role = _archiveProcessRole(process, mode) ?? JourneyEventRole.unknown;
    }
    final capturedStation = capturedDisplay('station');
    final intercity = (process ?? matchedProcess)?.appTypeCode == 0x0A;
    final rawStation =
        capturedStation ??
        (side == null
            ? text('stationLabel') ??
                  (intercity ? process?.lineStationCode : process?.stationCode)
            : text('${side}StationName') ??
                  text('${side}Station${rail ? 'Id' : 'Code'}'));
    final station = mode == TripModeFilter.bus
        ? _archiveBusStation(
            rawStation,
            rawHex:
                capturedStation == null &&
                record.kind == ArchiveRecordKind.bus &&
                text('${side}StationName') == null,
            rawCode:
                capturedStation == null &&
                (record.kind == ArchiveRecordKind.process ||
                    fields['stationConfidence'] != 'exact'),
          )
        : _usefulIdentifier(rawStation);
    final capturedLine = capturedDisplay('line');
    final line =
        (mode == TripModeFilter.bus
            ? formatJourneyBusLine(capturedLine)
            : capturedLine) ??
        (side == null
            ? text('lineLabel') ??
                  text('lineName') ??
                  (intercity ? null : process?.lineCode)
            : text('${side}LineName') ??
                  text('${side}LineLabel') ??
                  text('${side}LineCode'));
    final label = acceptingCityName;
    final seatAmount =
        fields[rail && side != null ? '${side}AmountFen' : 'amountFen'];
    final cycle = process;
    final isSeatConsume = transaction
        ? fields['consume'] == true
        : cycle != null
        ? cycle.isConsume
        : rail
        ? side != null && seatAmount is int && seatAmount > 0
        : record.kind == ArchiveRecordKind.bus && side == 'exit';
    return JourneyEvent(
      payload: details,
      mode: mode,
      role: role,
      endpoint: JourneyEndpoint(
        line: record.isTunionRecharge
            ? null
            : facility?.nameLabel ?? _usefulIdentifier(line),
        station: record.isTunionRecharge || facility != null ? null : station,
        time: clock.time,
        timeText: clock.text,
        locationCityCode: _mappedCityCode(capturedDisplay('locationCityCode')),
        locationCityLabel:
            _mappedCityCode(capturedDisplay('locationCityCode')) == null
            ? null
            : _cityLabel(capturedDisplay('locationCityName')),
      ),
      scopeKey: _archiveScope(record, clock.scope),
      sourceIds: {
        for (final source in record.sources)
          if (source.batchId.trim().isNotEmpty) source.batchId,
      },
      cityCode: _usefulIdentifier(city),
      cityLabel: label != null && label.length > 1 && label.endsWith('市')
          ? label.substring(0, label.length - 1)
          : label,
      sequence: transaction && fields['sequence'] is int
          ? fields['sequence'] as int
          : null,
      railAppTypeCode: railAppTypeCode,
      processPositions: record.kind == ArchiveRecordKind.process || transaction
          ? processPositions
          : const {},
      applicationRecordId:
          application && side != null && epoch != null && !staleExit
          ? _archiveApplicationId(record)
          : linkedApplicationId,
      evidenceSource: switch (record.kind) {
        ArchiveRecordKind.transaction => JourneyEvidenceSource.transaction,
        ArchiveRecordKind.process => JourneyEvidenceSource.cycle,
        ArchiveRecordKind.rail ||
        ArchiveRecordKind.bus => JourneyEvidenceSource.application,
      },
      amountText: details.amountText,
      balanceAfterText: journeyBalanceAfterText,
      confirmedBalanceFen: journeyBalanceAfterText == null
          ? null
          : archiveRecordBalanceFen(record),
      walletDeltaFen: _walletDeltaFen,
      processBalance: processBalanceEvidence(processPositions),
      seatLabel: mode == TripModeFilter.rail
          ? journeySeatLabel(
              line: _usefulIdentifier(line),
              amountFen: seatAmount is int ? seatAmount : null,
              isConsume: isSeatConsume,
              currencyCode: record.context.currencyCode,
            )
          : null,
    );
  }

  int? get _walletDeltaFen {
    final amount = fields['amountFen'];
    if (!transaction ||
        journeyBalanceAfterText == null ||
        fields['balanceAfterIsRecorded'] != false ||
        record.sources.isEmpty ||
        record.sources.any(
          (source) =>
              source.capturedParseVersion < kWalletAnchoredBalanceParseVersion,
        ) ||
        record.context.currencyCode != 'CNY' ||
        record.context.minorUnitDigits != 2 ||
        amount is! int ||
        amount < 0) {
      return null;
    }
    if (record.isTunionRecharge) return amount;
    return fields['consume'] == true ? -amount : null;
  }

  JourneyProcessBalanceEvidence? processBalanceEvidence(
    Map<String, int> positions,
  ) {
    final cycle = process ?? (transaction ? matchedProcess : null);
    final observation = record.context.extensions['balanceInterpretation'];
    final hasInterpretation = record.context.extensions.containsKey(
      'balanceInterpretation',
    );
    final directInterpretation =
        !hasInterpretation ||
        (observation is Map<String, dynamic> &&
            BalanceInterpretation.fromJson(observation).semantics ==
                BalanceSemantics.direct);
    if (cycle == null ||
        positions.isEmpty ||
        record.context.currencyCode != 'CNY' ||
        record.context.minorUnitDigits != 2 ||
        !directInterpretation) {
      return null;
    }
    return JourneyProcessBalanceEvidence(
      recordedFen: cycle.balanceFen,
      amountFen: cycle.amountFen,
      currencyCode: record.context.currencyCode,
      currencySymbol: '¥ ',
      positions: Map.unmodifiable(positions),
      balanceOffsetFen: balanceDisplay.offsetFen,
    );
  }

  String? get city => text(side == null ? 'cityCode' : '${side}CityCode');
  bool get remote => isRemoteCardUse(record.cardCityCode, city);

  String? _capturedCivil(String key) {
    final captured = fields['capturedTimes'];
    final representation = captured is Map ? captured[key] : null;
    final civil = representation is Map ? representation['civil'] : null;
    return civil is String &&
            RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}').hasMatch(civil)
        ? civil
        : null;
  }

  String? timeText(String key) {
    final value = archiveRecordEpoch(fields, key);
    if (value == null) return null;
    if (_capturedCivil(key) case final civil?) {
      return '${civil.replaceFirst('T', ' ')}（卡内时间，时区未经核实）';
    }
    return archiveTimeText(value, record.context);
  }

  String get dateText {
    // The UTC explanation for a stored epoch is not a card calendar date.
    if (epoch == null) return '日期未知';
    final time = record.context.timeZoneOffsetMinutes == null
        ? _capturedCivil(timeKey)
        : timeText(timeKey);
    return time == null
        ? '日期未知'
        : RegExp(r'^\d{4}-\d{2}-\d{2}').stringMatch(time) ?? '日期未知';
  }

  String? amount(String key, {bool debit = false}) {
    final projected =
        record.kind == ArchiveRecordKind.process && key == 'amountFen'
        ? verifiedArchivedCycleMoney(fields, record.context)?.amountFen
        : null;
    final value = projected ?? fields[key];
    if (value is! int) return null;
    final displayed = key == 'entryBalanceFen'
        ? balanceDisplay.balanceFen(value)!
        : value;
    final sign = record.isTunionRecharge && key == 'amountFen' && value >= 0
        ? '+'
        : debit && value > 0
        ? '-'
        : '';
    return '$sign${record.context.formatAmount(displayed)}';
  }

  String? get recordBalanceText {
    final balance = balanceDisplay.balanceFen(archiveRecordBalanceFen(record));
    return balance == null ? null : record.context.formatAmount(balance);
  }

  String? get journeyBalanceAfterText {
    if (!transaction || archiveRecordBalanceIsRecorded(record)) return null;
    final version = record.sources.isEmpty
        ? 1
        : record.sources.first.capturedParseVersion;
    // v8 missing provenance remains compatible in legacy detail text, but is
    // insufficient to claim a reliable post-journey balance in the summary.
    if (version >= kWalletAnchoredBalanceParseVersion &&
        fields['balanceAfterIsRecorded'] != false) {
      return null;
    }
    return recordBalanceText;
  }

  // A captured side can serve as a presentation, a matching witness and a
  // restored source. Its immutable display fields are identical in all three.
  late final TripEntryInfo info = _buildInfo();

  TripEntryInfo _buildInfo() {
    final cycle = process;
    final isConsume = transaction
        ? fields['consume'] == true
        : cycle != null
        ? cycle.isConsume && cycle.amountFen > 0
        : !entry && !_staleRailExit;
    final amountKey = side == null || !rail ? 'amountFen' : '${side}AmountFen';
    final balance = transaction || cycle != null
        ? recordBalanceText
        : rail && entry
        ? amount('entryBalanceFen')
        : null;
    final balanceLabel = transaction || cycle != null
        ? (archiveRecordBalanceIsRecorded(record) ? '记录余额' : '交易后余额')
        : '余额';
    final station =
        capturedDisplay('station') ??
        text(side == null ? 'stationLabel' : '${side}StationName') ??
        (side == null ? null : text('${side}Station${rail ? 'Id' : 'Code'}'));
    final status = transaction
        ? text('rideStatusName') ?? text('typeName') ?? '其他'
        : cycle != null
        ? cycle.statusShortName ?? cycle.typeName
        : record.kind == ArchiveRecordKind.process
        ? '未知过程记录'
        : side != null
        ? (rail ? (entry ? '进站' : '出站') : (entry ? '上车' : '下车'))
        : rail
        ? TransitRecord(statusCode: fields['status'] as int).statusName
        : BusTransitRecord(statusCode: fields['status'] as int).statusName;
    final source = switch (record.kind) {
      ArchiveRecordKind.transaction => '0x18 交易明细',
      ArchiveRecordKind.process => '0x1E 过程记录',
      ArchiveRecordKind.rail => '0x1A 轨道记录',
      ArchiveRecordKind.bus => '0x1A 公交记录',
    };
    final batchCount = record.sources.map((s) => s.batchId).toSet().length;
    return TripEntryInfo(
      sourceLabel: source,
      facility: switch (record.kind) {
        ArchiveRecordKind.transaction => archiveTransactionFacility(record),
        ArchiveRecordKind.process when cycle != null => facilityForBusCycle(
          cycle,
        ),
        ArchiveRecordKind.bus when side != null && epoch != null =>
          TuTransitFacility.fromBusLine(city, text('${side}LineCode')),
        _ => null,
      },
      title: record.isTunionRecharge
          ? '充值'
          : [
              status,
              ?station,
              if (transaction) '序号 ${fields['sequence']}',
            ].join(' · '),
      line: record.isTunionRecharge
          ? null
          : capturedDisplay('line') ??
                text('lineLabel') ??
                text('lineName') ??
                (side == null ? null : text('${side}LineCode')),
      timeText: timeText(timeKey),
      amountText: record.kind == ArchiveRecordKind.bus && entry
          ? null
          : amount(amountKey, debit: isConsume),
      isConsume: !record.isTunionRecharge && isConsume,
      isRecharge: record.isTunionRecharge,
      subText:
          record.kind == ArchiveRecordKind.bus &&
              !entry &&
              fields['mileage'] != null
          ? '里程 ${fields['mileage']} 站'
          : balance == null || (side != null && !entry)
          ? null
          : '$balanceLabel $balance',
      category: record.isTunionRecharge
          ? null
          : text('appTypeName') ??
                cycle?.appTypeLabel ??
                (mode == TripModeFilter.other ? null : tripModeLabels[mode]),
      badges: record.isTunionRecharge
          ? const []
          : [
              if (fields['stationConfidence'] == 'ambiguous') '站名歧义',
              if (fields['stationConfidence'] == 'unmatched' ||
                  fields['stationConfidence'] == 'probable')
                '未匹配',
              if (fields['stationConfidence'] == 'unavailable') '参考数据不可用',
            ],
      related:
          '已保存于 $batchCount 个批次'
          '${fields['matchedProcess'] is Map ? ' · 保存时已关联 0x1E 过程记录' : ''}',
      remoteCityText: remote ? '${acceptingCityName ?? '未知城市'}（$city）' : null,
      rawHex: text('rawHex'),
      fields: detailFields(cycle),
    );
  }

  List<(String, String)> detailFields(TUnionTripRecord? cycle) => [
    if (cycle != null && text('appTypeName') == null)
      ('应用分类', cycle.appTypeName),
    if (text('rideStatusSource') case final source?)
      (
        '进出站依据',
        source == 'shanghai-cu-ledger-inference' ? '按上海本地轨道账本推断' : source,
      ),
    if (cycle != null) ('过程类型', cycle.typeName),
    if (rail)
      ('交易状态', TransitRecord(statusCode: fields['status'] as int).statusName),
    if (record.kind == ArchiveRecordKind.bus)
      (
        '交易状态',
        BusTransitRecord(statusCode: fields['status'] as int).statusName,
      ),
    for (final field in const {
      'typeName': '交易类型',
      'sequence': '交易序号',
      'stationLabel': '站点',
      'lineLabel': '线路',
      'lineName': '线路',
      'terminalId': '终端编号',
      'cityName': '城市',
      'cityCode': '城市代码',
      'appTypeName': '应用分类',
      'entryCityCode': '进入城市',
      'exitCityCode': '离开城市',
      'entryStationName': '进入站点',
      'exitStationName': '离开站点',
      'entryStationId': '进闸站点（原始）',
      'exitStationId': '出闸站点（原始）',
      'entryStationCode': '上车站（原始）',
      'exitStationCode': '下车站（原始）',
      'entryLineCode': '进入线路（原始）',
      'exitLineCode': '离开线路（原始）',
      'entryOperatorCode': '上车运营码',
      'exitOperatorCode': '下车运营码',
      'entryTerminalId': '进入终端',
      'exitTerminalId': '离开终端',
      'lineStationCode': '线路站点字段（原始）',
      'acquirerId': '受理方标识',
    }.entries)
      if (text(field.key) case final value?) (field.value, value),
    for (final field in const {
      'time': '交易时间',
      'entryTime': '进入时间',
      'exitTime': '离开时间',
    }.entries)
      if (timeText(field.key) case final value?) (field.value, value),
    for (final field in const {
      'amountFen': '金额',
      'entryBalanceFen': '进站时余额',
      'entryAmountFen': '进入时金额',
      'exitAmountFen': '离开时金额',
      'transactionAmountFen': '交易金额',
      'annotateAmountFen': '标注金额',
    }.entries)
      if (amount(
            field.key,
            debit:
                transaction &&
                fields['consume'] == true &&
                field.key == 'amountFen',
          )
          case final value?)
        (field.value, value),
    if (recordBalanceText case final balance?)
      (archiveRecordBalanceIsRecorded(record) ? '记录余额' : '交易后余额', balance),
    if (fields['mileage'] case final int mileage) ('里程', '$mileage 站'),
    if (fields['directionCode'] case final int direction)
      (
        '方向',
        BusTransitRecord(statusCode: 0, directionCode: direction).directionName,
      ),
    ('币种', record.context.currencyCode ?? '未知'),
    if (record.context.systemId case final system?) ('卡片系统', system),
    if (record.context.applicationId case final application?)
      ('卡片应用', application),
  ];
}

final _archiveApplicationIds = Expando<String>('archive-journey-record');
var _nextArchiveApplicationId = 0;
String _archiveApplicationId(ArchiveHistoryRecord record) =>
    _archiveApplicationIds[record] ??= 'archive:${_nextArchiveApplicationId++}';

JourneyEventRole? _archiveStatusRole(String? status, TripModeFilter mode) =>
    switch (status) {
      '进站' || '进闸' || '上车' => JourneyEventRole.entry,
      '出站' || '出闸' || '下车' => JourneyEventRole.exit,
      '单次消费' =>
        mode == TripModeFilter.bus
            ? JourneyEventRole.single
            : JourneyEventRole.unknown,
      '补票' =>
        mode == TripModeFilter.rail
            ? JourneyEventRole.fareAdjustment
            : JourneyEventRole.unknown,
      '充值' => JourneyEventRole.unknown,
      _ => null,
    };

JourneyEventRole? _archiveProcessRole(
  TUnionTripRecord? process,
  TripModeFilter mode,
) => process == null
    ? null
    : switch (process.journeyTypeCode) {
        1 || 3 => JourneyEventRole.entry,
        2 || 4 => JourneyEventRole.exit,
        7 ||
        8 when mode == TripModeFilter.rail => JourneyEventRole.fareAdjustment,
        5 || 6 when mode == TripModeFilter.bus => JourneyEventRole.single,
        _ => JourneyEventRole.unknown,
      };

String? _usefulIdentifier(String? value) {
  final text = value?.trim();
  return text == null || text.isEmpty || RegExp(r'^0+$|^[Ff]+$').hasMatch(text)
      ? null
      : text;
}

String? _archiveBusStation(
  String? value, {
  bool rawHex = false,
  bool rawCode = false,
}) {
  final text = _usefulIdentifier(value);
  if (text == null) return null;
  final ordinal = RegExp(r'^第(\d+)站$').firstMatch(text);
  if (ordinal != null) {
    final number = int.tryParse(ordinal.group(1)!);
    return number == null || number == 0 ? null : '站点$number';
  }
  if (rawHex && RegExp(r'^[0-9A-Fa-f]{1,2}$').hasMatch(text)) {
    return '站点${int.parse(text, radix: 16)}';
  }
  return rawCode && RegExp(r'^[0-9A-Fa-f]+$').hasMatch(text) ? '站点$text' : text;
}

String? _archiveScope(ArchiveHistoryRecord record, String? clockScope) {
  final context = record.context;
  final system = _text(
    archiveJourneySystemId(
      context,
      shanghaiRecharge: record.isShanghaiWalletRecharge,
    ),
  )?.trim();
  final application = _text(context.applicationId)?.trim();
  final currency = _text(context.currencyCode)?.trim();
  final basis = _text(context.clockBasis)?.trim();
  final digits = context.minorUnitDigits;
  final offset = context.timeZoneOffsetMinutes;
  if ([
        system,
        application,
        currency,
        basis,
        clockScope,
      ].any((value) => value == null || value.isEmpty) ||
      digits == null ||
      digits < 0 ||
      digits > 9 ||
      (offset != null && (offset < -1440 || offset > 1440))) {
    return null;
  }
  return jsonEncode([
    'archive',
    system,
    application,
    currency,
    digits,
    basis,
    context.timeZoneOffsetMinutes,
    clockScope,
  ]);
}

typedef _ArchiveClock = ({DateTime? time, String? text, String? scope});

final _clockOffsetSuffix = RegExp(r'[+-]\d{2}:\d{2}$');

_ArchiveClock _archiveClock(
  Map<String, dynamic> fields,
  String key,
  ArchiveContext context,
) {
  final epoch = fields[key];
  final captured = fields['capturedTimes'];
  final representation = captured is Map ? captured[key] : null;
  if (epoch == 0 && archiveRecordEpoch(fields, key) == null) {
    return (time: null, text: null, scope: null);
  }
  final civil = representation is Map ? representation['civil'] : null;
  if (civil is String) {
    // A verified explicit offset establishes the displayed local day. It
    // does not grant matching scope to otherwise unrelated observations.
    if (civil.length >= 25 &&
        _clockOffsetSuffix.hasMatch(civil) &&
        readCapturedArchiveTime(representation, epoch) != null) {
      final wall = DateTime.parse('${civil.substring(0, civil.length - 6)}Z');
      return (time: wall, text: _archiveClockText(wall), scope: null);
    }
    final match = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?(Z)?$',
    ).firstMatch(civil);
    if (match != null) {
      final explicitUtc = match.group(8) != null;
      final basis = representation['basis'];
      final utcFlag = representation['isUtc'];
      final claimedUtc = basis == 'utc' || utcFlag == true;
      final claimedLocal =
          basis == 'parser-local-unverified' || utcFlag == false;
      if ((explicitUtc && claimedLocal) || (claimedUtc && claimedLocal)) {
        return (time: null, text: civil, scope: null);
      }
      final parts = [for (var i = 1; i <= 6; i++) int.parse(match.group(i)!)];
      final fraction = (match.group(7) ?? '').padRight(6, '0');
      // UTC is only a stable calendar-arithmetic coordinate for unknown civil
      // clocks. It does not assign UTC to the card: the scope isolates those
      // values and the detail text retains its unverified-timezone warning.
      final value = DateTime.utc(
        parts[0],
        parts[1],
        parts[2],
        parts[3],
        parts[4],
        parts[5],
        int.parse(fraction.substring(0, 3)),
        int.parse(fraction.substring(3)),
      );
      final actual = [
        value.year,
        value.month,
        value.day,
        value.hour,
        value.minute,
        value.second,
      ];
      if (List.generate(
        6,
        (i) => parts[i] == actual[i],
      ).every((same) => same)) {
        final utc = explicitUtc || claimedUtc;
        return (
          time: value,
          text: _archiveClockText(value),
          scope: jsonEncode([
            utc ? 'captured-utc' : 'captured-civil',
            representation['basis'],
            representation['isUtc'],
            representation['conversionOffsetMinutes'],
          ]),
        );
      }
    }
    return (time: null, text: civil, scope: null);
  }
  if (epoch is! int) return (time: null, text: null, scope: null);
  final offset = context.timeZoneOffsetMinutes;
  if (epoch < -8640000000000000 ||
      epoch > 8640000000000000 ||
      (offset != null && (offset < -1440 || offset > 1440))) {
    return (time: null, text: '$epoch 毫秒（原始时间）', scope: null);
  }
  if (offset == null) {
    return (time: null, text: archiveTimeText(epoch, context), scope: null);
  }
  final shifted = epoch + offset * 60000;
  if (shifted < -8640000000000000 || shifted > 8640000000000000) {
    return (time: null, text: '$epoch 毫秒（原始时间）', scope: null);
  }
  // The endpoint also provides the card's display date, so fixed-offset times
  // use the same clock-face coordinate as their displayed hours and minutes.
  final value = DateTime.fromMillisecondsSinceEpoch(shifted, isUtc: true);
  return (
    time: value,
    text: _archiveClockText(value),
    scope: 'captured-offset:$offset',
  );
}

String _archiveClockText(DateTime value) =>
    '${value.hour.toString().padLeft(2, '0')}:'
    '${value.minute.toString().padLeft(2, '0')}:'
    '${value.second.toString().padLeft(2, '0')}';

// Display metadata identifies the native station-map owner. It never changes
// the raw acquirer city used for matching or the remote-card-use indicator.
String? _mappedCityCode(String? value) {
  final code = value?.trim();
  return code != null &&
          RegExp(r'^[0-9]{4}$').hasMatch(code) &&
          code != '0000' &&
          code != '9999'
      ? code
      : null;
}

String? _cityLabel(String? value) =>
    value != null && value.length > 1 && value.endsWith('市')
    ? value.substring(0, value.length - 1)
    : value;
