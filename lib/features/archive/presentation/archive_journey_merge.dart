import 'dart:convert';

import '../../../protocols/transit/card_parser.dart';
import '../../../protocols/transit/tunion/tunion_process_parser.dart';
import '../../reference_data/domain/tunion_terminal_decoder.dart';
import '../../transit_analysis/balance_interpretation.dart';
import '../../trips/journey_presentation.dart';
import '../../trips/trip_filters.dart';
import '../../trips/trip_card_presentation.dart';
import '../application/archive_history.dart';
import '../domain/captured_transaction_balance.dart';
import '../domain/card_session_snapshot.dart';
import 'archive_journey_identity.dart';
import 'archive_partial_capture_merge.dart';

typedef ArchiveJourney =
    JourneyPresentation<TripCardPresentation<ArchiveRecordKind>>;
typedef ArchiveJourneyEntry = TripCardPresentation<ArchiveRecordKind>;

/// A transaction operation and its partial-read witness both require the
/// same complete 0x18 bytes. A singleton can never match another occurrence.
/// Count the actual per-capture events, including duplicates in one batch.
/// Hidden process and application witnesses are handled independently.
Iterable<
  ({
    ArchiveJourneyEntry entry,
    String? operationKey,
    ArchiveTransactionObservation? observation,
  })
>
repeatedArchiveTransactions(
  Map<ArchiveJourneyEntry, ArchiveHistoryRecord> transactions,
) sync* {
  final byRaw = <String, List<ArchiveJourneyEntry>>{};
  for (final MapEntry(key: entry, value: record) in transactions.entries) {
    final raw = _hex(record.fields['rawHex']);
    if (raw == null || raw.length < 46) continue;
    (byRaw[raw] ??= []).add(entry);
  }
  for (final group in byRaw.values) {
    if (group.length < 2) continue;
    // Rolling histories often contain the exact same operation many times.
    // Reuse only the keys, and only for an exact match of all inputs. The
    // original source, role and money of each occurrence stay independent.
    String? previous;
    String? operationKey;
    ArchiveTransactionObservation? observation;
    for (final entry in group) {
      final record = transactions[entry]!;
      final event = entry.journeyEvent!;
      if (event.scopeKey == null || event.endpoint.time == null) continue;
      String? signature;
      if (group.length > 2 && record.sources.length == 1) {
        try {
          signature = jsonEncode([
            record.fields,
            record.context.toJson(),
            record.cardCityCode,
            record.sources.single.capturedParseVersion,
            event.scopeKey,
            event.cityCode,
            event.mode.name,
            event.role.name,
          ]);
        } on JsonUnsupportedObjectError {
          // Out-of-range values in ignored annotations must not prevent
          // projecting a supported operation. Fall back to its regular keys.
        }
      }
      if (signature == null || signature != previous) {
        operationKey = archiveJourneyOperationKey(
          record,
          side: null,
          event: event,
        );
        observation = archiveTransactionObservation(record, event: event);
        previous = signature;
      } else if (observation != null) {
        observation = ArchiveTransactionObservation(
          sources: record.sources,
          occurrenceIdentity: observation.occurrenceIdentity,
          identity: observation.identity,
          balanceFen: observation.balanceFen,
          balanceIsRecorded: observation.balanceIsRecorded,
          hasWalletMirror: observation.hasWalletMirror,
        );
      }
      yield (
        entry: entry,
        operationKey: operationKey,
        observation: observation,
      );
    }
  }
}

final _clockSeparators = RegExp('[T:-]');

/// Only compare across device offsets when all captured clock components
/// agree with the card bytes and the offset explains the epoch exactly.
/// This never changes event scope for pairing or the original evidence.
({String? scope, Map<String, dynamic> fields}) _operationFacts(
  ArchiveHistoryRecord record,
  JourneyEvent<dynamic> event,
  String raw, {
  String? side,
}) {
  final fields = record.fields;
  final original = (scope: event.scopeKey, fields: fields);
  final context = record.context;
  final wall = event.endpoint.time;
  if (wall == null ||
      !wall.isUtc ||
      context.timeZoneOffsetMinutes != null ||
      context.clockBasis != 'device-local-card-time-unverified' ||
      !CardParserIds.isTUnionFamily(archiveJourneySystemId(context))) {
    return original;
  }
  final times = fields['capturedTimes'];
  if (times is! Map<String, dynamic>) return original;
  final key = side == null ? 'time' : '${side}Time';
  final clock = times[key];
  if (clock is! Map<String, dynamic>) return original;
  final offset = clock['conversionOffsetMinutes'];
  final civil = wall.toIso8601String().replaceFirst('Z', '');
  // For 1A, the caller has independently decoded and checked this side,
  // including the BCD bytes, against the original application record.
  final bcd = switch (record.kind) {
    ArchiveRecordKind.transaction when raw.length == 46 => raw.substring(32),
    ArchiveRecordKind.process when raw.length == 96 => raw.substring(
      0x19 * 2,
      0x20 * 2,
    ),
    ArchiveRecordKind.rail
        when side != null &&
            raw.length >= (raw.startsWith('27') ? 128 : 85) * 2 =>
      fields['${key}Bcd'],
    ArchiveRecordKind.bus when side != null && raw.length >= 88 * 2 =>
      fields['${key}Bcd'],
    _ => null,
  };
  if (offset is! int ||
      offset.abs() > 14 * 60 ||
      clock['basis'] != 'parser-local-unverified' ||
      clock['civil'] != civil ||
      !civil.endsWith('.000') ||
      bcd != civil.substring(0, 19).replaceAll(_clockSeparators, '') ||
      fields[key] !=
          wall.millisecondsSinceEpoch -
              offset * Duration.millisecondsPerMinute) {
    return original;
  }
  return (
    scope: record.kind == ArchiveRecordKind.transaction
        ? 'tu-wallet-wall-clock'
        : 'tu-${record.kind.name}-wall-clock',
    fields: {
      ...fields,
      key: civil,
      'capturedTimes': {
        ...times,
        key: {...clock}..remove('conversionOffsetMinutes'),
      },
    },
  );
}

/// Unlike an operation key, this can witness an unclassified interrupted read.
/// City, mode and role remain strict in the normal journey merge below.
ArchiveTransactionObservation? archiveTransactionObservation(
  ArchiveHistoryRecord record, {
  required JourneyEvent<dynamic> event,
}) {
  final raw = _hex(record.fields['rawHex']);
  if (record.kind != ArchiveRecordKind.transaction ||
      raw == null ||
      raw.length < 46 ||
      event.scopeKey == null ||
      event.endpoint.time == null ||
      record.sources.isEmpty) {
    return null;
  }
  final balances = {
    for (final source in record.sources)
      capturedTransactionBalance(record.fields, source.capturedParseVersion),
  };
  if (balances.length != 1) return null;
  final balance = balances.single;
  final facts = _operationFacts(record, event, raw);
  final occurrence = {
    'scope': facts.scope,
    'cardCityCode': record.cardCityCode,
    'context': _identityContext(record),
    'rawHex': raw,
  };
  return ArchiveTransactionObservation(
    sources: record.sources,
    hasWalletMirror: switch (record.fields['location']) {
      {'ruleId': TerminalLocation.cuWalletMirrorRule} => true,
      _ => false,
    },
    occurrenceIdentity: jsonEncode(_canonical(occurrence)),
    identity: jsonEncode(
      _canonical({
        ...occurrence,
        'identity': {
          for (final field in facts.fields.entries)
            if (!_transactionAnnotations.contains(field.key) &&
                field.key != 'cityCode')
              field.key: field.key == 'rawHex' ? raw : field.value,
        },
      }),
    ),
    balanceFen: balance.fen,
    balanceIsRecorded: balance.isRecorded,
  );
}

/// Restrict extra 1A comparisons to complete records actually observed with
/// different offsets. Normal status changes still use the side-specific key.
Set<String> archiveApplicationClockVariants(
  List<ArchiveHistoryRecord> records,
) {
  final first = <String, int>{};
  final variants = <String>{};
  for (final record in records) {
    if ((record.kind != ArchiveRecordKind.rail &&
            record.kind != ArchiveRecordKind.bus) ||
        record.context.timeZoneOffsetMinutes != null) {
      continue;
    }
    final raw = record.fields['rawHex'];
    final times = record.fields['capturedTimes'];
    if (raw is! String || times is! Map) continue;
    for (final clock in times.values) {
      final offset = clock is Map ? clock['conversionOffsetMinutes'] : null;
      if (offset is int && (first[raw] ??= offset) != offset) {
        variants.add(raw);
      }
    }
  }
  return variants;
}

/// An operation witness, never a journey pairing rule. Raw bytes and captured
/// facts establish repeated observations; names, fares and array slots do not.
String? archiveJourneyOperationKey(
  ArchiveHistoryRecord record, {
  required String? side,
  required JourneyEvent<dynamic> event,
  Set<String>? deviceClockAliases,
}) {
  final raw = _hex(record.fields['rawHex']);
  if (raw == null || event.scopeKey == null || event.endpoint.time == null) {
    return null;
  }
  final facts = _operationFacts(record, event, raw);
  final fields = facts.fields;
  final Object identity;
  switch (record.kind) {
    case ArchiveRecordKind.transaction:
      if (raw.length < 46) return null;
      identity = {
        for (final field in fields.entries)
          if (!_transactionAnnotations.contains(field.key))
            field.key: field.key == 'rawHex' ? raw : field.value,
      };
    case ArchiveRecordKind.process:
      if (raw.length != 96) return null;
      identity = {
        for (final field in fields.entries)
          if (field.key != 'capturedDisplay')
            field.key: field.key == 'rawHex' ? raw : field.value,
      };
    case ArchiveRecordKind.rail:
    case ArchiveRecordKind.bus:
      // A mutable 1A record carries two operations. Validate its own side
      // against the original protocol payload, ignoring status/opposite side.
      if (side == null ||
          (event.role != JourneyEventRole.entry &&
              event.role != JourneyEventRole.exit &&
              !(record.kind == ArchiveRecordKind.bus &&
                  event.role == JourneyEventRole.single))) {
        return null;
      }
      final bytes = [
        for (var i = 0; i < raw.length; i += 2)
          int.parse(raw.substring(i, i + 2), radix: 16),
      ];
      const parser = TUnionProcessParser();
      final rail = record.kind == ArchiveRecordKind.rail;
      final parsedRail = rail ? parser.parseRailTransit(1, bytes) : null;
      final parsedBus = rail ? null : parser.parseBusTransit(2, bytes);
      if (parsedRail == null && parsedBus == null) return null;
      final captured = jsonDecode(
        CardSessionSnapshot(rails: [?parsedRail], buses: [?parsedBus]).encode(),
      ) as Map<String, dynamic>;
      final decoded =
          (captured[rail ? 'rails' : 'buses'] as List).single as Map;
      final parsedTime = side == 'entry'
          ? (parsedRail?.entryTime ?? parsedBus?.entryTime)
          : (parsedRail?.exitTime ?? parsedBus?.exitTime);
      if (parsedTime == null ||
          _civil(parsedTime) != _civil(event.endpoint.time!) ||
          _useful(decoded['${side}CityCode']) == null ||
          _useful(decoded['${side}TerminalId']) == null) {
        return null;
      }
      final ownFields = {
        for (final key in decoded.keys.cast<String>())
          if (key.startsWith(side) &&
              key != '${side}Time' &&
              !key.endsWith('Name'))
            key: decoded[key],
      };
      for (final field in ownFields.entries) {
        if (fields[field.key] != field.value) return null;
      }
      identity = {
        ...ownFields,
        'civil': _civil(parsedTime),
        // Unknown/custom source fields must not silently become equivalent.
        for (final field in fields.entries)
          if ((!decoded.containsKey(field.key) &&
                  field.key != 'capturedDisplay') ||
              field.key == 'issuerCustom' ||
              field.key == 'issuerCustomHex')
            field.key: field.value,
      };
  }
  final operation = {
    'kind': record.kind.name,
    'scope': facts.scope,
    'cardCityCode': record.cardCityCode,
    'context': _identityContext(record),
    'city': event.cityCode,
    'mode': event.mode.name,
    'role': event.role.name,
    'identity': identity,
  };
  if (deviceClockAliases != null && side != null) {
    final alias = _operationFacts(record, event, raw, side: side);
    if (alias.scope != facts.scope) {
      deviceClockAliases.add(
        jsonEncode(
          _canonical({
            ...operation,
            'scope': alias.scope,
            'rawHex': raw,
            'clock': alias.fields['capturedTimes']['${side}Time'],
            if (record.kind == ArchiveRecordKind.bus)
              'amountFen': record.fields['amountFen'],
          }),
        ),
      );
    }
  }
  return jsonEncode(_canonical(operation));
}

Map<String, dynamic> _identityContext(ArchiveHistoryRecord record) {
  final context = record.context;
  final system = archiveJourneySystemId(
    context,
    shanghaiRecharge: record.isShanghaiWalletRecharge,
  );
  final identity = {
    for (final field in context.toJson().entries)
      if (!const {
        'referencePackages',
        'observedFields',
        'captureDeviceOffsetMinutes',
        // Older captures of the same wallet lack this presentation hint.
        'displayCardType',
      }.contains(field.key))
        field.key: field.key == 'systemId' ? system : field.value,
  };
  final observation = identity['balanceInterpretation'];
  if (observation is! Map<String, dynamic>) return identity;
  try {
    if (observation['version'] != BalanceInterpretation.currentVersion ||
        BalanceInterpretation.fromJson(observation).semantics ==
            BalanceSemantics.unknown) {
      return identity;
    }
  } catch (_) {
    // Malformed/unknown monetary context never gains identity equivalence.
    return identity;
  }
  // These are current readings, not properties of an older card operation.
  // Product, semantics, serial, currencies and all unknown extensions remain.
  identity['balanceInterpretation'] = {
    for (final field in observation.entries)
      if (field.key != 'observedAmountMinor' &&
          field.key != 'accountBalanceMinor')
        field.key: field.key == 'parserId' && field.value == context.systemId
            ? system
            : field.key == 'verifiedAccountBalance' && field.value is Map
            ? {
                for (final verified in (field.value as Map).entries)
                  if (verified.key != 'amountMinor' &&
                      verified.key != 'evidenceSource')
                    verified.key: verified.value,
              }
            : field.value,
  };
  return identity;
}

const _transactionAnnotations = {
  'capturedDisplay',
  'cityName',
  'lineLabel',
  'stationLabel',
  'stationType',
  'appTypeName',
  'balanceAfterFen',
  'balanceAfterIsRecorded',
  'rideStatusName',
  'rideStatusSource',
  'isEntry',
  'displayProcessKey',
  'displayApplicationKey',
  'location',
  'stationConfidence',
  'matchedProcess',
};

// A complete match needs *both* endpoints. A single-sided match needs
// its only role. The last field isolates conflicting fact variants.
typedef _JourneyKey = (
  TripModeFilter,
  JourneyState,
  JourneyEventRole,
  String,
  String?,
  String?,
);

/// Every input has already been paired and financially checked inside one
/// original capture. This function only joins repeated presentations and never
/// runs the matcher or extends a balance ledger after combining evidence.
List<ArchiveJourney> mergeArchiveJourneys(
  List<ArchiveJourney> captures,
  Map<ArchiveJourneyEntry, Set<String>> operationKeys, {
  Map<ArchiveJourneyEntry, ArchiveTransactionObservation>
      transactionObservations =
      const {},
}) {
  Set<String> keys(ArchiveJourney journey, JourneyEventRole role) => {
    for (final event in journey.events)
      if (event.role == role) ...?operationKeys[event.payload],
  };
  JourneyEventRole? onlyRole(ArchiveJourney journey) {
    final roles = journey.events.map((event) => event.role).toSet();
    return roles.length == 1 ? roles.single : null;
  }

  final occurrences = <(String, String), Set<ArchiveJourney>>{};
  for (final journey in captures) {
    for (final event in journey.events) {
      for (final key in operationKeys[event.payload] ?? <String>{}) {
        for (final batch in event.sourceIds) {
          occurrences.putIfAbsent((batch, key), () => {}).add(journey);
        }
      }
    }
  }
  final ambiguous = {
    for (final candidates in occurrences.values)
      if (candidates.length > 1) ...candidates,
  };

  Iterable<_JourneyKey> matchKeys(ArchiveJourney journey, String? facts) sync* {
    if (ambiguous.contains(journey)) return;
    final mode = journey.mode;
    final state = journey.state;
    if (state == JourneyState.completed) {
      final role = journey.startsWithFareAdjustment
          ? JourneyEventRole.fareAdjustment
          : JourneyEventRole.entry;
      final exits = keys(journey, JourneyEventRole.exit);
      for (final start in keys(journey, role)) {
        for (final exit in exits) {
          yield (mode, state, role, start, exit, facts);
        }
      }
    } else {
      final role = onlyRole(journey);
      if (role == null) return;
      for (final key in keys(journey, role)) {
        yield (mode, state, role, key, null, facts);
      }
    }
  }

  // Each alias connects every observation in its bucket. Visit it once,
  // preserving breadth-first capture order even when several aliases match.
  Iterable<List<ArchiveJourney>> connectedGroups(
    List<ArchiveJourney> items, {
    bool splitFacts = false,
  }) sync* {
    final byKey = <_JourneyKey, List<int>>{};
    final byIndex = <List<_JourneyKey>>[];
    for (final (index, item) in items.indexed) {
      final matches = matchKeys(
        item,
        splitFacts ? _factsKey(item) : null,
      ).toList();
      byIndex.add(matches);
      for (final key in matches) {
        (byKey[key] ??= []).add(index);
      }
    }
    final visited = <int>{};
    for (var start = 0; start < items.length; start++) {
      if (!visited.add(start)) continue;
      final queue = [start];
      for (var i = 0; i < queue.length; i++) {
        final next = [
          for (final key in byIndex[queue[i]])
            for (final index in byKey.remove(key) ?? const <int>[])
              if (visited.add(index)) index,
        ];
        if (next.length > 1) next.sort();
        queue.addAll(next);
      }
      yield [for (final index in queue) items[index]];
    }
  }

  final groups = <List<ArchiveJourney>>[];
  for (final group in connectedGroups(captures.toSet().toList())) {
    final batches = <String>{};
    final uniqueCaptures = group.every((journey) {
      final sources = _batches(journey);
      final overlap = sources.any(batches.contains);
      batches.addAll(sources);
      return sources.isNotEmpty && !overlap;
    });
    if (group.length == 1) {
      groups.add(group);
    } else if (!uniqueCaptures) {
      groups.addAll(group.map((journey) => [journey]));
    } else if (_consistentFacts(group)) {
      groups.add(group);
    } else {
      // One conflicting historical observation must not expand every clean
      // repeat into its own card. Keep exact fact variants separate (including
      // null), then recompute connectivity within each variant: a different
      // balance/unknown bridge cannot establish equivalence for its neighbours.
      for (final variant in connectedGroups(group, splitFacts: true)) {
        if (_consistentFacts(variant)) {
          groups.add(variant);
        } else {
          groups.addAll(variant.map((journey) => [journey]));
        }
      }
    }
  }

  // Include even ambiguous completed rides in the candidate count. They
  // block an attachment; filtering them here would invent a unique match.
  final completed =
      <(TripModeFilter, JourneyEventRole, String), Set<List<ArchiveJourney>>>{};
  for (final group in groups) {
    if (group.first.state != JourneyState.completed) continue;
    for (final journey in group) {
      for (final event in journey.events) {
        for (final key in operationKeys[event.payload] ?? const <String>{}) {
          (completed[(journey.mode, event.role, key)] ??= {}).add(group);
        }
      }
    }
  }
  final absorbed = <List<ArchiveJourney>>{};
  final attachments = <List<ArchiveJourney>, List<List<ArchiveJourney>>>{};
  for (final group in groups) {
    if (group.first.state == JourneyState.completed ||
        group.any(ambiguous.contains)) {
      continue;
    }
    final role = onlyRole(group.first);
    if (role != JourneyEventRole.entry && role != JourneyEventRole.exit) {
      continue;
    }
    final matches = {
      for (final item in group)
        for (final key in keys(item, role!))
          ...?completed[(item.mode, role, key)],
    };
    if (matches.length != 1) continue;
    final target = matches.single;
    final targetBatches = {for (final item in target) ..._batches(item)};
    if (!target.any(ambiguous.contains) &&
        group.every((item) => !_batches(item).any(targetBatches.contains))) {
      attachments.putIfAbsent(target, () => []).add(group);
    }
  }
  // Validate all proposed observations together. Iterative absorption could
  // otherwise choose one of two conflicting balances by iteration order.
  for (final attachment in attachments.entries) {
    final additions = attachment.value.expand((group) => group).toList();
    final all = [...attachment.key, ...additions];
    if (_consistentFacts(all)) {
      attachment.key.addAll(additions);
      absorbed.addAll(attachment.value);
    }
  }
  final result = attachArchivePartialCaptures(
    [
      for (final group in groups)
        if (!absorbed.contains(group)) _combine(group),
    ],
    originalCaptures: captures,
    observations: transactionObservations,
  ).toList();
  result.sort((a, b) {
    DateTime? latest(ArchiveJourney journey) => journey.events
        .map((event) => event.endpoint.time)
        .whereType<DateTime>()
        .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    final aTime = latest(a);
    final bTime = latest(b);
    return aTime == null
        ? (bTime == null ? 0 : 1)
        : bTime == null
        ? -1
        : bTime.compareTo(aTime);
  });
  return List.unmodifiable(result);
}

bool _consistentFacts(List<ArchiveJourney> group) =>
    group
            .expand((journey) => journey.events)
            .map((event) => event.railAppTypeCode)
            .whereType<int>()
            .toSet()
            .length <=
        1 &&
    [
      (ArchiveJourney j) => j.amountText,
      (ArchiveJourney j) => j.fareAdjustmentAmountText,
      (ArchiveJourney j) => j.balanceAfterText,
      (ArchiveJourney j) => j.seatLabel,
    ].every(
      (field) => group.map(field).whereType<String>().toSet().length <= 1,
    );

String _factsKey(ArchiveJourney journey) {
  final railApps =
      journey.events
          .map((event) => event.railAppTypeCode)
          .whereType<int>()
          .toSet()
          .toList()
        ..sort();
  return jsonEncode([
    railApps,
    journey.amountText,
    journey.fareAdjustmentAmountText,
    journey.balanceAfterText,
    journey.seatLabel,
  ]);
}

Set<String> _batches(ArchiveJourney journey) => {
  for (final event in journey.events) ...event.sourceIds,
};

ArchiveJourney _combine(List<ArchiveJourney> group) {
  final preferred = group.first;
  String? known(String? Function(ArchiveJourney) field) =>
      group.map(field).whereType<String>().firstOrNull;
  return JourneyPresentation(
    events: List.unmodifiable([for (final journey in group) ...journey.events]),
    mode: preferred.mode,
    state: preferred.state,
    cityLabel: preferred.cityLabel,
    start: preferred.start,
    end: preferred.end,
    duration: preferred.duration,
    amountText: known((j) => j.amountText),
    fareAdjustmentAmountText: known((j) => j.fareAdjustmentAmountText),
    balanceAfterText: known((j) => j.balanceAfterText),
    seatLabel: known((j) => j.seatLabel),
  );
}

String? _hex(Object? value) {
  if (value is! String) return null;
  final normalized = value.replaceAll(RegExp(r'\s+'), '').toUpperCase();
  return normalized.isNotEmpty &&
          normalized.length.isEven &&
          RegExp(r'^[0-9A-F]+$').hasMatch(normalized) &&
          !RegExp(r'^[0F]+$').hasMatch(normalized)
      ? normalized
      : null;
}

String? _useful(Object? value) =>
    value is String &&
        value.isNotEmpty &&
        !RegExp(r'^[0F]+$', caseSensitive: false).hasMatch(value)
    ? value
    : null;

String _civil(DateTime time) =>
    '${time.year}-${time.month}-${time.day}-${time.hour}-${time.minute}-${time.second}';

Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return {for (final key in keys) key: _canonical(value[key])};
  }
  return value is List ? value.map(_canonical).toList() : value;
}
