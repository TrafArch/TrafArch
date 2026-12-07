import '../features/archive/application/archive_history.dart';
import '../features/archive/application/cu_archive_projection.dart';
import '../features/archive/presentation/archive_trip_presenter.dart';
import '../features/archive/presentation/shanghai_archive_mirrored_records.dart';
import '../features/trips/cu_trip_presenter.dart';
import '../features/trips/local_card_trip_presenter.dart';
import '../protocols/transit/local/cards/macau_pass_card.dart';
import '../protocols/transit/local/local_card_models.dart'
    show ApduRecord, TripFile;
import '../features/trips/trip_filters.dart';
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
      final all = projectGalleryArchiveSpending(
        history,
        repeatedTransactionSources: ledger.isEmpty
            ? null
            : {
                for (final trip in ledger)
                  ...?(trip['repeatedTransactionSources']
                      as Set<(String, String)>?),
              },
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
}) {
  final currencies = <(String, int)>{};
  final entries = <GallerySpendingEntry>[];
  void addDebit(
    int amount,
    String code,
    int digits,
    String? displayTime,
    String kind,
    String title,
  ) {
    if (amount <= 0 || !RegExp(r'^[A-Z]{3}$').hasMatch(code) || code == 'XXX') {
      return;
    }
    currencies.add((code, digits));
    final currency = _currency(code, digits);
    if (currency == null) return;
    final presentation = <String, dynamic>{
      'kind': kind,
      'title': title,
      if (displayTime != null && displayTime.length >= 16) ...{
        'isoDate': displayTime.substring(0, 10),
        'time': displayTime.substring(11, 16),
      },
      'amount': '−${currency.format(amount)}',
    };
    final date = galleryRecordedDate(presentation);
    if (date == null) presentation.remove('time');
    entries.add(
      GallerySpendingEntry(presentation, date, amount, entries.length),
    );
  }

  for (final record in _spendingTransactions(
    history,
    repeatedTransactionSources,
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
    if (fields['isEntry'] == true && facility == null) continue;
    final times = fields['capturedTimes'];
    final capturedTime = times is Map ? times['time'] : null;
    final civil = capturedTime is Map ? capturedTime['civil'] : null;
    final timestamp = fields['time'];
    final offset = record.context.timeZoneOffsetMinutes;
    final String? displayTime;
    if (civil is String &&
        RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?$').hasMatch(civil)) {
      displayTime = civil;
    } else if (timestamp is int &&
        timestamp != 0 &&
        offset != null &&
        offset.abs() <= 1440 &&
        timestamp >= -8640000000000000 + 86400000 &&
        timestamp <= 8640000000000000 - 86400000) {
      final time = DateTime.fromMillisecondsSinceEpoch(
        timestamp + offset * 60000,
        isUtc: true,
      );
      displayTime = time.year > 0 && time.year <= 9999
          ? time.toIso8601String()
          : null;
    } else {
      displayTime = null;
    }
    addDebit(
      amount,
      code,
      digits,
      displayTime,
      facility != null ? 'facility' : _spendingKind(archiveRecordMode(record)),
      facility?.nameLabel ??
          (fields['stationLabel'] is String
              ? fields['stationLabel'] as String
              : '消费'),
    );
  }
  final cu = projectCuArchive(history);
  final independent = partitionShanghaiArchiveMirroredRecords(
    history: history,
    cityUnion: cu,
  ).independent;
  final contexts = {
    for (final batch in history.batches)
      batch.id: batch.decoded.snapshot?.context,
  };
  for (final transaction in independent) {
    final debit = transaction.interpretedAmountFen;
    final sources = cu.sources[transaction];
    if (debit == null ||
        debit >= 0 ||
        transaction.qingdaoMetro?.isEntry == true ||
        sources == null ||
        sources.isEmpty ||
        !sources.every((source) {
          final context = contexts[source.batchId];
          return context?.currencyCode == 'CNY' &&
              context?.minorUnitDigits == 2;
        })) {
      continue;
    }
    final trip = describeCuTrip(transaction);
    addDebit(
      -debit,
      'CNY',
      2,
      trip.journeyEvent?.endpoint.time?.toIso8601String(),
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
    if (row.walletCurrencyCode != 'CNY' ||
        localTripProfileOf(row.fields, cardType: row.cardType) !=
            LocalTripProfile.tft) {
      continue;
    }
    final record = restoreLocalTripRecord(
      row.fields,
      profile: LocalTripProfile.tft,
    );
    if (record == null ||
        record.balanceDelta >= 0 ||
        record.tripDelta != null ||
        !_isTftPurse(record)) {
      continue;
    }
    final trip = describeLocalTrip(
      record,
      currencySymbol: '¥',
      profile: LocalTripProfile.tft,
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
    if (mergedTuReaderIndexes.contains(index) ||
        row['tu_reader_wallet_transaction'] != true ||
        row['currency'] != 'CNY') {
      continue;
    }
    final debit = row['tu_reader_amount_fen'] as int?;
    if (debit == null || debit >= 0 || row['record_type'] == '充值') continue;
    addDebit(
      -debit,
      'CNY',
      2,
      row['time'] as String?,
      switch (row['record_type']) {
        '公交' => 'bus',
        '地铁' || '轨道' => 'rail',
        _ => 'other',
      },
      (row['station'] ?? row['line'] ?? row['record_type'] ?? '消费') as String,
    );
  }
  final currency = currencies.length == 1
      ? _currency(currencies.single.$1, currencies.single.$2)
      : null;
  return GallerySpendingSummary.fromEntries(
    currency,
    entries,
    selection: selection,
  );
}

Iterable<ArchiveHistoryRecord> _spendingTransactions(
  ArchiveHistoryResult history,
  Set<(String, String)>? repeated,
) sync* {
  if (repeated == null && history.batches.length > 1) {
    final projection = presentArchiveTrips(
      history.records,
      batches: history.batches,
      cardType: history.card?.cardType,
    );
    repeated = {
      for (final journey in projection.journeys)
        ...projection.repeatedTransactionSources(journey),
    };
  }
  for (final record in history.records) {
    if (record.kind != ArchiveRecordKind.transaction) continue;
    if (record.sources.isEmpty) {
      yield record;
      continue;
    }
    // Exact aggregate records may contain two slots in a single capture.
    // Preserve that multiplicity while counting identical rereads only once.
    final byBatch = <String, int>{};
    var count = 0;
    for (final source in record.sources) {
      if (repeated?.contains((source.batchId, source.path)) == true) continue;
      final n = (byBatch[source.batchId] ?? 0) + 1;
      byBatch[source.batchId] = n;
      if (n > count) count = n;
    }
    for (var i = 0; i < count; i++) {
      yield record;
    }
  }
}

bool _isTftPurse(ApduRecord record) {
  if (record.directory != null) return record.directory == 'TFT';
  // Old captures retained the selected directory only in the file/slot label.
  if (record.recordNumber < 1 || record.recordNumber > 31) return false;
  return const [TripFile.metro, TripFile.bus, TripFile.suxinTx].any((file) {
    final sfi = file.sfi.toRadixString(16).padLeft(2, '0').toUpperCase();
    return record.fileSelector == file.p2 &&
        record.label == 'TFT / 0x$sfi #${record.recordNumber}';
  });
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
