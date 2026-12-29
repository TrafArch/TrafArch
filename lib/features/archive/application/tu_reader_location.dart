import 'dart:convert';

import '../../../protocols/transit/city_union/city_union_file_parser.dart';
import '../../../protocols/transit/city_union/city_union_models.dart';
import '../../../protocols/transit/local/local_hex.dart';
import '../../../protocols/transit/tunion/tunion_process_parser.dart';
import '../../../protocols/transit/tunion/tunion_reader.dart';
import '../../reference_data/data/city_union_lookup_rules.dart';
import '../../reference_data/data/tunion_knowledge_base.dart';
import '../../reference_data/domain/reference_match.dart';
import '../../reference_data/domain/station_codes.dart';
import '../../reference_data/domain/tu_cycle_station_resolver.dart';
import '../data/tu_reader_backup.dart';

export '../data/tu_reader_backup.dart' show tuReaderProtocolForAid;

const tuReaderLabel = 'TU-Reader 行旅录';

const _locationFields = {
  'tu_reader_rule',
  'tu_reader_reference',
  'tu_reader_reference_hash',
  'tu_reader_match_city_code',
  'tu_reader_match_city',
  'tu_reader_match_line',
  'tu_reader_match_station',
  'tu_reader_candidates',
  'city',
  'line',
  'station',
  'line_code',
  'station_code',
};

/// Restore the pre-lookup representation for backup comparisons only.
/// The complete source string, amounts and unknown fields remain in the key.
TuReaderFields tuReaderRecordEvidence(TuReaderFields row) {
  // An undecodable transaction has no protocol or reference version. Loading
  // a package can still change 'unavailable' to 'unknown' and add null keys.
  // Ignore only this empty lookup result. Keep the exact source JSON.
  if (row['source'] == tuReaderLabel &&
      !row.containsKey('tu_reader_protocol') &&
      row['tu_reader_status'] == 'unknown' &&
      row.containsKey('tu_reader_rule') &&
      row.containsKey('tu_reader_reference') &&
      _locationFields.every((key) => row[key] == null)) {
    final originals = tuReaderOriginals(row);
    if (originals.isNotEmpty &&
        jsonEncode(originals) == row['tu_reader_originals'] &&
        originals.every((source) {
          final data = source['data'] as Map;
          return tuReaderText(source['cardId']) != null &&
              data['row_id'] is int &&
              data['app_id'] is int &&
              tuReaderHex(source['selectedAid']) != null &&
              tuReaderSfi(source['sfi']) != null &&
              data['sfi'] == source['sfi'] &&
              tuReaderText(source['hex']) != null &&
              data['hex'] == source['hex'];
        })) {
      return _beforeLookup(row);
    }
    return row;
  }
  if (row['source'] != tuReaderLabel ||
      !const {'TU', 'CU'}.contains(row['tu_reader_protocol']) ||
      !const {
        'station',
        'partial',
        'ambiguous',
        'unknown',
      }.contains(row['tu_reader_status']) ||
      tuReaderText(row['tu_reader_reference']) == null ||
      _locationFields.any((key) => row[key] != null && row[key] is! String)) {
    return row;
  }
  final originals = tuReaderOriginals(row);
  if (originals.isEmpty ||
      originals.any(
        (source) =>
            tuReaderText(source['cardId']) == null ||
            source['data']['row_id'] is! int ||
            tuReaderProtocolForAid(tuReaderHex(source['selectedAid'])) !=
                row['tu_reader_protocol'] ||
            tuReaderHex(source['hex']) == null,
      )) {
    return row;
  }
  return _beforeLookup(row);
}

TuReaderFields _beforeLookup(TuReaderFields row) => Map.of(row)
  ..removeWhere((key, _) => _locationFields.contains(key))
  ..['tu_reader_status'] = 'unavailable';

typedef TuReaderWalletKey = (String, int, String);

TuReaderWalletKey? tuReaderWalletKey(TuReaderFields source) {
  final aid = tuReaderHex(source['selectedAid']);
  final sfi = tuReaderSfi(source['sfi']);
  final hex = tuReaderHex(source['hex']);
  if (aid == null || sfi == null || hex == null) return null;
  return (aid, sfi, hex);
}

/// Match only unique original records in the same wallet file and civil day.
/// Equal-looking charges without an unambiguous raw witness stay independent.
Map<int, T> pairTuReaderWalletRows<T extends Object>(
  Iterable<(TuReaderWalletKey, String?, T)> native,
  List<Map<String, dynamic>> imported,
) {
  final byKey = <TuReaderWalletKey, List<(String?, T)>>{};
  for (final (key, day, target) in native) {
    (byKey[key] ??= []).add((day, target));
  }
  final imports = <TuReaderWalletKey, List<int>>{};
  for (final (index, row) in imported.indexed) {
    final keys = {
      for (final source in tuReaderOriginals(row)) ?tuReaderWalletKey(source),
    };
    if (keys.singleOrNull case final key?) (imports[key] ??= []).add(index);
  }
  return {
    for (final entry in imports.entries)
      if (entry.value.singleOrNull case final index?)
        if (byKey[entry.key]?.singleOrNull case (final String day, final target))
          if (tuReaderDay(imported[index]['time']) == day) index: target,
  };
}

String? tuReaderDay(Object? time) =>
    time is String && time.length >= 10 ? time.substring(0, 10) : null;

String _clock(DateTime time) => time.toIso8601String().substring(0, 19);
String _money(int fen) =>
    '${fen < 0 ? '-' : '+'}¥${fen.abs() ~/ 100}.${(fen.abs() % 100).toString().padLeft(2, '0')}';

String? _civil(Object? value) {
  final time = tuReaderText(value)?.replaceFirst(' ', 'T');
  if (time == null || time.length != 19) return null;
  final parsed = DateTime.tryParse('${time}Z');
  return parsed != null && _clock(parsed) == time ? time : null;
}

const _transactionFields = {
  'source',
  'tu_reader_originals',
  'time',
  'time_basis',
  'record_type',
  'currency',
  'amount_raw',
  'amount_unit',
  'amount',
  'terminal',
  'seq',
  'tu_reader_status',
  'tu_reader_protocol',
  'tu_reader_recharge',
  'tu_reader_terminal_hex',
  'tu_reader_wallet_transaction',
  'tu_reader_amount_fen',
  'tu_reader_app_type',
  'tu_reader_city_code',
  'tu_reader_location_code',
  ..._locationFields,
};

TuReaderFields _describe(TuReaderFields row) {
  final originals = tuReaderOriginals(row);
  final decoded = _forSources(originals);
  final amount = decoded['tu_reader_amount_fen'];
  return {
    'source': tuReaderLabel,
    'tu_reader_originals': row['tu_reader_originals'],
    ..._dbDate(originals),
    ...decoded,
    if (decoded['time'] != null) 'time_basis': '源交易本地时间',
    if (amount is int) ...{
      'currency': 'CNY',
      'amount_raw': decoded['amount_raw'] ?? amount.toString(),
      'amount_unit': '分',
      'amount': amount == 0 && decoded['tu_reader_recharge'] != true
          ? '乘车'
          : _money(amount),
    },
    // Preserve extensions on this occurrence, even when two rows have
    // identical source bytes. Known, now absent fields must not linger.
    for (final entry in row.entries)
      if (!_transactionFields.contains(entry.key)) entry.key: entry.value,
  };
}

TuReaderFields _dbDate(List<TuReaderFields> originals) {
  for (final source in originals) {
    final day = tuReaderText((source['data'] as Map)['resolved_date']);
    if (day != null && RegExp(r'^\d{8}$').hasMatch(day)) {
      final date =
          '${day.substring(0, 4)}-${day.substring(4, 6)}-${day.substring(6)}';
      if (_civil('${date}T00:00:00') != null) {
        return {'time': date, 'time_basis': '源归档日期'};
      }
    }
  }
  return const {};
}

/// For the same source row only, an absent archive date can be checked
/// against the date decoded from the complete wallet transaction itself.
Object? tuReaderSourceDay(TuReaderFields source) {
  final data = source['data'] as Map;
  final day = data['resolved_date'];
  if (day != null) return day;
  final raw = tuReaderHex(source['hex']);
  if (raw == null ||
      raw.length != 46 ||
      raw != tuReaderHex(data['hex']) ||
      tuReaderSfi(source['sfi']) != tuReaderSfi(data['sfi'])) {
    return null;
  }
  final transaction = _forSources([source]);
  if (transaction['tu_reader_wallet_transaction'] != true) return null;
  return tuReaderDay(transaction['time'])?.replaceAll('-', '');
}

TuReaderFields _forSources(List<TuReaderFields> originals) {
  for (final source in originals) {
    final key = tuReaderWalletKey(source);
    if (key == null) continue;
    final (aid, sfi, raw) = key;
    final protocol = tuReaderProtocolForAid(aid);
    if (protocol == null) continue;
    final bytes = LocalHex.hexToBytes(raw);
    if (protocol == 'CU') {
      final kind = CityUnionFileParser.walletRecordKind(sfi, bytes);
      if (kind == null) continue;
      final tx = CityUnionFileParser.parseWalletRecord(
        sfi,
        bytes,
        kind: kind,
        recordNumber: 0,
      );
      if (!CityUnionFileParser.hasVerifiableWalletFields(tx)) continue;
      final amount = tx.interpretedAmountFen;
      final recharge = kind == CityUnionTransactionKind.recharge;
      return {
        'tu_reader_protocol': protocol,
        'record_type': recharge ? '充值' : '消费',
        'tu_reader_recharge': recharge,
        'terminal': tx.terminalNumber,
        'tu_reader_terminal_hex': tx.terminalHex,
        'seq': tx.sequence,
        'tu_reader_wallet_transaction': true,
        'time': ?_civil('${tx.transactionDate}T${tx.transactionTime}'),
        'tu_reader_amount_fen': amount,
        'amount_raw': tx.amountRaw.toString(),
      };
    }
    if (sfi == 0x1e) {
      final tx = const TUnionProcessParser().parseCycleTrip(bytes);
      if (tx == null) continue;
      return {
        'tu_reader_protocol': protocol,
        'record_type': tx.isRecharge
            ? '充值'
            : tx.isBus
            ? '公交'
            : tx.isCityRail
            ? '地铁'
            : '过程记录',
        'time': _clock(tx.time),
        'terminal': tx.terminalId,
        'tu_reader_recharge': tx.isRecharge,
        'tu_reader_app_type': tx.appTypeCode,
        'tu_reader_city_code': tx.cityCode,
        'tu_reader_location_code': tx.lineStationCode,
        if (tx.isRecharge || (tx.isConsume && tx.amountFen > 0))
          'tu_reader_amount_fen': tx.isRecharge ? tx.amountFen : -tx.amountFen,
      };
    }
    if (sfi == 0x18 && bytes.length == 23) {
      final tx = CommonUnitTu.decodeWalletTransaction(bytes, recordNumber: 0);
      if (tx == null) continue;
      return {
        'tu_reader_protocol': protocol,
        'record_type': tx.isRecharge
            ? '充值'
            : tx.isConsume
            ? '消费'
            : '交易',
        'time': _clock(tx.time),
        'terminal': tx.terminalId,
        'seq': tx.sequence,
        'tu_reader_wallet_transaction': true,
        'tu_reader_recharge': tx.isRecharge,
        if (tx.isRecharge || tx.isConsume)
          'tu_reader_amount_fen': tx.isRecharge ? tx.amountFen : -tx.amountFen,
      };
    }
  }
  return const {};
}

TuReaderFields matchTuReaderLocation(
  TuReaderFields row,
  KnowledgeBase? knowledge,
) {
  final result = _describe(row);
  if (result['tu_reader_recharge'] == true || result['record_type'] == '充值') {
    return {...result, 'tu_reader_status': 'not_applicable'};
  }
  final protocol = result['tu_reader_protocol'] as String?;
  if (knowledge == null ||
      (protocol != null && !knowledge.packageVersions.containsKey(protocol))) {
    return {...result, 'tu_reader_status': 'unavailable'};
  }

  var status = 'unknown';
  String? code;
  String? rule;
  StationCodeEntry? entry;
  final candidates = <StationCodeEntry>[];
  if (protocol == 'CU') {
    final clock = result['time'] as String?;
    final identity = CityUnionLookupRules.identifyTerminal(
      (result['tu_reader_terminal_hex'] ?? result['terminal']) as String?,
    );
    if (identity?.carrier != null) {
      code = identity!.regionCode;
      if (code != null) {
        final type = identity.carrier;
        final match = knowledge.cuTerminals.resolve(
          identity.terminal,
          CuLookupContext(
            regionCode: code,
            decodedCarrierType: type,
            transactionTime: clock == null || clock.length != 19
                ? null
                : CityUnionLookupRules.transactionTime(
                    clock.substring(0, 10),
                    clock.substring(11),
                  ),
            busLookupEnabled: true,
          ),
        );
        status = match.status.name;
        entry = match.value;
        candidates.addAll(match.candidates);
        rule = 'CU 终端索引';
      }
    }
  }
  if ((protocol, result['tu_reader_location_code']) case (
    'TU',
    final String field,
  )) {
    code = tuReaderText(result['tu_reader_city_code']);
    if (code == '0000') code = null;
    if (code != null) {
      final match = resolveTuCycleStation(
        stations: knowledge.stationCodes,
        lookup: knowledge.tuLookup,
        cityCode: code,
        field: field,
        appType: result['tu_reader_app_type'] as int?,
        terminalId: result['terminal'] as String?,
        time: DateTime.tryParse('${result['time']}'),
      );
      status = switch (match.confidence) {
        StationMatchConfidence.exact => 'matched',
        StationMatchConfidence.unmatched => 'unknown',
        StationMatchConfidence.ambiguous => 'ambiguous',
        StationMatchConfidence.unavailable => 'unavailable',
      };
      if (status == 'matched') entry = match.entry;
      candidates.addAll(match.candidates);
      rule = 'TU 过程记录';
    }
  }
  final city = code == null
      ? null
      : switch (protocol) {
          'TU' => knowledge.cities.lookup(code)?.name,
          'CU' =>
            knowledge.cuCities?.lookup(code)?.name ??
                knowledge.cityUnionCards.lookup(code)?.city,
          _ => null,
        };
  final station = tuReaderText(entry?.station);
  final line = tuReaderText(entry?.line);
  if (status == 'matched' || status == 'unknown') {
    status = station != null
        ? 'station'
        : city != null || line != null
        ? 'partial'
        : 'unknown';
  }
  return {
    ...result,
    'tu_reader_status': status,
    'tu_reader_rule': rule,
    'tu_reader_reference': knowledge.packageVersions[protocol],
    'tu_reader_reference_hash': knowledge.packageHashes[protocol],
    'tu_reader_match_city_code': code,
    'tu_reader_match_city': city,
    'tu_reader_match_line': line,
    'tu_reader_match_station': station,
    if (candidates.isNotEmpty)
      'tu_reader_candidates': jsonEncode([
        for (final item in candidates)
          {
            'line': item.line,
            'station': item.station,
            'key': item.sourceKey ?? item.code,
            'field': item.sourceField,
          },
      ]),
    'city': city,
    'line': line,
    'station': station,
    if (entry?.lineCode != null) 'line_code': entry!.lineCode,
    if (entry?.stationCode != null) 'station_code': entry!.stationCode,
  };
}

String tuReaderStatusLabel(Object? value) => switch (value) {
  'station' => '已匹配站点',
  'partial' => '已匹配城市或线路',
  'ambiguous' => '存在歧义',
  'unavailable' => '待匹配',
  'not_applicable' => '无需匹配地点',
  _ => '未匹配地点',
};
