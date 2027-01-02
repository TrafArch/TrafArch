import 'dart:convert';

import '../../../protocols/bytes.dart' show formatHexByte;
import '../../../protocols/transit/local/cards/macau_pass_card.dart';
import '../../../protocols/transit/city_union/city_union_models.dart';
import '../../../protocols/transit/tunion/tunion_models.dart';
import '../../../protocols/transit/tunion/tunion_trip_matcher.dart';
import '../data/app_database.dart';
import '../data/tu_reader_backup.dart';
import '../domain/archive_context.dart';
import '../domain/archive_export_options.dart';
import '../domain/captured_archive_time.dart';
import '../domain/captured_cycle_money.dart';
import '../domain/card_name_extension.dart';
import '../presentation/archive_record_presenter.dart';
import '../presentation/archive_trip_presenter.dart';
import '../presentation/shanghai_archive_mirrored_records.dart';
import '../../reference_data/domain/tu_transit_facility.dart';
import '../../transit_analysis/tunion_record_context.dart'
    show facilityForBusCycle;
import '../../trips/local_card_trip_presenter.dart';
import '../../trips/suica_trip_presenter.dart' show suicaHistorySourceLabel;
import 'archive_history.dart';
import 'cu_archive_projection.dart';
import 'suica_archive_projection.dart';
import 'tu_reader_location.dart';

/// A field-limited document contains no hidden restore payload or identifiers.
class ArchiveRecordsDocument {
  ArchiveRecordsDocument({
    required Set<ArchiveExportField> fields,
    required List<Map<String, dynamic>> records,
    required this.exportedAt,
  }) : fields = Set.unmodifiable(fields),
       records = List.unmodifiable(
         records.map(Map<String, dynamic>.unmodifiable),
       );

  static const format = 'trafarch.records';
  static const version = 1;
  static const maximumBytes = 32 * 1024 * 1024;
  final Set<ArchiveExportField> fields;
  final List<Map<String, dynamic>> records;
  final DateTime exportedAt;
}

const archiveEntryTypes = {'进站', '进闸', '上车', '进场'};
const archiveFacilityDebitType = '一票制设施 · 消费';
const _storedEpochBasis = 'stored_epoch_unverified';
const _applicationDayBasis = '卡内日期，进出时间戳仅作核对';
const _applicationExitBasis = '出站按卡内时间，进站时间戳仅作核对';

bool _applicationFareLabel(Object? source, Object? type) =>
    (source == 'TU 0x1A' || source == null) &&
    (type == '轨道进出站' ||
        type == '公交上下车' ||
        (type == archiveFacilityDebitType && source == 'TU 0x1A') ||
        (type == null && source != null));

/// Only a confirmed standalone 1A fare requires its own debit date. An
/// independent boarding event may still use the original entry clock.
bool archiveFieldDebitUsesExitDate(Map<String, dynamic> row) =>
    _applicationFareLabel(row['source'], row['record_type']) &&
    archiveFieldDebit(row) != null;

/// A field export's signed amount retains its meaning when source and type
/// columns are omitted. Explicit process, balance and count evidence still
/// excludes a row from monetary spending.
({int amount, String code, int digits})? archiveFieldDebit(
  Map<String, dynamic> row,
) {
  final code = row['currency'];
  final text = row['amount'];
  if (code is! String || text is! String) return null;
  final source = row['source'];
  final type = row['record_type'];
  final applicationFare =
      _applicationFareLabel(source, type) &&
      // A field export can omit either clock. If the exit column was
      // selected, only an actual, consistent exit supports a completed fare.
      (!row.containsKey('exit_time') ||
          archiveExitSupportsFare(row['entry_time'], row['exit_time']));
  // The native field exporter only signs a standalone 1E amount for a
  // confirmed debit. Preserve it when the optional type column was omitted.
  final processFare =
      source == 'TU 0x1E' &&
      (!row.containsKey('record_type') ||
          const {
            '出站',
            '下车',
            '单次消费',
            '补票',
            archiveFacilityDebitType,
          }.contains(type));
  final wallet =
      source is String &&
      RegExp(r'^(?:TU 0x18(?: \+ 0x1[AE])*|CU 0x(?:18|19|1A|06))$')
          .hasMatch(source);
  if (source == suicaHistorySourceLabel ||
      isTuReaderProcessField(row) ||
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
      archiveEntryTypes.contains(operation) ||
      const {'充值', '充次', '扣次', '过程记录'}.contains(operation) ||
      (operation != null && operation.contains('余额'))) {
    return null;
  }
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
  final digits = switch (code) {
    'JPY' => 0,
    'CNY' || 'HKD' || 'MOP' => 2,
    _ => fraction.length,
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
  return (amount: amount, code: code, digits: digits);
}

Object? _selectedAmount(
  Map<String, dynamic> record,
  Set<ArchiveExportField> fields,
) {
  final amount = record['amount'];
  if (amount is! String) return amount;
  if (isTuReaderProcessField(record) &&
      (!fields.contains(ArchiveExportField.source) ||
          !fields.contains(ArchiveExportField.recordType))) {
    // Without both labels this legacy process amount reads as a wallet fare.
    return null;
  }
  final type = record['record_type'];
  if (!fields.contains(ArchiveExportField.recordType) &&
      type is String &&
      archiveEntryTypes.contains(type.split(' · ').last)) {
    return null;
  }
  return amount;
}

String encodeArchiveRecords(
  List<Map<String, dynamic>> records, {
  required Set<ArchiveExportField> fields,
  DateTime? exportedAt,
}) {
  if (fields.isEmpty) throw ArgumentError('请至少选择一个导出字段');
  final ordered = ArchiveExportField.values.where(fields.contains).toList();
  // Without its basis, a legacy timestamp rendered as UTC is indistinguishable
  // from a confirmed card clock. Treat it as an omitted column, not a missing
  // exit in an otherwise verified fare.
  final omitBasis = !fields.contains(ArchiveExportField.timeBasis);
  final omitTime = !fields.contains(ArchiveExportField.time);
  final omitExit = !fields.contains(ArchiveExportField.exitTime);
  bool verificationOnly(ArchiveExportField field, Object? basis) =>
      switch (field) {
        ArchiveExportField.time => basis == _storedEpochBasis,
        ArchiveExportField.entryTime when basis == _applicationExitBasis =>
          true,
        ArchiveExportField.entryTime || ArchiveExportField.exitTime =>
          basis == _storedEpochBasis || basis == _applicationDayBasis,
        _ => false,
      };
  final selected = [
    for (final record in records)
      {
        for (final field in ordered)
          if (record.containsKey(field.key) &&
              !(omitBasis && verificationOnly(field, record['time_basis'])))
            field.key: switch (field) {
              ArchiveExportField.amount => _selectedAmount(record, fields),
              // The remaining 1A timestamps prove ordering only.
              ArchiveExportField.timeBasis => switch (record['time_basis']) {
                _applicationDayBasis when omitTime => _storedEpochBasis,
                _applicationExitBasis when omitExit => _storedEpochBasis,
                final basis => basis,
              },
              _ => record[field.key],
            },
      },
  ];
  // A second export can remove the only reason a legacy amount was excluded
  // (e.g. an impossible exit time, a count unit or a balance label). Keep
  // the original value if the selected evidence still describes it correctly.
  if (fields.contains(ArchiveExportField.amount) &&
      fields.contains(ArchiveExportField.currency) &&
      !fields.containsAll(const {
        ArchiveExportField.source,
        ArchiveExportField.recordType,
        ArchiveExportField.entryTime,
        ArchiveExportField.exitTime,
        ArchiveExportField.timeBasis,
        ArchiveExportField.amountUnit,
      })) {
    for (final (i, row) in selected.indexed) {
      if (row['amount'] is String &&
          archiveFieldDebit(records[i]) == null &&
          archiveFieldDebit(row) != null) {
        row['amount'] = null;
      }
    }
  }
  // Validate field types before encoding; no fallback stringifies an object
  // that could carry private evidence through a selected, seemingly scalar key.
  _validateRows(selected, ordered.map((f) => f.key).toSet());
  final content = const JsonEncoder.withIndent('  ').convert({
    'format': ArchiveRecordsDocument.format,
    'version': ArchiveRecordsDocument.version,
    'exportedAt': (exportedAt ?? DateTime.now()).toUtc().toIso8601String(),
    'fields': [for (final field in ordered) field.key],
    'records': selected,
  });
  if (utf8.encode(content).length > ArchiveRecordsDocument.maximumBytes) {
    throw const FormatException('JSON 文件超过 32 MiB，请减少导出的卡片或字段');
  }
  return content;
}

ArchiveRecordsDocument decodeArchiveRecords(String content) {
  if (utf8.encode(content).length > ArchiveRecordsDocument.maximumBytes) {
    throw const FormatException('JSON 文件超过 32 MiB');
  }
  final decoded = jsonDecode(
    content.startsWith('\uFEFF') ? content.substring(1) : content,
  );
  return archiveRecordsFromJson(decoded);
}

ArchiveRecordsDocument archiveRecordsFromJson(Object? decoded) {
  if (decoded is! Map<String, dynamic> ||
      decoded['format'] != ArchiveRecordsDocument.format ||
      decoded['version'] != ArchiveRecordsDocument.version) {
    throw const FormatException('不支持的记录 JSON 格式或版本');
  }
  const keys = {'format', 'version', 'exportedAt', 'fields', 'records'};
  if (decoded.keys.any((key) => !keys.contains(key))) {
    throw const FormatException('记录 JSON 含有未声明的顶层字段');
  }
  final time = tryParseArchiveExportTime(decoded['exportedAt']);
  if (time == null) {
    throw const FormatException('导出时间应为带时区的 ISO 8601 时间');
  }
  final fields = decoded['fields'];
  if (fields is! List || fields.isEmpty) {
    throw const FormatException('记录 JSON 必须声明至少一个字段');
  }
  final selected = <ArchiveExportField>{};
  for (final value in fields) {
    final field = value is String ? ArchiveExportField.fromKey(value) : null;
    if (field == null || !selected.add(field)) {
      throw const FormatException('记录 JSON 含有未知或重复字段');
    }
  }
  final rows = decoded['records'];
  if (rows is! List) throw const FormatException('records 必须是记录数组');
  final names = selected.map((field) => field.key).toSet();
  final checked = _validateRows(rows, names);
  return ArchiveRecordsDocument(
    fields: selected,
    records: checked,
    exportedAt: time,
  );
}

List<Map<String, dynamic>> _validateRows(
  List<dynamic> rows,
  Set<String> fields,
) {
  final checked = <Map<String, dynamic>>[];
  for (var index = 0; index < rows.length; index++) {
    final row = rows[index];
    if (row is! Map<String, dynamic> ||
        row.keys.any((key) => !fields.contains(key))) {
      throw FormatException('records[$index] 含有未声明的字段或不是对象');
    }
    if (row.values.any((value) => value != null && value is! String)) {
      throw FormatException('records[$index] 的字段必须为文本或 null；编码和金额不应转换为浮点数');
    }
    checked.add(Map<String, dynamic>.of(row));
  }
  return checked;
}

/// Uses only frozen history. Does not query a current reference package or
/// match new journeys from similar timestamps/POS values.
List<Map<String, dynamic>> projectArchiveRecords(
  List<ArchiveHistoryResult> histories,
) => _projectArchiveRecords(histories, reconcileFares: true);

/// Row membership still uses the exporter's slot, link and import rules.
/// Reassigning the signed fare among those rows cannot change their count.
int countArchiveRecords(ArchiveHistoryResult history) =>
    _projectArchiveRecords([history], reconcileFares: false).length;

List<Map<String, dynamic>> _projectArchiveRecords(
  List<ArchiveHistoryResult> histories, {
  required bool reconcileFares,
}) {
  final result = <Map<String, dynamic>>[];
  for (final history in histories) {
    final card = history.card;
    if (card == null) continue;
    final hasImports = history.importedRecords.isNotEmpty;
    final wallets = <(TuReaderWalletKey, String?, Map<String, dynamic>)>[];
    void witness(String aid, int sfi, Object? raw, Map<String, dynamic> row) {
      if (!hasImports) return;
      final hex = tuReaderHex(raw);
      if (hex != null) {
        wallets.add(((aid, sfi, hex), tuReaderDay(row['time']), row));
      }
    }

    final transactions = <ArchiveHistoryRecord, List<_TransactionRow>>{
      for (final record in history.records)
        if (record.kind == ArchiveRecordKind.transaction)
          record: [
            for (final slot in _slots(record.sources))
              _TransactionRow(record, _tuRow(card, record), slot),
          ],
    };
    final links = _SavedLinks(transactions.values.expand((rows) => rows));
    final cycleRows = <(String, String), Map<String, dynamic>>{};
    final applicationRows = <(String, String), Map<String, dynamic>>{};
    final paid = <(String, String), String>{};
    for (final record in history.records) {
      if (record.kind == ArchiveRecordKind.transaction) {
        for (final transaction in transactions[record]!) {
          result.add(transaction.row);
        }
        continue;
      }
      if (record.kind == ArchiveRecordKind.process) {
        final process = _process(record.fields);
        final key = process == null ? null : cycleDisplayKey(process);
        for (final slot in _slots(record.sources)) {
          final batches = [for (final source in slot) source.batchId];
          final row = _tuRow(card, record);
          final recipients = key == null
              ? null
              : links.consume(
                  record,
                  key,
                  slotBatches: batches,
                  cycle: process,
                );
          // An incomplete wallet can identify the cycle without supplying
          // the fare. Keep that debit on the verified cycle, never on 0x18.
          if (recipients == null ||
              recipients.every(
                (wallet) => archiveCycleSuppliesFare(wallet.record, record),
              )) {
            if (recipients == null &&
                key != null &&
                links.consumeRepeatedFare(
                  record,
                  key,
                  batches,
                  row,
                  cycle: process,
                )) {
              // A later read can retain the same cycle after the wallet
              // entry rolls out. Keep its fields, but never sign it twice.
              for (final source in slot) {
                paid[(source.batchId, source.path)] = row['amount'] as String;
              }
              row['amount'] = null;
            }
            witness('A000000632010105', 0x1e, record.fields['rawHex'], row);
            if (row['amount'] != null) {
              for (final source in slot) {
                cycleRows[(source.batchId, source.path)] = row;
              }
            }
            result.add(row);
            continue;
          }
          for (final recipient in recipients) {
            recipient.addSource('0x1E');
            witness(
              'A000000632010105',
              0x1e,
              record.fields['rawHex'],
              recipient.row,
            );
            _copyMissing(recipient.row, row, _entryColumns);
            _copyMissing(recipient.row, row, _exitColumns);
          }
        }
        continue;
      }
      for (final (ordinal, slot) in _slots(record.sources).indexed) {
        final batches = [for (final source in slot) source.batchId];
        final original = _tuRow(card, record);
        final sides = <String>[
          for (final side in ['entry', 'exit'])
            if (original['${side}_time'] != null &&
                record.fields['${side}Time'] is int)
              side,
        ];
        final remaining = sides.toSet();
        for (final side in sides) {
          final key = tunionDisplayKey(
            '1A-${record.kind == ArchiveRecordKind.rail ? 'rail' : 'bus'}-${side == 'entry'}',
            DateTime.fromMillisecondsSinceEpoch(
              record.fields['${side}Time'] as int,
              isUtc: true,
            ),
            _text(record.fields['${side}TerminalId']),
            _text(record.fields['rawHex']),
          );
          // A display link alone does not resolve conflicting monetary evidence.
          final recipients = links.consume(
            record,
            key,
            slotBatches: batches,
            exitFare: side == 'exit' && original['amount_raw'] != null
                ? original
                : null,
          );
          if (recipients == null) {
            if (side == 'exit' &&
                links.consumeRepeatedFare(
                  record,
                  key,
                  batches,
                  original,
                  ordinal: ordinal,
                )) {
              // A partial reread keeps its independent display evidence. The same
              // charge already has a wallet row in the original linked capture.
              for (final source in slot) {
                paid[(source.batchId, source.path)] =
                    original['amount'] as String;
              }
              original['amount'] = null;
            }
            continue;
          }
          remaining.remove(side);
          for (final recipient in recipients) {
            recipient.addSource('0x1A');
            _copyMissing(recipient.row, original, _sideColumns(side));
          }
        }
        if (sides.isNotEmpty && remaining.isEmpty) continue;
        for (final side in sides.where((side) => !remaining.contains(side))) {
          for (final key in _sideColumns(side)) {
            original[key] = null;
          }
        }
        if (sides.length == 2 && remaining.length == 1) {
          // A linked side no longer determines the other side's calendar.
          final key = '${remaining.single}Time';
          final clock = _time(record.fields, key, record.context);
          original['time_basis'] = clock?.basis ?? 'unknown';
        }
        if (sides.contains('exit') && !remaining.contains('exit')) {
          // The linked exit already belongs to a transaction row. Its completed
          // fare must not also appear on the remaining independent entry event.
          original['amount'] = null;
          original['amount_raw'] = null;
        }
        if (original['amount'] != null) {
          // Keep the day separate from both endpoint timestamps. Only those
          // timestamps can establish the exit and its order relative to entry.
          final day = archiveDayWithInvalidClock(record.fields, 'exitTime');
          if (day != null) {
            original['time'] = day;
            original['time_basis'] = _applicationDayBasis;
          }
          for (final source in slot) {
            applicationRows[(source.batchId, source.path)] = original;
          }
        }
        result.add(original);
      }
    }
    if (applicationRows.isNotEmpty || cycleRows.isNotEmpty) {
      for (final rows in transactions.values) {
        for (final wallet in rows) {
          final amount = wallet.row['amount'];
          if (wallet.linked.isEmpty ||
              amount is! String ||
              !amount.startsWith('-')) {
            continue;
          }
          for (final source in wallet.sources) {
            paid[(source.batchId, source.path)] = amount;
          }
        }
      }
    }
    late final projection = presentArchiveJourneys(
      history.records,
      batches: history.batches,
      cardType: card.cardType,
    );
    if (reconcileFares &&
        ((applicationRows.isNotEmpty && cycleRows.isNotEmpty) ||
            (paid.isNotEmpty &&
                (applicationRows.isNotEmpty || cycleRows.isNotEmpty)) ||
            (history.batches.length > 1 &&
                (applicationRows.length > 1 || cycleRows.length > 1)))) {
      // Preserve each field row, but sign only one observation of the same
      // verified fare. Prefer a wallet debit, then the application, then 1E.
      for (final fare in projection.observedFares(history.records)) {
        if (fare.sources.length < 2) continue;
        final amount = _decimal(-fare.amount, fare.digits);
        final keys = fare.sources.map((s) => (s.batchId, s.path));
        final inWallet = keys.any((key) => paid[key] == amount);
        final rows = {
          for (final bySource in [applicationRows, cycleRows])
            for (final key in keys)
              if (bySource[key] case final row? when row['amount'] == amount)
                row,
        };
        for (final row in rows.skip(inWallet ? 0 : 1)) {
          row['amount'] = null;
        }
      }
    }
    // A reread can fill in a balance without adding a wallet operation.
    // Keep each field row, but use the same occurrences for signing and
    // TU-Reader matching, including when only counting the exported rows.
    // Wait until the saved 1A/1E links have used the original amounts.
    final repeats =
        (reconcileFares || hasImports) &&
            history.batches.length > 1 &&
            _mayRepeatWalletTransaction(transactions.keys)
        ? {
            for (final journey in projection.journeys)
              ...projection.repeatedTransactionSources(journey),
          }
        : const <(String, String)>{};
    if (hasImports || repeats.isNotEmpty) {
      for (final MapEntry(key: record, value: rows) in transactions.entries) {
        final count = repeats.isEmpty
            ? rows.length
            : record.occurrenceCount(excluding: repeats);
        if (hasImports) {
          for (final transaction in rows.take(count)) {
            witness(
              'A000000632010105',
              0x18,
              record.fields['rawHex'],
              transaction.row,
            );
          }
        }
        for (final transaction in rows.skip(count)) {
          transaction.row['amount'] = null;
        }
      }
    }
    final cu = projectCuArchive(history);
    final cnyTransactions = cu.transactionsInCnyFen(history.batches);
    final mirrors = partitionShanghaiArchiveMirroredRecords(
      history: history,
      cityUnion: cu,
    ).mirrored.toSet();
    late final repeatedCu = cu.repeatedDebits(
      history.batches,
      mirrored: mirrors,
    );
    for (final view in cu.transactions) {
      final record = view.record;
      final location = view.location.value;
      final utc = view.transactionTime?.toUtc();
      // The CU projection explicitly interpreted its card civil time at UTC+08.
      final civil = utc?.add(const Duration(hours: 8));
      final cny = cnyTransactions.contains(view);
      final amount = view.interpretedAmountFen;
      final mirrored = mirrors.contains(view);
      // TU-Reader pairing changes row membership even on the count-only
      // path. Count a debit's wallet slot once across location updates.
      final repeated =
          (reconcileFares || hasImports) && repeatedCu.contains(view);
      final row = {
        ..._base(card),
        'record_type': mirrored ? '${view.kindLabel}（镜像记录）' : view.kindLabel,
        'source': 'CU 0x${formatHexByte(record.sfi)}',
        'time': civil == null
            ? view.recordedDay
            : '${archiveCivilText(civil)}+08:00',
        'time_basis': utc != null
            ? 'UTC+08:00'
            : view.recordedDay != null
            ? '卡内日期，时刻未知'
            : 'unknown',
        'station': location?.station,
        'station_code': location?.stationCode,
        'line': location?.line,
        'line_code': location?.lineCode,
        'amount':
            !mirrored &&
                !repeated &&
                cny &&
                amount != null &&
                view.qingdaoMetro?.isEntry != true
            ? _decimal(amount, 2)
            : null,
        'amount_raw': record.amountRaw.toString(),
        'amount_unit': cny ? '10^-2 CNY' : 'unknown',
        'currency': cny ? 'CNY' : null,
        'city': view.regionCode,
        'terminal': record.terminalHex,
      };
      if (!repeated) {
        witness('A00000000386980701', record.sfi, record.rawHex, row);
      }
      result.add(row);
    }
    for (final record in history.localCardRecords) {
      if (!record.isLocalTrip) continue;
      final profile = localTripProfileOf(
        record.fields,
        cardType: record.cardType,
      );
      final trip = restoreLocalTripRecord(record.fields, profile: profile);
      if (trip == null) continue;
      final presentation = describeLocalTrip(
        trip,
        currencySymbol: '¥',
        profile: profile,
      );
      final macau = profile == LocalTripProfile.macau;
      final tft = profile == LocalTripProfile.tft;
      final monetary = hasLocalWalletAmount(
        trip,
        profile,
        record.walletCurrencyCode,
      );
      final utc8 = macau || (tft && trip.timestamp.isUtc);
      final kind = localTripKindLabel(trip, profile: profile);
      final time = presentation.info.timeText;
      final amount = macau
          ? MacauPassCard.amountMinor(trip)
          : trip.tripDelta ?? trip.balanceDelta;
      result.add({
        ..._base(card),
        'record_type': switch (profile) {
          LocalTripProfile.macau when kind == '交易' =>
            '$kind（0x${formatHexByte(trip.posType)}）',
          LocalTripProfile.tft when presentation.info.category != null =>
            '${presentation.info.category} · $kind',
          _ => kind,
        },
        'source': presentation.info.sourceLabel,
        'time': utc8 && time != null ? '$time+08:00' : time,
        'time_basis': switch (profile) {
          _ when time == null => 'unknown',
          _ when utc8 => 'UTC+08:00',
          LocalTripProfile.lingnan => '年份推断，秒未知',
          _ => '卡内时间，时区未核实',
        },
        'amount': monetary && amount != null && (macau || amount != 0)
            ? _decimal(amount, 2)
            : null,
        'amount_raw': amount?.toString(),
        'amount_unit': trip.tripDelta != null
            ? '次'
            : monetary
            ? '分'
            : 'unknown',
        'currency': macau
            ? 'MOP'
            : monetary
            ? 'CNY'
            : null,
        'terminal': trip.terminalHex,
        if (tft && trip.terminalCarrier != null) ...{
          'station': presentation.journeyEvent?.endpoint.station,
          if (trip.cityCode == 6100) 'city': '6100',
        },
      });
    }
    for (final record in projectSuicaArchive(history).records) {
      result.add({..._base(card), ..._suicaRow(record)});
    }
    // TU-Reader stores the name on the card. Field-only JSON retains its
    // original omissions, including intentionally omitted identifying fields.
    final matches = pairTuReaderWalletRows(wallets, history.importedRecords);
    for (final (index, row) in history.importedRecords.indexed) {
      if (matches[index] case final native?) {
        _copyMissing(native, row, const ['station', 'station_code', 'line', 'line_code', 'city']);
        continue;
      }
      final fromTuReader = tuReaderOriginals(row).isNotEmpty;
      result.add({
        if (fromTuReader) 'card_name': card.displayName,
        for (final field in ArchiveExportField.values)
          if (row.containsKey(field.key))
            field.key: _columnText(row[field.key]),
        // TU-Reader process rows also record the fare. Their raw amount
        // stays visible, but only wallet transactions are monetary entries
        // in this source, even when a field export omits the source column.
        if (fromTuReader)
          'amount': switch (row['tu_reader_amount_fen']) {
            final int fen
                when row['currency'] == 'CNY' &&
                    row['tu_reader_wallet_transaction'] == true =>
              _decimal(fen, 2),
            _ => null,
          }
        else if (isTuReaderProcessField(row) && _hasOriginalAmount(row))
          'amount': null,
      });
    }
  }
  return result;
}

Map<String, dynamic> _base(SavedCard card) => {
  for (final field in ArchiveExportField.values) field.key: null,
  'card_name': card.displayName,
  'card_number': card.cardNumber,
};

Map<String, dynamic> _suicaRow(SuicaArchiveRecord record) {
  final fields = record.fields;
  final presentation = record.presentation;
  final details = fields['details'];
  final entryCode = details is Map ? details['entryStation'] : null;
  final exitCode = details is Map ? details['exitStation'] : null;
  final time = presentation.entry.info.timeText;
  final knownDate =
      time != null &&
      RegExp(r'^\d{4}-\d{2}-\d{2}(?: \d{2}:\d{2})?$').hasMatch(time);
  final balance = fields['balanceYen'];
  final verifiedBalance =
      fields['amountIsBalance'] == true &&
      fields['currencyCode'] == 'JPY' &&
      record.context.currencyCode == 'JPY' &&
      record.context.minorUnitDigits == 0 &&
      balance is int;
  final hasTime = details is Map ? details['hasTime'] : null;
  final terminal = details is Map ? details['terminalCode'] : null;
  final journey = presentation.journey;
  final endpoint = journey.start == null && journey.end == null
      ? journey.events.single.endpoint
      : null;
  return {
    'record_type': presentation.entry.info.title,
    'source': presentation.entry.info.sourceLabel,
    'time': knownDate ? time : null,
    // Suica rail history has one date for the completed movement. It does not
    // contain independently observed entry and exit timestamps.
    'entry_time': null,
    'exit_time': null,
    'time_basis': !knownDate
        ? 'unknown'
        : hasTime == true
        ? '卡内时间，精确到分钟；时区未核实'
        : hasTime == false
        ? '卡内日期；时刻未记录'
        : '卡内时间，精度未核实',
    'entry_station': journey.start?.station,
    'exit_station': journey.end?.station,
    'entry_line': journey.start?.line,
    'exit_line': journey.end?.line,
    'entry_station_code': _suicaCode(entryCode),
    'exit_station_code': _suicaCode(exitCode),
    'entry_line_code': _suicaCode(entryCode, lineOnly: true),
    'exit_line_code': _suicaCode(exitCode, lineOnly: true),
    'station': endpoint?.station,
    'line': endpoint?.line,
    // SF 090F stores a post-transaction balance, not a fare. Even a captured
    // difference between adjacent balances must not enter the fare column.
    'amount': null,
    'amount_raw': balance is int ? balance.toString() : null,
    'amount_unit': verifiedBalance ? '日元（交易后余额）' : 'unknown',
    'currency': _text(fields['currencyCode']),
    'balance': verifiedBalance ? balance.toString() : null,
    'terminal': terminal is int && terminal >= 0 && terminal <= 255
        ? '0x${formatHexByte(terminal)}'
        : null,
  };
}

String? _suicaCode(Object? value, {bool lineOnly = false}) {
  if (value is! Map) return null;
  final parts = [
    value['areaCode'],
    value['lineCode'],
    if (!lineOnly) value['stationCode'],
  ];
  if (parts.any((part) => part is! int || part < 0 || part > 255)) return null;
  return parts.cast<int>().map(formatHexByte).join('/');
}

Map<String, dynamic> _tuRow(SavedCard card, ArchiveHistoryRecord record) {
  final fields = record.fields;
  final isRecharge = record.isTunionRecharge;
  final location = fields['location'];
  final process = record.kind == ArchiveRecordKind.process
      ? _process(fields)
      : _process(fields['matchedProcess']);
  // The saved standard cycle field is seven bytes. Preserve its documented
  // code segments without treating shorter or unfamiliar layouts as codes.
  final codedProcess =
      process != null &&
          RegExp(r'^[0-9A-Fa-f]{14}$').hasMatch(process.lineStationCode)
      ? process
      : null;
  final currency = _text(record.context.currencyCode);
  final scale = record.context.minorUnitDigits;
  final knownMoney =
      currency != null &&
      currency != 'XXX' &&
      currency != 'UNKNOWN' &&
      scale != null &&
      scale >= 0 &&
      scale <= 9;
  final rawAmount =
      fields['amountFen'] ??
      fields['transactionAmountFen'] ??
      fields['exitAmountFen'];
  // Normalized workflow values may use verified raw-byte decoding. The raw
  // integer and the complete archive remain the original capture evidence.
  final cycleMoney = record.kind == ArchiveRecordKind.process
      ? verifiedArchivedCycleMoney(fields, record.context)
      : null;
  final displayedAmount = cycleMoney?.amountFen ?? rawAmount;
  final displayedBalance =
      cycleMoney?.balanceFen ?? archiveRecordBalanceFen(record);
  // TU18 snapshots retain the type label rather than rawType. Only its exact
  // captured recharge label confirms credit; consume:false alone does not.
  final application =
      record.kind == ArchiveRecordKind.rail ||
      record.kind == ArchiveRecordKind.bus;
  final staleExit =
      (record.kind == ArchiveRecordKind.rail && fields['status'] == 1) ||
      (application &&
          archiveExitPredatesEntry(
            archiveRecordEpoch(fields, 'entryTime'),
            archiveRecordEpoch(fields, 'exitTime'),
          ));
  var entryTime = isRecharge
      ? null
      : _time(fields, 'entryTime', record.context);
  var exitTime = isRecharge || staleExit
      ? null
      : _time(fields, 'exitTime', record.context);
  if (application && entryTime != null && exitTime != null) {
    final start = _withRecordedOffset(entryTime, fields, 'entryTime');
    final end = _withRecordedOffset(exitTime, fields, 'exitTime');
    // Two local clocks can span a DST change. Keep the pair comparable
    // when only one of their conversion offsets can be verified.
    if (entryTime.basis != exitTime.basis ||
        (start != entryTime && end != exitTime)) {
      entryTime = start;
      exitTime = end;
    }
  }
  final bool? debit = switch (record.kind) {
    ArchiveRecordKind.transaction =>
      isRecharge
          ? false
          : fields['consume'] == true
          ? true
          : null,
    ArchiveRecordKind.process =>
      process?.isConsume == true
          ? true
          : process?.isRecharge == true
          ? false
          : null,
    ArchiveRecordKind.rail || ArchiveRecordKind.bus =>
      _applicationExitSupportsFare(fields, entryTime, exitTime) ? true : null,
  };
  final amount = displayedAmount is int && debit != null
      ? (debit && displayedAmount > 0 ? -displayedAmount : displayedAmount)
      : null;
  final knownSide = isRecharge ? null : _knownSide(record, process);
  final entry = knownSide == 'entry' || fields['isEntry'] == true;
  // A flat-fare facility may report a single purchase with no boarding flag.
  final facility = switch (record.kind) {
    ArchiveRecordKind.transaction => archiveTransactionFacility(record),
    ArchiveRecordKind.process when debit == true && process != null =>
      facilityForBusCycle(process),
    ArchiveRecordKind.bus when debit == true && amount != null && amount < 0 =>
      TuTransitFacility.fromBusLine(
        _text(fields['exitCityCode']),
        _text(fields['exitLineCode']),
      ),
    _ => null,
  };
  // Preserve an explicitly labelled wallet entry for inspection. If only
  // the snapshot knows this is an entry, a signed amount would look paid.
  final labelledEntry =
      record.kind == ArchiveRecordKind.transaction &&
      process?.isEntry != true &&
      archiveEntryTypes.contains(fields['rideStatusName']);
  final includeAmount =
      isRecharge || !entry || facility != null || labelledEntry;
  final time = _time(fields, 'time', record.context);
  final bases = {?time?.basis, ?entryTime?.basis, ?exitTime?.basis};
  final row = <String, dynamic>{
    ..._base(card),
    'record_type': isRecharge
        ? '充值'
        : facility != null
        ? archiveFacilityDebitType
        : _text(fields['rideStatusName']) ??
              _text(fields['typeName']) ??
              process?.statusShortName ??
              switch (record.kind) {
                ArchiveRecordKind.transaction => '交易',
                ArchiveRecordKind.process => '过程记录',
                ArchiveRecordKind.rail => '轨道进出站',
                ArchiveRecordKind.bus => '公交上下车',
              },
    'source': record.kind == ArchiveRecordKind.transaction
        ? 'TU 0x18'
        : record.kind == ArchiveRecordKind.process
        ? 'TU 0x1E'
        : 'TU 0x1A',
    'time': time?.text,
    // A 1A debit belongs to its exit. Keep a legacy endpoint for checking
    // the order, but never take the entry's calendar as the debit date.
    'time_basis': switch ((entryTime?.basis, exitTime?.basis)) {
      (_, _storedEpochBasis) when application => _storedEpochBasis,
      (_storedEpochBasis, String()) when application => _applicationExitBasis,
      _ => bases.singleOrNull ?? 'unknown',
    },
    if (!isRecharge) ...{
      'entry_time': entryTime?.text,
      'exit_time': exitTime?.text,
      for (final side in ['entry', if (!staleExit) 'exit']) ...{
        '${side}_station':
            record.capturedDisplay('station', side: side) ??
            _text(fields['${side}StationName']),
        '${side}_station_code': _identifier(
          fields['${side}StationId'] ?? fields['${side}StationCode'],
        ),
        '${side}_line':
            record.capturedDisplay('line', side: side) ??
            _text(fields['${side}LineName']),
        '${side}_line_code': _identifier(fields['${side}LineCode']),
      },
      'station':
          record.capturedDisplay('station') ?? _text(fields['stationLabel']),
      'station_code':
          (location is Map ? _identifier(location['stationCode']) : null) ??
          codedProcess?.stationCode,
      'line':
          record.capturedDisplay('line') ??
          _text(fields['lineLabel']) ??
          _text(fields['lineName']),
      'line_code':
          (location is Map ? _identifier(location['lineCode']) : null) ??
          codedProcess?.lineCode,
    },
    'amount': knownMoney && amount != null && includeAmount
        ? _decimal(amount, scale)
        : null,
    'amount_raw': rawAmount is int ? rawAmount.toString() : null,
    'amount_unit': knownMoney ? '10^-${scale.toString()} $currency' : 'unknown',
    'currency': currency,
    'balance': knownMoney && displayedBalance != null
        ? _decimal(displayedBalance, scale)
        : null,
    'city': _text(fields['cityName']) ?? _text(fields['cityCode']),
    'terminal': _text(fields['terminalId']),
  };
  if (knownSide != null && !(knownSide == 'exit' && staleExit)) {
    for (final field in _endpointFields) {
      row['${knownSide}_$field'] ??= row[field];
    }
  }
  return row;
}

String? _knownSide(ArchiveHistoryRecord record, TUnionTripRecord? process) {
  final code = process?.journeyTypeCode;
  if (code == 1 || code == 3) return 'entry';
  if (code == 2 || code == 4) return 'exit';
  if (record.kind != ArchiveRecordKind.transaction) return null;
  if (record.fields['isEntry'] == true) return 'entry';
  return switch (record.fields['rideStatusName']) {
    '进站' || '上车' || '进场' => 'entry',
    '出站' || '下车' || '出场' => 'exit',
    _ => null,
  };
}

bool _applicationExitSupportsFare(
  Map<String, dynamic> fields,
  CapturedArchiveTime? entry,
  CapturedArchiveTime? exit,
) {
  if (exit == null) return false;
  if (entry == null) return true;
  final start = _storedEpoch(fields['entryTime']);
  final end = _storedEpoch(fields['exitTime']);
  if (start != null && end != null) return end >= start;
  return archiveExitSupportsFare(entry.text, exit.text);
}

/// A field document has no hidden epoch or capture offset. Compare instants
/// or two civil clocks; importing on a different phone must give the same fare.
bool archiveExitSupportsFare(Object? entryText, Object? exitText) {
  final exit = _fareClock(exitText);
  if (exit == null) return false;
  if (entryText == null) return true;
  final entry = _fareClock(entryText);
  return entry != null &&
      entry.zoned == exit.zoned &&
      !exit.time.isBefore(entry.time);
}

// Field files can have a date alone or a clock at minute/second precision.
// DateTime.tryParse accepts overflow in every component, including offsets.
final _fieldIso = RegExp(
  r'^(\d{4})-?(\d\d)-?(\d\d)'
  r'(?:[ T]([01]\d|2[0-3])(?::?([0-5]\d)(?::?([0-5]\d(?:[.,]\d+)?))?)?'
  r'(?: ?(?<zone>[zZ]|[+-](?:(?:0\d|1[0-3])(?::?[0-5]\d)?|14(?::?00)?)))?)?$',
);

final _fieldDayPrefix = RegExp(r'^(\d{4})(-?)(\d\d)\2(\d\d)(?:[ T]|$)');
final _clockWithoutDay = RegExp(
  r'^(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:[.,]\d+)?)?$',
);

/// Keep the printed civil day when only the clock or offset is malformed.
/// The ledger and spending projection validate the day before using it.
String? archiveFieldDisplayTime(String text) {
  final date = _fieldDayPrefix.firstMatch(text);
  if (date == null) return _clockWithoutDay.hasMatch(text) ? text : null;
  final day = '${date[1]}-${date[3]}-${date[4]}';
  final clock = _fieldIso.firstMatch(text);
  // Normalize only the presentation. An hour without minutes (e.g. 09+08:00)
  // cannot supply an HH:mm clock from its zone suffix.
  if (clock == null || clock[5] == null) return day;
  final seconds = clock[6] == null ? '' : ':${clock[6]}';
  final zone = clock.namedGroup('zone') ?? '';
  return '${day}T${clock[4]}:${clock[5]}$seconds$zone';
}

({DateTime time, bool zoned})? _fareClock(Object? text) {
  if (text is! String) return null;
  final match = _fieldIso.firstMatch(text);
  if (match == null) return null;
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final date = DateTime.utc(int.parse(match[1]!), month, day);
  if (date.month != month || date.day != day) return null;
  if (match[4] == null) return (time: date, zoned: false);
  // Compare wall clocks on a neutral timeline, even in the import device's
  // daylight-saving gap. Never compare one to an absolute instant.
  final zoned = match.namedGroup('zone') != null;
  final time = DateTime.tryParse(zoned ? text : '${text}Z');
  return time == null ? null : (time: time, zoned: zoned);
}

// Retain the original civil display and its unverified basis.
// Only publish a conversion offset if the capture itself verifies it.
CapturedArchiveTime _withRecordedOffset(
  CapturedArchiveTime clock,
  Map<String, dynamic> fields,
  String key,
) {
  if (clock.basis != 'card_local_unverified') return clock;
  final captured = fields['capturedTimes'];
  final source = captured is Map ? captured[key] : null;
  final offset = source is Map ? source['conversionOffsetMinutes'] : null;
  if (offset is! int || offset < -840 || offset > 840) return clock;
  final epoch = fields[key];
  final text = '${clock.text}${archiveOffsetText(offset)}';
  return epoch is int &&
          DateTime.tryParse(text)?.millisecondsSinceEpoch == epoch
      ? (text: text, basis: clock.basis)
      : clock;
}

// Zero by itself is the old unknown-time sentinel.
int? _storedEpoch(Object? value) =>
    value is int &&
        value != 0 &&
        value >= -8640000000000000 &&
        value <= 8640000000000000
    ? value
    : null;

CapturedArchiveTime? _time(
  Map<String, dynamic> fields,
  String key,
  ArchiveContext context,
) {
  final captured = fields['capturedTimes'];
  final epoch = fields[key];
  final clock = readCapturedArchiveTime(
    captured is Map ? captured[key] : null,
    epoch,
  );
  if (clock != null) return clock;
  if (key == 'time') {
    final day = archiveDayWithInvalidClock(fields, key);
    if (day != null) return (text: day, basis: '卡内日期，时刻未知');
  }
  final stored = _storedEpoch(epoch);
  if (stored == null) return null;
  final utc = DateTime.fromMillisecondsSinceEpoch(stored, isUtc: true);
  final offset = context.timeZoneOffsetMinutes;
  if (offset == null) {
    return (text: utc.toIso8601String(), basis: _storedEpochBasis);
  }
  if (offset < -1440 || offset > 1440) return null;
  final shifted = stored + offset * 60000;
  if (shifted < -8640000000000000 || shifted > 8640000000000000) return null;
  final local = DateTime.fromMillisecondsSinceEpoch(shifted, isUtc: true);
  final suffix = archiveOffsetText(offset);
  return (text: '${archiveCivilText(local)}$suffix', basis: 'UTC$suffix');
}

String _decimal(int value, int digits) {
  final text = value.toString();
  final magnitude = text.replaceFirst('-', '').padLeft(digits + 1, '0');
  return '${value < 0 ? '-' : ''}${digits == 0 ? magnitude : '${magnitude.substring(0, magnitude.length - digits)}.${magnitude.substring(magnitude.length - digits)}'}';
}

String? _text(Object? value) =>
    value is String && value.isNotEmpty ? value : null;
String? _identifier(Object? value) => value is String
    ? value
    : value is int
    ? value.toString()
    : null;

TUnionTripRecord? _process(Object? raw) {
  if (raw is! Map<String, dynamic> ||
      ![
        'typeCode',
        'appTypeCode',
        'amountFen',
        'balanceFen',
        'time',
      ].every((key) => raw[key] is int) ||
      !['terminalId', 'lineStationCode'].every((key) => raw[key] is String)) {
    return null;
  }
  final epoch = raw['time'] as int;
  if (epoch < -8640000000000000 || epoch > 8640000000000000) return null;
  return TUnionTripRecord(
    typeCode: raw['typeCode'],
    terminalId: raw['terminalId'],
    appTypeCode: raw['appTypeCode'],
    lineStationCode: raw['lineStationCode'],
    amountFen: raw['amountFen'],
    balanceFen: raw['balanceFen'],
    time: DateTime.fromMillisecondsSinceEpoch(epoch, isUtc: true),
    cityCode: _text(raw['cityCode']),
    acquirerId: _text(raw['acquirerId']),
    rawHex: _text(raw['rawHex']),
  );
}

/// Earlier TU-Reader field exports assigned a signed fare to process rows.
/// Only the combination of that source and its process labels identifies
/// them. A generic "公交" or "地铁" in another export can be a real debit.
bool isTuReaderProcessField(Map<String, dynamic> row) =>
    row['source'] == tuReaderLabel &&
    const {'地铁', '公交', '过程记录'}.contains(row['record_type']);

// Preserve the only surviving value in a cropped or damaged field file.
bool _hasOriginalAmount(Map<String, dynamic> row) {
  if (row['currency'] != 'CNY' || row['amount_unit'] != '分') return false;
  final raw = int.tryParse(tuReaderText(row['amount_raw']) ?? '', radix: 10);
  return raw != null && row['amount'] == _decimal(raw, 2);
}

// Full backups may preserve numeric and boolean observations. A selected
// column has no safe text representation for those values (e.g. leading
// zeroes on identifiers or the scale of an amount). Keep the column unknown.
String? _columnText(Object? value) => value is String ? value : null;

// A linked wallet row and the residual application row must agree about
// which fields belong to each endpoint. Build the keys once per side.
const _endpointFields = [
  'time',
  'station',
  'station_code',
  'line',
  'line_code',
];
final _entryColumns = [for (final field in _endpointFields) 'entry_$field'];
final _exitColumns = [for (final field in _endpointFields) 'exit_$field'];
List<String> _sideColumns(String side) =>
    side == 'entry' ? _entryColumns : _exitColumns;

void _copyMissing(
  Map<String, dynamic> destination,
  Map<String, dynamic> source,
  List<String> keys,
) {
  for (final key in keys) {
    destination[key] ??= _columnText(source[key]);
  }
}

// Avoid rebuilding journeys for exports with no candidate rereads. Only the
// journey projection can establish that the observations are compatible.
bool _mayRepeatWalletTransaction(Iterable<ArchiveHistoryRecord> records) {
  final seen = <String>{};
  for (final record in records) {
    final raw = tuReaderHex(record.fields['rawHex']);
    if (raw != null && raw.length >= 46 && !seen.add(raw)) return true;
  }
  return false;
}

// Each ordinal is one physical occurrence within a read. The same ordinal in
// another batch is a reread and shares a row, with links scoped to its batches.
List<List<ArchiveRecordSource>> _slots(List<ArchiveRecordSource> sources) {
  final slots = <List<ArchiveRecordSource>>[[]];
  final counts = <String, int>{};
  for (final source in sources) {
    final index = counts[source.batchId] ?? 0;
    if (index == slots.length) slots.add([]);
    slots[index].add(source);
    counts[source.batchId] = index + 1;
  }
  return slots;
}

class _TransactionRow {
  _TransactionRow(this.record, this.row, this.sources);
  final List<ArchiveRecordSource> sources;
  final ArchiveHistoryRecord record;
  final Map<String, dynamic> row;
  bool matchesFare(int epoch, Map<String, dynamic> fare) =>
      row['time'] != null &&
      record.fields['time'] == epoch &&
      row['amount_raw'] == fare['amount_raw'] &&
      row['amount'] == fare['amount'] &&
      row['currency'] == fare['currency'] &&
      row['amount_unit'] == fare['amount_unit'];
  final linked = <String>{};
  void addSource(String file) {
    linked.add(file);
    row['source'] = 'TU 0x18${linked.map((source) => ' + $source').join()}';
  }
}

class _SavedLinks {
  _SavedLinks(Iterable<_TransactionRow> transactions) {
    for (final transaction in transactions) {
      final fields = transaction.record.fields;
      final isRecharge = transaction.record.isTunionRecharge;
      final keys = <String>[
        if (fields['displayProcessKey'] is String)
          fields['displayProcessKey'] as String,
        if (fields['displayApplicationKey'] is String)
          fields['displayApplicationKey'] as String,
      ];
      final matched = _process(fields['matchedProcess']);
      if (fields['displayProcessKey'] == null && matched != null) {
        keys.add(cycleDisplayKey(matched));
      }
      for (final source in transaction.sources) {
        final batch = source.batchId;
        final applicationKey = fields['displayApplicationKey'];
        if (!isRecharge && applicationKey is String) {
          (_applicationLinks[(batch, applicationKey)] ??= []).add(transaction);
        }
        for (final key in keys) {
          final queue = _byBatch[batch] ??= {};
          (queue[(key, isRecharge)] ??= []).add(transaction);
        }
      }
    }
  }
  final _byBatch = <String, Map<(String, bool), List<_TransactionRow>>>{};
  // Retain the complete claim set even after display queues consume a slot.
  final _applicationLinks = <(String, String), List<_TransactionRow>>{};
  final _verifiedExits = <(ArchiveHistoryRecord, String)>{};

  bool consumeRepeatedFare(
    ArchiveHistoryRecord record,
    String key,
    List<String> batches,
    Map<String, dynamic> fare, {
    int ordinal = 0,
    TUnionTripRecord? cycle,
  }) {
    final application = record.kind != ArchiveRecordKind.process;
    if (application &&
        (record.context.applicationId?.isNotEmpty != true ||
            _text(record.fields['rawHex']) == null)) {
      return false;
    }
    final amount = fare['amount'];
    final epoch = record.fields[application ? 'exitTime' : 'time'];
    if (batches.length < 2 ||
        epoch is! int ||
        amount is! String ||
        !amount.startsWith('-')) {
      return false;
    }
    // Only a link saved within one of this slot's own batches can witness
    // payment. Do not assign a shared terminal or a conflicting wallet.
    bool matches(_TransactionRow wallet) =>
        wallet.record.fields['isEntry'] != true &&
        wallet.record.context.systemId == record.context.systemId &&
        wallet.record.context.applicationId == record.context.applicationId &&
        wallet.matchesFare(epoch, fare) &&
        (cycle == null ||
            canRepresentArchivedCycleDebit(cycle, wallet.record, record));
    final queues = <List<_TransactionRow>>[];
    for (final batch in batches) {
      final queue = _byBatch[batch]?[(key, false)];
      if (queue == null || queue.isEmpty) continue;
      if (application) {
        final claims = _applicationLinks[(batch, key)];
        if (claims == null ||
            claims.length != queue.length + ordinal ||
            queue.last.record.fields['displayApplicationKey'] != key) {
          return false;
        }
        if (claims.length > 1 && !_verifiedExits.contains((record, batch))) {
          // Equal exits are interchangeable only if the whole original batch
          // is covered by distinct, consistent wallet debits.
          final slots = record.sources.where((s) => s.batchId == batch);
          if (slots.length != claims.length) return false;
          final sequences = <int>{};
          for (final claim in claims) {
            final sequence = claim.record.fields['sequence'];
            if (sequence is! int ||
                sequence < 0 ||
                sequence > 0xffff ||
                !sequences.add(sequence) ||
                !matches(claim) ||
                archiveFieldDebit(claim.row) == null) {
              return false;
            }
          }
          _verifiedExits.add((record, batch));
        }
      } else if (queue.length != 1) {
        return false;
      }
      // Multiple captures must point to the same wallet observations.
      if (queues.isNotEmpty &&
          (queue.length != queues.first.length ||
              queue.indexed.any((e) => e.$2 != queues.first[e.$1]))) {
        return false;
      }
      queues.add(queue);
    }
    if (queues.isEmpty ||
        queues.length == batches.length ||
        !matches(queues.first.last)) {
      return false;
    }
    for (final queue in queues) {
      queue.removeLast();
    }
    return true;
  }

  Set<_TransactionRow>? consume(
    ArchiveHistoryRecord record,
    String key, {
    required List<String> slotBatches,
    TUnionTripRecord? cycle,
    Map<String, dynamic>? exitFare,
  }) {
    final link = (key, record.isTunionRecharge);
    if (slotBatches.isEmpty) return null;
    final matches = <(List<_TransactionRow>, int)>[];
    for (final batch in slotBatches) {
      final queue = _byBatch[batch]?[link];
      if (queue == null || queue.isEmpty) return null;
      final index = queue.indexWhere((row) {
        if (cycle != null &&
            !canRepresentArchivedCycleDebit(cycle, row.record, record)) {
          return false;
        }
        return exitFare == null ||
            row.matchesFare(record.fields['exitTime'] as int, exitFare);
      });
      if (index < 0) return null;
      matches.add((queue, index));
    }
    return {for (final (queue, index) in matches) queue.removeAt(index)};
  }
}
