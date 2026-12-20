import '../features/archive/application/archive_history.dart';
import '../features/archive/application/archive_records_json.dart'
    show archiveExitSupportsFare;
import '../features/archive/application/cu_archive_projection.dart';
import '../features/archive/domain/card_types.dart';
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
      final all = projectGalleryArchiveSpending(
        history,
        repeatedTransactionSources: ledger.isEmpty
            ? null
            : {
                for (final trip in ledger)
                  ...?(trip['repeatedTransactionSources']
                      as Set<(String, String)>?),
              },
        independentTuFares:
            ledger.any((trip) => trip.containsKey('independentTuFares'))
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
  List<ArchiveJourneyFare>? independentTuFares,
}) {
  final currencies = <(String, int)>{};
  final entries = <GallerySpendingEntry>[];
  final days = <String, DateTime?>{};
  final currencyPattern = RegExp(r'^[A-Z]{3}$');
  void addDebit(
    int amount,
    String code,
    int digits,
    String? displayTime,
    String kind,
    String title,
  ) {
    if (amount <= 0 || !currencyPattern.hasMatch(code) || code == 'XXX') {
      return;
    }
    currencies.add((code, digits));
    final currency = _currency(code, digits);
    if (currency == null) return;
    final presentation = <String, dynamic>{
      'kind': kind,
      'title': title,
      if (displayTime?.length == 10) 'isoDate': displayTime,
      if (displayTime != null && displayTime.length >= 16) ...{
        'isoDate': displayTime.substring(0, 10),
        'time': displayTime.substring(11, 16),
      },
      'amount': '−${currency.format(amount)}',
    };
    // Only the calendar day is shared. Keep each debit and its original
    // clock separate, including entries with invalid or absent dates.
    final day = presentation['isoDate'];
    final date = day is String
        ? days.putIfAbsent(day, () => galleryRecordedDate(presentation))
        : null;
    if (date == null) presentation.remove('time');
    entries.add(
      GallerySpendingEntry(presentation, date, amount, entries.length),
    );
  }

  final needsFares =
      independentTuFares == null &&
      history.records.any(
        (record) =>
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
    independentTuFares ??= projection
        .independentFares(history.records)
        .values
        .expand((fares) => fares)
        .toList();
  }
  for (final fare in independentTuFares ?? const <ArchiveJourneyFare>[]) {
    addDebit(
      fare.amount,
      fare.currency,
      fare.digits,
      fare.time?.toIso8601String(),
      fare.facility ? 'facility' : _spendingKind(fare.mode),
      fare.title,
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
    addDebit(
      amount,
      code,
      digits,
      archiveTransactionCivilTime(record)?.toIso8601String(),
      facility != null ? 'facility' : _spendingKind(_archiveDebitMode(record)),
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
  final cnyTransactions = cu.transactionsInCnyFen(history.batches);
  for (final transaction in independent) {
    final debit = transaction.interpretedAmountFen;
    if (debit == null ||
        debit >= 0 ||
        transaction.qingdaoMetro?.isEntry == true ||
        !cnyTransactions.contains(transaction)) {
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
    final profile = localTripProfileOf(row.fields, cardType: row.cardType);
    if (profile == LocalTripProfile.general ||
        profile == LocalTripProfile.cika ||
        profile == LocalTripProfile.macau) {
      continue;
    }
    // Suzhou and TFT have separate monetary and count applications. Use
    // the currency observed on the actual purse, never a companion wallet.
    final record = restoreLocalTripRecord(row.fields, profile: profile);
    if (record == null ||
        record.balanceDelta >= 0 ||
        record.tripDelta != null) {
      continue;
    }
    final debit = switch (profile) {
      LocalTripProfile.lingnan => true,
      LocalTripProfile.shenzhen =>
        record.fileSelector == 0xc4 && record.posType == 0x09,
      LocalTripProfile.wuhan =>
        record.posType == 0x06 || record.posType == 0x09,
      LocalTripProfile.tft => isTftCnyPurseRecord(
        record,
        row.walletCurrencyCode,
      ),
      LocalTripProfile.suxin =>
        row.walletCurrencyCode == 'CNY' &&
            record.directory == 'SUXIN.DDF01' &&
            record.fileSelector == 0xc4 &&
            const {0x06, 0x09, 0x12}.contains(record.posType),
      _ => false,
    };
    if (!debit) continue;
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
    if (history.card?.cardType == CardTypes.importedJson &&
        !row.containsKey('tu_reader_originals') &&
        !row.containsKey('tu_reader_wallet_transaction')) {
      final debit = _fieldDebit(row);
      if (debit != null) {
        final time = row['time'] ?? row['exit_time'] ?? row['entry_time'];
        final title =
            row['station'] ?? row['exit_station'] ?? row['record_type'];
        addDebit(
          debit.amount,
          debit.code,
          debit.digits,
          time is String ? time : null,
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
    final debit = row['tu_reader_amount_fen'] as int?;
    if (debit == null || debit >= 0 || row['record_type'] == '充值') continue;
    addDebit(
      -debit,
      'CNY',
      2,
      row['time'] as String?,
      _spendingKind(_tuReaderDebitMode(row)),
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

/// A field export's signed amount retains its meaning when source and type
/// columns are omitted. Explicit process, balance and count evidence still
/// excludes a row from monetary spending.
({int amount, String code, int digits, String kind})? _fieldDebit(
  Map<String, dynamic> row,
) {
  final code = row['currency'];
  final text = row['amount'];
  if (code is! String || text is! String) return null;
  final source = row['source'];
  final type = row['record_type'];
  final applicationFare =
      (source == 'TU 0x1A' || source == null) &&
      (type == '轨道进出站' ||
          type == '公交上下车' ||
          (type == null && source != null)) &&
      // A field export can omit either clock. If the exit column was
      // selected, only an actual, consistent exit supports a completed fare.
      (!row.containsKey('exit_time') ||
          archiveExitSupportsFare(row['entry_time'], row['exit_time']));
  // The native field exporter only signs a standalone 1E amount for a
  // confirmed debit. Preserve it when the optional type column was omitted.
  final processFare = source == 'TU 0x1E' &&
      (!row.containsKey('record_type') ||
          const {'出站', '下车', '单次消费', '补票'}.contains(type));
  final wallet =
      source is String &&
      RegExp(r'^(?:TU 0x18(?: \+ 0x1[AE])*|CU 0x(?:18|19|1A|06))$')
          .hasMatch(source);
  if (source == 'Suica 090F 历史' ||
      source == localTripSourceLabels[LocalTripSourceFilter.cika] ||
      (source is String &&
          (source.startsWith('TU ') || source.startsWith('CU ')) &&
          !wallet &&
          !processFare &&
          !applicationFare)) {
    return null;
  }
  final operation = type is String ? type.split(' · ').last : null;
  if ((!applicationFare && (type == '轨道进出站' || type == '公交上下车')) ||
      const {'进站', '进闸', '上车', '充值', '充次', '扣次', '过程记录'}.contains(operation) ||
      (operation != null && operation.contains('余额'))) {
    return null;
  }
  final kind = _spendingKind(_retainedDebitMode(type));
  final unit = row['amount_unit'];
  if (unit == '次' || (unit is String && unit.contains('余额'))) return null;
  final match = RegExp(r'^[-−](¥|MOP\$|HK\$)?(\d+)(?:\.(\d+))?$')
      .firstMatch(text);
  if (match == null) return null;
  final symbol = match.group(1);
  if (symbol != null &&
      symbol != const {'CNY': '¥', 'MOP': r'MOP$', 'HKD': r'HK$'}[code]) {
    return null;
  }
  final fraction = match.group(3) ?? '';
  final digits = switch (GalleryCurrency.fromCode(code)) {
    GalleryCurrency.jpy => 0,
    GalleryCurrency.cny || GalleryCurrency.hkd || GalleryCurrency.mop => 2,
    null => fraction.length,
  };
  if (fraction.length > digits) return null;
  if (unit is String &&
      unit.startsWith('10^-') &&
      unit != '10^-$digits $code') {
    return null;
  }
  final amount = int.tryParse(
    '${match.group(2)}${fraction.padRight(digits, '0')}',
  );
  if (amount == null || amount <= 0) return null;
  return (amount: amount, code: code, digits: digits, kind: kind);
}

Iterable<ArchiveHistoryRecord> _spendingTransactions(
  ArchiveHistoryResult history,
  Set<(String, String)>? repeated,
) sync* {
  for (final record in history.records) {
    if (record.kind != ArchiveRecordKind.transaction) continue;
    if (record.sources.isEmpty) {
      yield record;
      continue;
    }
    if (record.sources.length == 1) {
      final source = record.sources.single;
      if (repeated == null ||
          repeated.isEmpty ||
          !repeated.contains((source.batchId, source.path))) {
        yield record;
      }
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
