import 'dart:convert';

import '../../../shared/domain/remote_card_use.dart';
import '../../../protocols/transit/card_parser.dart' show CardParserIds;
import '../../../protocols/transit/city_union/city_union_file_parser.dart';
import '../../../protocols/transit/city_union/city_union_models.dart';
import '../../../protocols/transit/local/local_hex.dart';
import '../../reference_data/data/city_union_lookup_rules.dart';
import '../../reference_data/domain/reference_match.dart';
import '../../reference_data/domain/station_codes.dart';
import '../../transit_analysis/cu_transaction_analysis.dart';
import '../../transit_analysis/src/transaction_order.dart';
import 'archive_history.dart';

/// Keeps the captured CU decoding and reference results as source evidence.
Map<String, dynamic> captureCuProjection(
  List<CuTransactionView> transactions,
) => {
  'version': 1,
  'transactions': [
    for (final view in transactions)
      {
        'record': view.record.toJson(),
        'sfi': view.record.sfi,
        'timeUtcMillis': view.transactionTime?.millisecondsSinceEpoch,
        'regionCode': view.regionCode,
        'regionName': ?view.regionName,
        'carrier': view.carrier,
        if (view.qingdaoMetro case final link?)
          'qingdaoMetro': {'id': link.id, 'isEntry': link.isEntry},
        if (view.inferredMetro case final link?)
          'inferredMetro': {'id': link.id, 'isEntry': link.isEntry},
        'location': {
          'status': view.location.status.name,
          'issue': view.location.issue,
          'candidates': [
            for (final entry in view.location.candidates)
              _captureStation(entry),
          ],
        },
      },
  ],
};

class CuArchiveProjection {
  const CuArchiveProjection({
    required this.transactions,
    required this.sources,
    required this.issues,
  });
  final List<CuTransactionView> transactions;
  final Map<CuTransactionView, List<ArchiveRecordSource>> sources;
  final List<String> issues;

  /// A wallet amount is in fen only when every source confirms CNY cents.
  Set<CuTransactionView> transactionsInCnyFen(
    List<ArchiveBatchEvidence> batches,
  ) {
    final confirmed = {
      for (final batch in batches)
        if (batch.decoded.snapshot?.context case final context?
            when context.currencyCode == 'CNY' && context.minorUnitDigits == 2)
          batch.id,
    };
    return {
      for (final entry in sources.entries)
        if (entry.value.isNotEmpty &&
            entry.value.every((source) => confirmed.contains(source.batchId)))
          entry.key,
    };
  }

  /// Each retained capture must independently establish the CU issuing city.
  /// A TU issuing city from a dual-application card is a different namespace.
  bool isRemoteUse(
    CuTransactionView transaction,
    List<ArchiveBatchEvidence> batches,
  ) {
    final observations = sources[transaction] ?? const [];
    final byId = {for (final batch in batches) batch.id: batch};
    return observations.isNotEmpty &&
        observations.every((source) {
          final snapshot = byId[source.batchId]?.decoded.snapshot;
          if (snapshot == null) return false;
          final cities = <String>{
            for (final file in snapshot.rawEvidence)
              if (file['kind'] == 'cu_file' && file['sfi'] == '0x15')
                if (file['cityCode'] case final String city) city,
            if (snapshot.context.systemId == CardParserIds.cityUnion)
              ?snapshot.cardCityCode,
          };
          return cities.length == 1 &&
              isRemoteCardUse(cities.single, transaction.regionCode);
        });
  }

  Map<CuTransactionView, String> get sourceLabels => {
    for (final entry in sources.entries)
      entry.key: entry.value
          .map((source) => '${source.batchId}/${source.path}')
          .join(', '),
  };
}

CuArchiveProjection projectCuArchive(ArchiveHistoryResult history) {
  final records = <(String, int), CuTransactionView>{};
  final sources = <(String, int), List<ArchiveRecordSource>>{};
  final conflictingMetro = <(String, int)>{};
  final issues = <String>[];
  // Only identical frozen observations in the same context can share a row.
  // A changed match or unavailable reference package remains a separate view.
  for (final batch in history.batches) {
    final snapshot = batch.decoded.snapshot;
    if (snapshot == null) continue;
    final projection = snapshot.extensions['cuProjection'];
    if (projection != null &&
        (projection is! Map ||
            projection['version'] is! int ||
            projection['version'] != 1 ||
            projection['transactions'] is! List)) {
      issues.add('${batch.id}: CU 历史投影格式不支持，原始快照已保留');
      continue;
    }
    final entries = projection == null
        ? const []
        : projection['transactions'] as List;
    final restored = <String, ({CuTransactionView view, Object? original})>{};
    final seenSlots = <(int, int, String)>{};
    for (var index = 0; index < entries.length; index++) {
      final path = 'cuProjection.transactions[$index]';
      try {
        final view = _restoreView(entries[index]);
        if (entries[index]['timeUtcMillis'] != null &&
            view.transactionTime == null) {
          issues.add('${batch.id}/$path: CU 时间戳越界，原始快照已保留');
        }
        final record = view.record;
        final slot = record.recordNumber;
        // Duplicate copies of a numbered file record in this capture refer
        // to one physical observation, including for metro and mirror pairing.
        if (slot != null &&
            !seenSlots.add((
              record.sfi,
              slot,
              record.rawHex.replaceAll(' ', '').toUpperCase(),
            ))) {
          continue;
        }
        restored[path] = (view: view, original: entries[index]);
      } on FormatException {
        issues.add('${batch.id}/$path: CU 历史记录不完整，原始快照已保留');
      }
    }
    // Older readers kept 0x06/02 only as a cu_file, even when it was the
    // only wallet observation. A current capture carries both forms.
    final projectedSlots = {
      for (final observation in restored.values)
        if (observation.view.record.sfi == 0x06)
          (
            observation.view.record.recordNumber,
            observation.view.record.rawHex.replaceAll(' ', '').toUpperCase(),
          ),
    };
    for (final (index, file) in snapshot.rawEvidence.indexed) {
      if (file['kind'] != 'cu_file' || file['sfi'] != '0x06') continue;
      final credit = _capturedRecharge(
        0x06,
        file['rawHex'],
        file['recordNumber'],
      );
      if (credit == null ||
          !projectedSlots.add((
            credit.record.recordNumber,
            credit.record.rawHex.replaceAll(' ', '').toUpperCase(),
          ))) {
        continue;
      }
      final path = 'rawEvidence[$index]';
      restored[path] = (view: credit, original: file);
    }
    final batchViews = restored.values.map((entry) => entry.view);
    final completeMetro = completeQingdaoMetroLinks(batchViews);
    // Only a complete pair recorded in this batch can supply directions.
    // Revalidate against the frozen observations, never today's reference data.
    if (batchViews.any((v) => v.inferredMetro != null) &&
        _hasLegacyWallet(snapshot.rawEvidence)) {
      final verified = inferCuMetroPairs(
        newestTransactions(batchViews, (v) => v.transactionTime),
      );
      completeMetro.addAll(
        completeCuMetroLinks(
          batchViews.where(
            (v) =>
                v.inferredMetro != null &&
                v.inferredMetro == verified[v] &&
                _matchesCapturedRail(v, snapshot.rawEvidence),
          ),
        ),
      );
    }
    final occurrences = <String, int>{};
    for (final entry in restored.entries) {
      final path = entry.key;
      final candidate = entry.value.view;
      final view = completeMetro.contains(candidate.metroLink?.id)
          ? candidate
          : candidate.withMetro();
      final fields = _map(entry.value.original)
        ..remove('qingdaoMetro')
        ..remove('regionName')
        ..remove('inferredMetro');
      final context = snapshot.context;
      final recharge = view.record is CjT331WalletRecharge;
      final raw = view.record.rawHex.replaceAll(' ', '').toUpperCase();
      final identity = jsonEncode(
        canonicalArchiveJson({
          // A legacy debit label, a raw-only capture, and an updated read
          // represent the same credit if the whole wallet row matches.
          'fields': recharge
              ? {'sfi': view.record.sfi, 'rawHex': raw}
              : {
                  ...fields,
                  'record': _map(fields['record'])..remove('recordNumber'),
                },
          'context': {
            'systemId': recharge && context.isShanghaiTunionWallet
                ? CardParserIds.shanghaiTunion
                : context.systemId,
            'applicationId': context.applicationId,
            'currencyCode': context.currencyCode,
            'minorUnitDigits': context.minorUnitDigits,
            'timeZoneOffsetMinutes': context.timeZoneOffsetMinutes,
            'clockBasis': context.clockBasis,
          },
          'cardCityCode': snapshot.cardCityCode,
        }),
      );
      // Rereads may move a transaction to a different slot. Preserve how
      // many identical observations coexist within each capture.
      final ordinal = occurrences.update(
        identity,
        (n) => n + 1,
        ifAbsent: () => 1,
      );
      final key = (identity, ordinal);
      final previous = records[key];
      if (previous == null) {
        records[key] = view;
      } else if (!conflictingMetro.contains(key) && view.metroLink != null) {
        if (previous.metroLink == null) {
          records[key] = previous.withMetro(
            qingdao: view.qingdaoMetro,
            inferred: view.inferredMetro,
          );
        } else if (previous.qingdaoMetro != view.qingdaoMetro ||
            previous.inferredMetro != view.inferredMetro) {
          conflictingMetro.add(key);
          records[key] = previous.withMetro();
        }
      }
      sources
          .putIfAbsent(key, () => [])
          .add(
            ArchiveRecordSource(
              batch.id,
              path,
              batch.storedParseVersion,
              entry.value.original,
            ),
          );
    }
  }
  return CuArchiveProjection(
    transactions: newestTransactions(records.values, (v) => v.transactionTime),
    sources: Map.unmodifiable({
      for (final entry in records.entries)
        entry.value: List<ArchiveRecordSource>.unmodifiable(
          sources[entry.key]!,
        ),
    }),
    issues: List.unmodifiable(issues),
  );
}

bool _hasLegacyWallet(List<Map<String, dynamic>> evidence) {
  final headers = <String>{
    for (final file in evidence)
      if (file['kind'] == 'cu_file' && file['sfi'] == '0x15')
        if (file['rawHex'] case final String raw)
          if (raw.replaceAll(' ', '').length == 60) raw.replaceAll(' ', ''),
  };
  final header = headers.singleOrNull;
  if (header == null || !RegExp(r'^[0-9a-fA-F]{60}$').hasMatch(header)) {
    return false;
  }
  final file = CityUnionFileParser.parse(
    CityUnionFileIds.publicBasicInfo,
    LocalHex.hexToBytes(header),
  );
  return file is CjT331PublicInfo &&
      file.walletProfile == CuWalletProfile.chongqingLegacy;
}

/// The saved direction is a hint. The original CU slot, clock, counter and
/// amount must still agree before it can remove a separate trip from view.
bool _matchesCapturedRail(
  CuTransactionView view,
  List<Map<String, dynamic>> evidence,
) {
  final record = view.record;
  final slot = record.recordNumber;
  final locations = view.location.candidates
      .map((e) => (e.kind, e.lineCode, e.stationCode, e.line, e.station))
      .toSet();
  if (slot == null || locations.length != 1) return false;
  final raw = record.rawHex.replaceAll(' ', '').toUpperCase();
  final source = evidence
      .where(
        (file) =>
            file['kind'] == 'cu_file' &&
            file['sfi'] == '0x18' &&
            file['recordNumber'] == slot,
      )
      .singleOrNull;
  final physical = source?['rawHex'];
  if (physical is! String ||
      physical.replaceAll(' ', '').toUpperCase() != raw) {
    return false;
  }
  final bytes = LocalHex.hexToBytes(raw);
  if (CityUnionFileParser.walletRecordKind(
        0x18,
        bytes,
        profile: CuWalletProfile.chongqingLegacy,
      ) !=
      CityUnionTransactionKind.consumption) {
    return false;
  }
  final decoded = CityUnionFileParser.parseWalletRecord(
    0x18,
    bytes,
    kind: CityUnionTransactionKind.consumption,
    recordNumber: slot,
    profile: CuWalletProfile.chongqingLegacy,
  );
  return decoded.sequence == record.sequence &&
      decoded.transactionType == record.transactionType &&
      decoded.amountRaw == record.amountRaw &&
      decoded.interpretedAmountFen == view.interpretedAmountFen &&
      decoded.transactionDate == record.transactionDate &&
      decoded.transactionTime == record.transactionTime &&
      CityUnionLookupRules.transactionTime(
            decoded.transactionDate,
            decoded.transactionTime,
          ) ==
          view.transactionTime;
}

CuTransactionView? _capturedRecharge(int sfi, Object? raw, Object? slot) {
  if (raw is! String || slot is! int || slot < 1 || slot > 255) return null;
  final hex = raw.replaceAll(' ', '');
  if (!RegExp(r'^[0-9a-fA-F]{46}$').hasMatch(hex)) return null;
  final bytes = [
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
  final kind = CityUnionFileParser.walletRecordKind(sfi, bytes);
  if (kind != CityUnionTransactionKind.recharge) return null;
  final record = CityUnionFileParser.parseWalletRecord(
    sfi,
    bytes,
    kind: CityUnionTransactionKind.recharge,
    recordNumber: slot,
  );
  if (!CityUnionFileParser.hasVerifiableWalletFields(record)) return null;
  final identity = CityUnionLookupRules.identifyTerminal(record.terminalHex);
  return CuTransactionView(
    record: record,
    transactionTime: CityUnionLookupRules.transactionTime(
      record.transactionDate,
      record.transactionTime,
    ),
    regionCode: identity?.regionCode,
    carrier: identity?.carrier,
    location: ReferenceMatch(ReferenceMatchStatus.unknown, const []),
  );
}

// CU stores a four-digit civil year at UTC+08. Check the instant before
// applying that offset, including values at the limits of Dart's DateTime.
final _firstCuMillis = DateTime.utc(1)
    .subtract(const Duration(hours: 8))
    .millisecondsSinceEpoch;
final _pastCuMillis = DateTime.utc(10000)
    .subtract(const Duration(hours: 8))
    .millisecondsSinceEpoch;

CuTransactionView _restoreView(Object? value) {
  final data = _map(value);
  final recordData = _map(data['record']);
  final sfi = _integer(data['sfi'], 1, 31);
  final raw = _string(recordData['rawHex']);
  if (!RegExp(r'^[0-9a-fA-F]{46}$').hasMatch(raw.replaceAll(' ', ''))) {
    throw const FormatException('CU raw record length');
  }
  final kindName = _string(recordData['recordKind']);
  final kind = CityUnionTransactionKind.values
      .where((value) => value.name == kindName)
      .firstOrNull;
  if (kind == null) throw const FormatException('CU record role');
  final recordNumber = recordData['recordNumber'];
  if (recordNumber != null) _integer(recordNumber, 1, 255);
  _integer(recordData['sequence'], 0, 65535);
  _integer(recordData['amountRaw'], 0, 0xFFFFFFFF);
  final transactionType = _string(recordData['transactionType']);
  if (!RegExp(r'^[0-9a-fA-F]{2}$').hasMatch(transactionType)) {
    throw const FormatException('CU transaction type');
  }
  _string(recordData['amountHex']);
  _string(recordData['fileLabel']);
  _string(recordData['transactionTypeName']);
  for (final field in [
    'terminalNumber',
    'transactionDate',
    'transactionTime',
  ]) {
    _optionalString(recordData[field]);
  }
  final errors = recordData['errors'];
  if (errors is! List || errors.any((error) => error is! String)) {
    throw const FormatException('CU record diagnostics');
  }
  final location = _map(data['location']);
  final statusName = _string(location['status']);
  final status = ReferenceMatchStatus.values
      .where((value) => value.name == statusName)
      .firstOrNull;
  if (status == null || location['candidates'] is! List) {
    throw const FormatException('CU captured location');
  }
  final candidates = (location['candidates'] as List)
      .map(_restoreStation)
      .toList();
  if (status == ReferenceMatchStatus.matched && candidates.isEmpty) {
    throw const FormatException('CU captured match cardinality');
  }
  final millis = data['timeUtcMillis'];
  if (millis != null && millis is! int) {
    throw const FormatException('CU timestamp');
  }
  final carrier = data['carrier'];
  if (carrier != null) _integer(carrier, 0, 65535);
  if ((sfi == 0x06 || sfi == 0x18) && transactionType == '02') {
    final credit = _capturedRecharge(sfi, raw, recordNumber);
    if (credit != null &&
        credit.record.sequence == recordData['sequence'] &&
        credit.record.amountRaw == recordData['amountRaw'] &&
        credit.record.terminalNumber == recordData['terminalNumber'] &&
        credit.record.transactionDate == recordData['transactionDate'] &&
        credit.record.transactionTime == recordData['transactionTime'] &&
        (millis == null ||
            millis == credit.transactionTime?.millisecondsSinceEpoch)) {
      return credit;
    }
  }
  final capturedMetro = data['qingdaoMetro'] ?? data['inferredMetro'];
  CuMetroLink? metro;
  if (sfi == 0x18 &&
      kind == CityUnionTransactionKind.consumption &&
      capturedMetro is Map) {
    final id = capturedMetro['id'];
    final isEntry = capturedMetro['isEntry'];
    if (id is String &&
        isEntry is bool &&
        RegExp(r'^[0-9A-F]{46}/[0-9A-F]{46}$').hasMatch(id)) {
      final side = isEntry ? id.substring(0, 46) : id.substring(47);
      if (side == raw.replaceAll(' ', '').toUpperCase()) {
        metro = (id: id, isEntry: isEntry);
      }
    }
  }
  return CuTransactionView(
    record: _CapturedCuRecord(Map.unmodifiable(recordData), sfi, kind),
    transactionTime:
        millis is int && millis >= _firstCuMillis && millis < _pastCuMillis
        ? DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true)
        : null,
    regionCode: _optionalString(data['regionCode']),
    regionName: _optionalString(data['regionName']),
    carrier: carrier as int?,
    qingdaoMetro: data['qingdaoMetro'] != null ? metro : null,
    inferredMetro: data['qingdaoMetro'] == null ? metro : null,
    location: ReferenceMatch(
      status,
      candidates,
      issue: _optionalString(location['issue']),
    ),
  );
}

Map<String, dynamic> _captureStation(StationCodeEntry entry) => {
  'code': entry.code,
  'type': entry.type,
  'line': entry.line,
  'station': entry.station,
  'system': entry.system,
  'kind': entry.kind,
  'datasetFile': entry.datasetFile,
  'lineCode': entry.lineCode,
  'stationCode': entry.stationCode,
  'sourceField': entry.sourceField,
  'sourceKey': entry.sourceKey,
  'rawValueJson': entry.rawValueJson,
  'lineKey': entry.lineKey,
  'userOverride': entry.userOverride,
  'overrideUpdatedAt': entry.overrideUpdatedAt,
};

/// The expert view only needs the station already associated with this
/// captured file. It must not rematch a terminal against today's database.
String? capturedCuStationLabel(Object? location) {
  if (location case {'status': 'matched', 'candidates': [final candidate]}) {
    try {
      return _restoreStation(candidate).displayLabel;
    } on FormatException {
      return null;
    }
  }
  return null;
}

StationCodeEntry _restoreStation(Object? value) {
  final data = _map(value);
  final override = data['userOverride'];
  if (override is! bool) throw const FormatException('CU station override');
  return StationCodeEntry(
    code: _string(data['code']),
    type: _optionalString(data['type']),
    line: _optionalString(data['line']),
    station: _optionalString(data['station']),
    system: _optionalString(data['system']),
    kind: _optionalString(data['kind']),
    datasetFile: _optionalString(data['datasetFile']),
    lineCode: _optionalString(data['lineCode']),
    stationCode: _optionalString(data['stationCode']),
    sourceField: _optionalString(data['sourceField']),
    sourceKey: _optionalString(data['sourceKey']),
    rawValueJson: _optionalString(data['rawValueJson']),
    lineKey: _optionalString(data['lineKey']),
    userOverride: override,
    overrideUpdatedAt: _optionalString(data['overrideUpdatedAt']),
  );
}

Map<String, dynamic> _map(Object? value) {
  if (value is! Map || value.keys.any((key) => key is! String)) {
    throw const FormatException('CU projection object');
  }
  return Map<String, dynamic>.from(value);
}

int _integer(Object? value, int minimum, int maximum) {
  if (value is! int || value < minimum || value > maximum) {
    throw const FormatException('CU projection integer');
  }
  return value;
}

String _string(Object? value) {
  if (value is! String) throw const FormatException('CU projection string');
  return value;
}

String? _optionalString(Object? value) => value == null ? null : _string(value);

/// Saved decoding is displayed verbatim; raw bytes remain available separately.
class _CapturedCuRecord implements CityUnionWalletTransaction {
  const _CapturedCuRecord(this.data, this.sfi, this.kind);
  final Map<String, dynamic> data;
  @override
  final int sfi;
  @override
  final CityUnionTransactionKind kind;
  @override
  String get rawHex => data['rawHex'] as String;
  @override
  String get fileLabel => data['fileLabel'] as String;
  @override
  int get sequence => data['sequence'] as int;
  @override
  int get amountRaw => data['amountRaw'] as int;
  @override
  String get amountHex => data['amountHex'] as String;
  @override
  int get transactionType =>
      int.parse(data['transactionType'] as String, radix: 16);
  @override
  String get transactionTypeName => data['transactionTypeName'] as String;
  @override
  String? get terminalNumber => data['terminalNumber'] as String?;
  @override
  String? get transactionDate => data['transactionDate'] as String?;
  @override
  String? get transactionTime => data['transactionTime'] as String?;
  @override
  int? get recordNumber => data['recordNumber'] as int?;
  @override
  List<CjField> get fields => const [];
  @override
  List<String> get errors => List<String>.unmodifiable(data['errors'] as List);
  @override
  Map<String, dynamic> toJson() => data;
}
