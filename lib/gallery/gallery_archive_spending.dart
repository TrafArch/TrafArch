import '../features/archive/application/archive_history.dart';
import '../features/archive/application/archive_records_json.dart'
    show archiveEntryTypes, archiveFacilityDebitType, archiveFieldDebit;
import '../features/archive/application/cu_archive_projection.dart';
import '../features/archive/data/tu_reader_backup.dart' show tuReaderText;
import '../features/archive/domain/captured_archive_time.dart';
import '../features/archive/presentation/archive_trip_presenter.dart';
import '../features/archive/presentation/shanghai_archive_mirrored_records.dart';
import '../features/reference_data/data/city_union_lookup_rules.dart';
import '../features/trips/cu_trip_presenter.dart';
import '../features/trips/local_card_trip_presenter.dart';
import '../features/trips/trip_filters.dart';
import '../protocols/transit/local/cards/macau_pass_card.dart';
import 'gallery_data.dart';
import 'gallery_spending.dart';

/// A detail view keeps the interpreted debits for its current immutable
/// history and journey list. A merge or fresh capture replaces these inputs.
class GalleryArchiveSpendingCache {
  ArchiveHistoryResult? _history;
  List<GalleryRecord>? _ledger;
  GallerySpendingSummary? _all;
  GallerySpendingSummary? _selected;

  GallerySpendingSummary summary(
    ArchiveHistoryResult history,
    List<GalleryRecord> ledger,
    GallerySpendingSelection selection,
  ) {
    if (!identical(history, _history) || !identical(ledger, _ledger)) {
      final hasTuProjection = ledger.any(
        (trip) => trip.containsKey('independentTuFares'),
      );
      final all = projectGalleryArchiveSpending(
        history,
        adjustedRides: hasTuProjection
            ? [
                for (final trip in ledger)
                  if (trip['adjustedRideSources']
                      case final Set<(String, String)> sources)
                    sources,
              ]
            : null,
        repeatedTransactionSources: ledger.isEmpty
            ? null
            : {
                for (final trip in ledger)
                  ...?(trip['repeatedTransactionSources']
                      as Set<(String, String)>?),
              },
        independentTuFares: hasTuProjection
            ? [
                for (final trip in ledger)
                  ...?(trip['independentTuFares'] as List<ArchiveJourneyFare>?),
              ]
            : null,
        mergedTuReaderIndexes: {
          for (final trip in ledger)
            ...?(trip['mergedTuReaderIndexes'] as List<int>?),
        },
      );
      _history = history;
      _ledger = ledger;
      _all = all;
      _selected = null;
    }
    if (!identical(_selected?.selection, selection)) {
      _selected = _all!.inRange(selection);
    }
    return _selected!;
  }
}

GallerySpendingSummary projectGalleryArchiveSpending(
  ArchiveHistoryResult history, {
  GallerySpendingSelection selection = const GallerySpendingSelection.all(),
  Set<int> mergedTuReaderIndexes = const {},
  Set<(String, String)>? repeatedTransactionSources,
  List<Set<(String, String)>>? adjustedRides,
  List<ArchiveJourneyFare>? independentTuFares,
}) {
  final groups = <(String, int), GallerySpendingGroup>{};
  final days = <String, DateTime?>{};
  final currencyPattern = RegExp(r'^[A-Z]{3}$');
  void addDebit(
    int amount,
    String code,
    int digits,
    String? displayTime,
    String kind,
    String title, {
    int? rideId,
  }) {
    if (amount <= 0 || !currencyPattern.hasMatch(code) || code == 'XXX') {
      return;
    }
    final group = groups.putIfAbsent(
      (code, digits),
      () => (
        currency: _currency(code, digits),
        entries: <GallerySpendingEntry>[],
      ),
    );
    final currency = group.currency;
    // Unsupported units still participate in the date-range check. We
    // cannot silently total only the supported part of a mixed period.
    final presentation = <String, dynamic>{
      'kind': kind,
      'title': title,
      if (displayTime?.length == 10) 'isoDate': displayTime,
      if (displayTime != null && displayTime.length >= 16) ...{
        'isoDate': displayTime.substring(0, 10),
        'time': displayTime.substring(11, 16),
      },
      if (currency != null) 'amount': '−${currency.format(amount)}',
    };
    // Only the calendar day is shared. Keep each debit and its original
    // clock separate, including entries with invalid or absent dates.
    final day = presentation['isoDate'];
    final date = day is String
        ? days.putIfAbsent(day, () => galleryRecordedDate(presentation))
        : null;
    if (date == null) presentation.remove('time');
    group.entries.add(
      GallerySpendingEntry(
        presentation,
        date,
        amount,
        group.entries.length,
        rideId: rideId,
      ),
    );
  }

  final needsFares =
      independentTuFares == null &&
      history.records.any(
        (record) =>
            record.fields['rideStatusName'] == '补票' ||
            record.kind == ArchiveRecordKind.process &&
                record.fields['typeCode'] is int ||
            (record.kind == ArchiveRecordKind.rail ||
                    record.kind == ArchiveRecordKind.bus) &&
                record.fields['exitTime'] is int,
      );
  if (needsFares ||
      (repeatedTransactionSources == null && history.batches.length > 1)) {
    final projection = presentArchiveJourneys(
      history.records,
      batches: history.batches,
      cardType: history.card?.cardType,
    );
    repeatedTransactionSources ??= {
      for (final journey in projection.journeys)
        ...projection.repeatedTransactionSources(journey),
    };
    adjustedRides ??= [
      for (final journey in projection.journeys)
        if (journey.startsWithFareAdjustment)
          projection.adjustedRideSources(journey),
    ];
    independentTuFares ??= projection
        .independentFares(history.records)
        .values
        .expand((fares) => fares)
        .toList();
  }
  final rideBySource = <(String, String), int>{
    if (adjustedRides != null)
      for (final (index, sources) in adjustedRides.indexed)
        for (final source in sources) source: index,
  };
  // Only untimed independent fares need this lookup. All observations of
  // the same fare must agree before it enters a particular calendar day.
  late final daysBySource = {
    for (final record in history.records)
      if (record.kind != ArchiveRecordKind.transaction)
        if (archiveDayWithInvalidClock(
              record.fields,
              record.kind == ArchiveRecordKind.process ? 'time' : 'exitTime',
            )
            case final day?)
          for (final source in record.sources)
            (source.batchId, source.path): day,
  };
  for (final fare in independentTuFares ?? const <ArchiveJourneyFare>[]) {
    addDebit(
      fare.amount,
      fare.currency,
      fare.digits,
      fare.time?.toIso8601String() ??
          {
            for (final source in fare.sources)
              daysBySource[(source.batchId, source.path)],
          }.singleOrNull,
      fare.facility ? 'facility' : _spendingKind(fare.mode),
      fare.title,
      rideId: _rideIds(fare.sources, rideBySource).singleOrNull,
    );
  }
  for (final (record, rideId) in _spendingTransactions(
    history,
    repeatedTransactionSources,
    rideBySource,
  )) {
    final fields = record.fields;
    final amount = fields['amountFen'];
    final code = record.context.currencyCode;
    final digits = record.context.minorUnitDigits;
    if (record.isTunionRecharge ||
        fields['consume'] != true ||
        amount is! int ||
        amount <= 0 ||
        code == null ||
        digits == null) {
      continue;
    }
    final facility = archiveTransactionFacility(record);
    if (facility == null &&
        (fields['isEntry'] == true ||
            archiveEntryTypes.contains(fields['rideStatusName']))) {
      continue;
    }
    addDebit(
      amount,
      code,
      digits,
      archiveTransactionCivilTime(record)?.toIso8601String() ??
          archiveDayWithInvalidClock(fields, 'time'),
      facility != null ? 'facility' : _spendingKind(_archiveDebitMode(record)),
      facility?.nameLabel ??
          (fields['stationLabel'] is String
              ? fields['stationLabel'] as String
              : '消费'),
      rideId: rideId,
    );
  }
  final cu = projectCuArchive(history);
  final partition = partitionShanghaiArchiveMirroredRecords(
    history: history,
    cityUnion: cu,
  );
  final repeated = cu.repeatedDebits(
    history.batches,
    mirrored: partition.mirrored.toSet(),
  );
  final cnyTransactions = cu.transactionsInCnyFen(history.batches);
  for (final transaction in partition.independent) {
    final debit = transaction.interpretedAmountFen;
    if (debit == null ||
        debit >= 0 ||
        repeated.contains(transaction) ||
        transaction.qingdaoMetro?.isEntry == true ||
        !cnyTransactions.contains(transaction)) {
      continue;
    }
    final trip = describeCuTrip(transaction);
    addDebit(
      -debit,
      'CNY',
      2,
      trip.journeyEvent?.endpoint.time?.toIso8601String() ??
          transaction.recordedDay,
      _spendingKind(trip.mode),
      transaction.locationLabel,
    );
  }
  for (final row in history.localCardRecords) {
    if (row.cardType == 'macauPass') {
      final record = restoreLocalTripRecord(
        row.fields,
        profile: LocalTripProfile.macau,
      );
      if (record == null) continue;
      final delta = MacauPassCard.amountMinor(record);
      if (delta == null || delta >= 0) continue;
      final trip = describeLocalTrip(
        record,
        currencySymbol: r'MOP$',
        profile: LocalTripProfile.macau,
      );
      addDebit(-delta, 'MOP', 2, trip.info.timeText, 'other', '消费');
      continue;
    }
    final profile = localTripProfileOf(row.fields, cardType: row.cardType);
    if (profile == LocalTripProfile.general ||
        profile == LocalTripProfile.cika ||
        profile == LocalTripProfile.macau) {
      continue;
    }
    final record = restoreLocalTripRecord(row.fields, profile: profile);
    if (record == null ||
        record.balanceDelta >= 0 ||
        !hasLocalWalletAmount(record, profile, row.walletCurrencyCode)) {
      continue;
    }
    final trip = describeLocalTrip(
      record,
      currencySymbol: '¥',
      profile: profile,
    );
    if (trip.info.isRecharge) continue;
    addDebit(
      -record.balanceDelta,
      'CNY',
      2,
      trip.info.timeText,
      _spendingKind(trip.mode),
      record.terminalStation ?? '消费',
    );
  }
  for (final (index, row) in history.importedRecords.indexed) {
    if (mergedTuReaderIndexes.contains(index)) continue;
    if (history.isFieldRecord(index)) {
      final debit = _fieldDebit(row);
      if (debit != null) {
        final title =
            row['station'] ?? row['exit_station'] ?? row['record_type'];
        addDebit(
          debit.amount,
          debit.code,
          debit.digits,
          galleryFieldRecordTime(row),
          debit.kind,
          title is String ? title : '消费',
        );
      }
      continue;
    }
    if (row['tu_reader_wallet_transaction'] != true ||
        row['currency'] != 'CNY') {
      continue;
    }
    final debit = row['tu_reader_amount_fen'];
    if (debit is! int || debit >= 0 || row['record_type'] == '充值') continue;
    addDebit(
      -debit,
      'CNY',
      2,
      galleryFieldRecordTime(row),
      _spendingKind(_tuReaderDebitMode(row)),
      tuReaderText(row['station']) ??
          tuReaderText(row['line']) ??
          tuReaderText(row['record_type']) ??
          '消费',
    );
  }
  return GallerySpendingSummary.fromGroups(groups.values, selection: selection);
}

TripModeFilter _archiveDebitMode(ArchiveHistoryRecord record) {
  final mode = archiveRecordMode(record);
  if (mode != TripModeFilter.other) return mode;
  // Older captures can retain the matched application side without copying
  // its application type into the wallet transaction.
  final source = record.fields['displayApplicationKey'];
  return switch (source is String ? source.split('|').first : null) {
    '1A-bus-false' || '1A-bus-true' => TripModeFilter.bus,
    '1A-rail-false' || '1A-rail-true' => TripModeFilter.rail,
    _ => TripModeFilter.other,
  };
}

TripModeFilter _tuReaderDebitMode(Map<String, dynamic> row) {
  final type = _retainedDebitMode(row['record_type']);
  if (type != TripModeFilter.other || row['tu_reader_protocol'] != 'CU') {
    return type;
  }
  final terminal = row['tu_reader_terminal_hex'] ?? row['terminal'];
  final identity = CityUnionLookupRules.identifyTerminal(
    terminal is String ? terminal : null,
  );
  return switch (CityUnionLookupRules.presentation(identity?.carrier)?.$1) {
    'bus' || 'custom_bus' || 'brt' => TripModeFilter.bus,
    'metro' || 'rail' || 'maglev' || 'tram' => TripModeFilter.rail,
    _ => TripModeFilter.other,
  };
}

TripModeFilter _retainedDebitMode(Object? type) => switch (type) {
  '轨道交通 · 消费' || '地铁' || '轨道' || '轨道交通' || '轨道进出站' => TripModeFilter.rail,
  '公共汽电车 · 消费' ||
  '快速公交（BRT） · 消费' ||
  '公共汽电车' ||
  'BRT' ||
  '公交' ||
  '公交车' ||
  '公交上下车' => TripModeFilter.bus,
  _ => TripModeFilter.other,
};

({int amount, String code, int digits, String kind})? _fieldDebit(
  Map<String, dynamic> row,
) {
  final debit = archiveFieldDebit(row);
  if (debit == null) return null;
  final source = row['source'];
  final type = row['record_type'];
  // Only the TU bus application emits the 1E label "下车". A generic
  // single debit or "出站" carries no equivalent mode guarantee.
  final kind = switch (type) {
    archiveFacilityDebitType => 'facility',
    '下车' when source == 'TU 0x1E' => 'bus',
    _ => _spendingKind(_retainedDebitMode(type)),
  };
  return (
    amount: debit.amount,
    code: debit.code,
    digits: debit.digits,
    kind: kind,
  );
}

Set<int> _rideIds(
  List<ArchiveRecordSource> sources,
  Map<(String, String), int> rideBySource, {
  Set<(String, String)>? excluding,
}) => rideBySource.isEmpty
    ? const {}
    : {
        for (final source in sources)
          if (excluding?.contains((source.batchId, source.path)) != true)
            ?rideBySource[(source.batchId, source.path)],
      };

Iterable<(ArchiveHistoryRecord, int?)> _spendingTransactions(
  ArchiveHistoryResult history,
  Set<(String, String)>? repeated,
  Map<(String, String), int> rideBySource,
) sync* {
  for (final record in history.records) {
    if (record.kind != ArchiveRecordKind.transaction) continue;
    final count = record.occurrenceCount(excluding: repeated);
    final rides = _rideIds(record.sources, rideBySource, excluding: repeated);
    for (var i = 0; i < count; i++) {
      yield (record, rides.elementAtOrNull(i));
    }
  }
}

String _spendingKind(TripModeFilter mode) => switch (mode) {
  TripModeFilter.rail => 'rail',
  TripModeFilter.bus => 'bus',
  TripModeFilter.other => 'other',
};

GalleryCurrency? _currency(String code, int digits) => switch ((code, digits)) {
  ('CNY', 2) => GalleryCurrency.cny,
  ('JPY', 0) => GalleryCurrency.jpy,
  ('HKD', 2) => GalleryCurrency.hkd,
  ('MOP', 2) => GalleryCurrency.mop,
  _ => null,
};
