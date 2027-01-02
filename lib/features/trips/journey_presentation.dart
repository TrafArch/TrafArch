import '../reference_data/domain/rail_visual_evidence.dart';
import 'trip_filters.dart';

/// A role established by record evidence, never by a zero or positive amount.
enum JourneyEventRole { entry, exit, single, unknown, fareAdjustment }

enum JourneyState { completed, inProgress, single, incomplete }

/// Source family used only to preserve and rank verified duplicate sides.
enum JourneyEvidenceSource { unknown, transaction, cycle, application }

JourneyEventRole journeyProcessRole(int journeyTypeCode, TripModeFilter mode) =>
    switch (journeyTypeCode) {
      0x01 || 0x03 => JourneyEventRole.entry,
      0x02 || 0x04 => JourneyEventRole.exit,
      0x07 ||
      0x08 when mode == TripModeFilter.rail => JourneyEventRole.fareAdjustment,
      0x05 || 0x06 when mode == TripModeFilter.bus => JourneyEventRole.single,
      _ => JourneyEventRole.unknown,
    };

JourneyEventRole? journeyStatusRole(String? status, TripModeFilter mode) =>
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

// The station map owner is independent of the acquirer and remote-use evidence.
String? mappedJourneyCityCode(String? value) {
  final city = journeyText(value);
  return city != null &&
          RegExp(r'^[0-9]{4}$').hasMatch(city) &&
          city != '0000' &&
          city != '9999'
      ? city
      : null;
}

String? journeyCityLabel(String? value) =>
    value != null && value.length > 1 && value.endsWith('市')
    ? value.substring(0, value.length - 1)
    : value;

String? journeyIdentifier(String? value) {
  final text = value?.trim();
  return text == null || text.isEmpty || RegExp(r'^0+$|^[Ff]+$').hasMatch(text)
      ? null
      : text;
}

String? journeyBusStation(
  String? value, {
  bool rawHex = false,
  bool rawCode = false,
}) {
  final text = journeyText(value);
  if (text == null || RegExp(r'^0+$').hasMatch(text)) return null;
  final ordinal = RegExp(r'^第(\d+)站$').firstMatch(text);
  if (ordinal != null) {
    final number = int.tryParse(ordinal.group(1)!);
    return number == null || number == 0 ? null : '站点$number';
  }
  // Only the 1A single-byte field has a generic hexadecimal ordinal meaning.
  // Unresolved 1E/transaction codes retain leading zeros and city semantics.
  if (rawHex && RegExp(r'^[0-9A-Fa-f]{1,2}$').hasMatch(text)) {
    final number = int.parse(text, radix: 16);
    return number == 0 ? null : '站点$number';
  }
  if (rawCode && RegExp(r'^[0-9A-Fa-f]+$').hasMatch(text)) {
    return '站点$text';
  }
  return text;
}

/// Only call for a label established by a city decoder or reference lookup.
/// Encoded fallbacks must retain their original spelling and leading zeros.
String? formatJourneyBusLine(String? decodedLabel) {
  final label = decodedLabel?.trim();
  if (label == null || label.isEmpty) return null;
  return RegExp(r'^[1-9][0-9]*$').hasMatch(label) ? '$label路' : label;
}

/// User-confirmed fare rule: Daxing Airport Express business travel is CNY 50.
/// No rule is currently enabled for Shenzhen line 11 or other fare amounts.
const daxingBusinessSeat = '商务座';

String? journeySeatLabel({
  required String? line,
  required int? amountFen,
  required bool isConsume,
  required String? currencyCode,
}) =>
    isConsume &&
        currencyCode == 'CNY' &&
        const {'大兴机场线', '北京地铁大兴机场线', '北京大兴机场线'}.contains(line?.trim()) &&
        amountFen == 5000
    ? daxingBusinessSeat
    : null;

/// A separately resolved end of a journey. Missing values remain missing.
class JourneyEndpoint {
  const JourneyEndpoint({
    this.line,
    this.station,
    this.time,
    this.timeText,
    this.locationCityCode,
    this.locationCityLabel,
    this.railVisual,
  });

  final String? line;
  final String? station;

  /// Verified native station-map owner, not a rewrite of the acquirer city or
  /// a claim about a station's physical administrative boundary.
  final String? locationCityCode;
  final String? locationCityLabel;
  final JourneyRailVisualEndpoint? railVisual;

  /// A coordinate in the event's captured display clock. Archive adapters may
  /// use a UTC DateTime container for unverified civil-time arithmetic; this
  /// value is not an exported UTC instant. Pair only within the same scope.
  final DateTime? time;
  final String? timeText;
}

/// Original 1E monetary fields and their own verified capture coordinates.
/// These values remain record balances until local evidence proves their role.
class JourneyProcessBalanceEvidence {
  const JourneyProcessBalanceEvidence({
    required this.recordedFen,
    required this.amountFen,
    required this.currencyCode,
    required this.currencySymbol,
    required this.positions,
    this.minorUnitDigits = 2,
    this.balanceOffsetFen = 0,
  });

  final int recordedFen;
  final int amountFen;
  final String? currencyCode;
  final String currencySymbol;
  final Map<String, int> positions;
  final int minorUnitDigits;

  /// Presentation offset only; ledger checks continue to use captured values.
  final int balanceOffsetFen;

  String format(int fen) =>
      '$currencySymbol${((fen + balanceOffsetFen) / 100).toStringAsFixed(2)}';
}

/// Display-only event; [payload] retains the authoritative details and actions.
/// [scopeKey] identifies card/wallet/application/currency/clock context, while
/// [sourceIds] contains capture batch IDs. Unknown context cannot establish a pair.
class JourneyEvent<T> {
  const JourneyEvent({
    required this.payload,
    required this.mode,
    required this.role,
    this.endpoint = const JourneyEndpoint(),
    this.scopeKey,
    this.sourceIds = const {},
    this.cityCode,
    this.cityLabel,
    this.sequence,
    this.isWalletRecharge = false,
    this.railAppTypeCode,
    this.processPositions = const {},
    this.applicationRecordId,
    this.evidenceSource = JourneyEvidenceSource.unknown,
    this.amountText,
    this.balanceAfterText,
    this.confirmedBalanceFen,
    this.walletDeltaFen,
    this.processBalance,
    this.seatLabel,
  });

  final T payload;
  final TripModeFilter mode;
  final JourneyEventRole role;
  final JourneyEndpoint endpoint;
  final String? scopeKey;
  final Set<String> sourceIds;
  final String? cityCode;
  final String? cityLabel;
  final int? sequence;

  /// Explicit wallet transaction type, independent of balance reconstruction.
  final bool isWalletRecharge;

  /// Original rail application classification, separate from wallet scope.
  /// Metro and suburban railway cannot form the two halves of one ride.
  final int? railAppTypeCode;

  /// Positive original 0x1E record slots, keyed by their capture batch ID.
  /// These are not transaction sequence numbers or filtered list positions.
  final Map<String, int> processPositions;
  final String? applicationRecordId;
  final JourneyEvidenceSource evidenceSource;
  final String? amountText;

  /// Confirmed balance after this operation, excluding uninterpreted record balances.
  final String? balanceAfterText;
  final int? confirmedBalanceFen;

  /// Signed effect of an explicitly identified 0x18 recharge/consume operation.
  /// Unknown types remain null. Only confirmed same-capture balances may close
  /// a local 1E interval; this is never an anchor for extending the 1E ledger.
  final int? walletDeltaFen;
  final JourneyProcessBalanceEvidence? processBalance;
  final String? seatLabel;

  String? get displayCityCode =>
      mappedJourneyCityCode(endpoint.locationCityCode) ??
      _journeyCityCode(cityCode);

  String? get displayCityLabel =>
      mappedJourneyCityCode(endpoint.locationCityCode) == null
      ? journeyText(cityLabel)
      : journeyText(endpoint.locationCityLabel) ??
            (displayCityCode == _journeyCityCode(cityCode)
                ? journeyText(cityLabel)
                : null);

  JourneyEvent<R> withPayload<R>(R payload) => JourneyEvent<R>(
    payload: payload,
    mode: mode,
    role: role,
    endpoint: endpoint,
    scopeKey: scopeKey,
    sourceIds: sourceIds,
    cityCode: cityCode,
    cityLabel: cityLabel,
    sequence: sequence,
    isWalletRecharge: isWalletRecharge,
    railAppTypeCode: railAppTypeCode,
    processPositions: processPositions,
    applicationRecordId: applicationRecordId,
    evidenceSource: evidenceSource,
    amountText: amountText,
    balanceAfterText: balanceAfterText,
    confirmedBalanceFen: confirmedBalanceFen,
    walletDeltaFen: walletDeltaFen,
    processBalance: processBalance,
    seatLabel: seatLabel,
  );
}

/// A reversible projection; each source event appears exactly once in the output.
/// Single/unknown events expose their location through [events], without claiming
/// that it is an entry or exit endpoint.
class JourneyPresentation<T> {
  const JourneyPresentation({
    required this.events,
    required this.mode,
    required this.state,
    this.cityLabel,
    this.start,
    this.end,
    this.duration,
    this.amountText,
    this.fareAdjustmentAmountText,
    this.balanceAfterText,
    this.seatLabel,
    this.additionalRailVisualWitnesses = const {},
  });

  final List<JourneyEvent<T>> events;
  final TripModeFilter mode;
  final JourneyState state;
  final String? cityLabel;
  final JourneyEndpoint? start;
  final JourneyEndpoint? end;
  final Duration? duration;
  final String? amountText;
  final String? fareAdjustmentAmountText;
  final String? balanceAfterText;
  final String? seatLabel;

  /// Linked witnesses whose display rows were deduplicated. Their raw rail
  /// reference keys can still veto a choice made from other captures.
  final Map<JourneyEventRole, Set<JourneyRailVisualEndpoint>>
  additionalRailVisualWitnesses;

  JourneyRailVisualEndpoint? railVisualForRole(JourneyEventRole role) =>
      agreedRailVisualEndpoint([
        ...?additionalRailVisualWitnesses[role],
        for (final event in events)
          if (event.role == role) event.endpoint.railVisual,
      ]);

  /// A correction point is known, but the actual entry place/time is not.
  bool get startsWithFareAdjustment =>
      start != null && events.first.role == JourneyEventRole.fareAdjustment;

  /// Endpoint cities describe acceptance, independently of the issuing city.
  /// Unknown city placeholders do not establish a cross-city journey.
  bool get isCrossCity {
    // Several retained source records can describe one operation. Without
    // both ends, their different city fields do not prove a cross-city ride.
    if (state != JourneyState.completed) return false;
    String? endpointCity(JourneyEndpoint? endpoint) {
      if (endpoint == null) return null;
      final mapped = mappedJourneyCityCode(endpoint.locationCityCode);
      if (mapped != null) return mapped;
      for (final event in events) {
        if (identical(event.endpoint, endpoint)) return event.displayCityCode;
      }
      return null;
    }

    final startCity = endpointCity(start);
    final endCity = endpointCity(end);
    // A folded alias can lack newer display metadata. Only the two selected
    // endpoints describe the journey; its retained evidence is not extra stops.
    if (startCity != null && endCity != null) return startCity != endCity;
    return events
            .map((event) => event.displayCityCode)
            .whereType<String>()
            .toSet()
            .length >
        1;
  }
}

/// Pairs explicit application halves or consecutive ride events. Only verified
/// wallet recharges may separate otherwise consecutive rail endpoints.
/// Input order is evidence: callers must provide the complete unfiltered stream.
List<JourneyPresentation<T>> projectJourneys<T>(
  Iterable<JourneyEvent<T>> events,
) {
  final operations = _journeyOperations(events.toList(growable: false));
  final source = [for (final operation in operations) operation.event];
  final consumed = <int>{};
  final ambiguousApplication = <int>{};
  final projected = <(int, JourneyPresentation<T>)>[];
  final ledger = _ProcessLedger(source);
  final applicationGroups = <(String?, String), List<int>>{};
  for (var i = 0; i < source.length; i++) {
    final event = source[i];
    ledger.indexSlots(event);
    final id = journeyText(event.applicationRecordId);
    if (id != null) {
      applicationGroups.putIfAbsent((event.scopeKey, id), () => []).add(i);
    }
  }

  void pair(int entryIndex, int exitIndex) {
    consumed.addAll([entryIndex, exitIndex]);
    final entry = source[entryIndex];
    final exit = source[exitIndex];
    final adjustment = entry.role == JourneyEventRole.fareAdjustment;
    if (!adjustment) ledger.completedPairs.add((entry, exit));
    projected.add((
      entryIndex < exitIndex ? entryIndex : exitIndex,
      JourneyPresentation<T>(
        events: List.unmodifiable([
          ...operations[entryIndex].evidence,
          ...operations[exitIndex].evidence,
        ]),
        mode: entry.mode,
        state: JourneyState.completed,
        cityLabel: entry.displayCityCode == exit.displayCityCode
            ? entry.displayCityLabel ?? exit.displayCityLabel
            : null,
        start: entry.endpoint,
        end: exit.endpoint,
        duration: adjustment
            ? null
            : exit.endpoint.time!.difference(entry.endpoint.time!),
        amountText: exit.amountText,
        fareAdjustmentAmountText: adjustment ? entry.amountText : null,
        balanceAfterText:
            exit.balanceAfterText ??
            (adjustment ? null : ledger.pairedBalanceText(entry, exit)),
        seatLabel: journeyText(exit.seatLabel),
      ),
    ));
  }

  // Both halves must uniquely identify the same application record. Multiple
  // candidates never become a first-match choice, even if a sequence happens
  // to be consecutive later in the stream.
  for (final indexes in applicationGroups.values) {
    final entries = indexes
        .where((i) => source[i].role == JourneyEventRole.entry)
        .toList();
    final exits = indexes
        .where((i) => source[i].role == JourneyEventRole.exit)
        .toList();
    if (entries.length > 1 || exits.length > 1) {
      ambiguousApplication.addAll(indexes);
      continue;
    }
    if (entries.length == 1 &&
        exits.length == 1 &&
        _compatible(source[entries.single], source[exits.single])) {
      pair(entries.single, exits.single);
    }
  }

  // Never filter the source: consumed, ambiguous and untimed events are barriers.
  for (var i = 0; i + 1 < source.length; i++) {
    if (source[i].isWalletRecharge) continue;
    var j = i + 1;
    while (j < source.length &&
        source[j].isWalletRecharge &&
        !consumed.contains(j) &&
        !ambiguousApplication.contains(j)) {
      j++;
    }
    if (j == source.length) break;
    if (consumed.contains(i) ||
        consumed.contains(j) ||
        ambiguousApplication.contains(i) ||
        ambiguousApplication.contains(j)) {
      continue;
    }
    final entryIndex = _isJourneyStart(source[i].role) ? i : j;
    final exitIndex = entryIndex == i ? j : i;
    final entry = source[entryIndex];
    final exit = source[exitIndex];
    if (!_compatible(entry, exit)) continue;
    final entrySequence = entry.sequence;
    final exitSequence = exit.sequence;
    var consecutiveTransaction =
        entrySequence != null &&
        exitSequence != null &&
        entrySequence >= 0 &&
        exitSequence == entrySequence + 1;
    Set<String>? rechargeBatches;
    if (j > i + 1) {
      if (entry.role != JourneyEventRole.entry ||
          entry.mode != TripModeFilter.rail ||
          entry.displayCityCode != exit.displayCityCode ||
          _journeyCityCode(entry.cityCode) != _journeyCityCode(exit.cityCode)) {
        continue;
      }
      final step = entryIndex < exitIndex ? 1 : -1;
      final recharges = [
        for (var k = entryIndex + step; k != exitIndex; k += step) source[k],
      ];
      rechargeBatches = _rechargeIntervalBatches(entry, exit, recharges);
      if (rechargeBatches.isEmpty) continue;
      // Some wallets use a separate load counter; others number every operation.
      if (!consecutiveTransaction &&
          entrySequence != null &&
          entrySequence >= 0 &&
          exitSequence == entrySequence + recharges.length + 1) {
        consecutiveTransaction = recharges.indexed.every(
          (item) => item.$2.sequence == entrySequence + item.$1 + 1,
        );
      }
    }
    // Original 1E slots are a separate evidence type. Their positive physical
    // indexes may run in either direction, but never bridge a hole or wrap.
    bool uniqueNeighbors(MapEntry<String, int> position, int other) {
      final batch = position.key;
      final slot = position.value;
      return (slot - other).abs() == 1 &&
          ledger.unique(entry, batch, slot) &&
          ledger.unique(exit, batch, other);
    }

    final consecutiveProcess =
        (entrySequence == null ||
            exitSequence == null ||
            consecutiveTransaction) &&
        entry.processPositions.entries.any((position) {
          final batch = position.key;
          final a = position.value;
          final b = exit.processPositions[batch];
          return batch.trim().isNotEmpty &&
              (rechargeBatches == null || rechargeBatches.contains(batch)) &&
              entry.sourceIds.contains(batch) &&
              exit.sourceIds.contains(batch) &&
              a > 0 &&
              b != null &&
              b > 0 &&
              uniqueNeighbors(position, b);
        });
    if (!consecutiveTransaction && !consecutiveProcess) {
      continue;
    }
    if (entry.role == JourneyEventRole.fareAdjustment &&
        (!_unambiguousAdjustment(entry, source) ||
            entry.processPositions.entries.any((slot) {
              final other = exit.processPositions[slot.key];
              return other != null && !uniqueNeighbors(slot, other);
            }))) {
      continue;
    }
    final entryApplication = journeyText(entry.applicationRecordId);
    final exitApplication = journeyText(exit.applicationRecordId);
    if (entryApplication != null &&
        exitApplication != null &&
        entryApplication != exitApplication) {
      continue;
    }
    final start = entry.endpoint.time!;
    final end = exit.endpoint.time!;
    final blocked = source.indexed.any((indexed) {
      final (index, event) = indexed;
      if (index >= i && index <= j) return false;
      final time = event.endpoint.time;
      return time != null && !time.isBefore(start) && !time.isAfter(end);
    });
    if (!blocked) pair(entryIndex, exitIndex);
  }

  for (var i = 0; i < source.length; i++) {
    if (consumed.contains(i)) continue;
    final event = source[i];
    final entry = event.role == JourneyEventRole.entry;
    final exit = event.role == JourneyEventRole.exit;
    projected.add((
      i,
      JourneyPresentation<T>(
        events: operations[i].evidence,
        mode: event.mode,
        state: switch (event.role) {
          JourneyEventRole.entry => JourneyState.inProgress,
          JourneyEventRole.single => JourneyState.single,
          _ => JourneyState.incomplete,
        },
        cityLabel: event.displayCityLabel,
        start: entry ? event.endpoint : null,
        end: exit ? event.endpoint : null,
        amountText: entry ? null : event.amountText,
        balanceAfterText: entry
            ? null
            : event.balanceAfterText ?? ledger.singleBalanceText(event),
        seatLabel: entry ? null : journeyText(event.seatLabel),
      ),
    ));
  }

  projected.sort((a, b) {
    final at = _latestTime(a.$2);
    final bt = _latestTime(b.$2);
    final byTime = at == null
        ? (bt == null ? 0 : 1)
        : bt == null
        ? -1
        : bt.compareTo(at);
    return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
  });
  return [for (final item in projected) item.$2];
}

Set<String> _rechargeIntervalBatches<T>(
  JourneyEvent<T> entry,
  JourneyEvent<T> exit,
  List<JourneyEvent<T>> recharges,
) {
  final batches = entry.sourceIds.intersection(exit.sourceIds)
    ..removeWhere((id) => id.trim().isEmpty);
  var previous = entry.endpoint.time!;
  for (final recharge in recharges) {
    final time = recharge.endpoint.time;
    if (recharge.evidenceSource != JourneyEvidenceSource.transaction ||
        recharge.mode != TripModeFilter.other ||
        recharge.role != JourneyEventRole.unknown ||
        recharge.applicationRecordId != null ||
        recharge.scopeKey != entry.scopeKey ||
        time == null ||
        time.isUtc != previous.isUtc ||
        !time.isAfter(previous)) {
      return const {};
    }
    batches.retainAll(recharge.sourceIds);
    previous = time;
  }
  return previous.isBefore(exit.endpoint.time!) ? batches : const {};
}

class _JourneyOperation<T> {
  _JourneyOperation(this.event, Iterable<JourneyEvent<T>> evidence)
    : evidence = List.unmodifiable(evidence);

  final JourneyEvent<T> event;
  final List<JourneyEvent<T>> evidence;
}

/// Fold only sides whose adapters have already verified the same application
/// operation. Repeated candidates from one family remain ambiguous. All raw
/// events survive in evidence, including their original positions and payloads.
List<_JourneyOperation<T>> _journeyOperations<T>(List<JourneyEvent<T>> events) {
  final groups =
      <(String, String, JourneyEventRole, DateTime?, String?), List<int>>{};
  for (var i = 0; i < events.length; i++) {
    final event = events[i];
    final scope = journeyText(event.scopeKey);
    final identity = journeyText(event.applicationRecordId);
    final single =
        event.role == JourneyEventRole.single &&
        event.mode == TripModeFilter.bus;
    if (scope == null ||
        identity == null ||
        (event.role != JourneyEventRole.entry &&
            event.role != JourneyEventRole.exit &&
            !single)) {
      continue;
    }
    // A bus application can hold two flat-fare operations in the same record.
    // Its identity already links verified sources; time and line distinguish
    // the individual rides while folding the sources of each ride.
    final key = (
      scope,
      identity,
      event.role,
      single ? event.endpoint.time : null,
      single ? event.endpoint.line : null,
    );
    groups.putIfAbsent(key, () => []).add(i);
  }
  final aliases = <int, List<JourneyEvent<T>>>{};
  final consumed = <int>{};
  for (final indexes in groups.values) {
    if (indexes.length < 2) continue;
    final sides = [for (final index in indexes) events[index]];
    final first = sides.first;
    final families = sides.map((event) => event.evidenceSource).toSet();
    final city = _journeyCityCode(first.cityCode);
    final batches = first.sourceIds.where((id) => id.trim().isNotEmpty).toSet();
    for (final side in sides.skip(1)) {
      batches.retainAll(side.sourceIds);
    }
    if (families.contains(JourneyEvidenceSource.unknown) ||
        families.length != sides.length ||
        batches.isEmpty ||
        city == null ||
        first.mode == TripModeFilter.other ||
        sides
                .map((side) => side.railAppTypeCode)
                .whereType<int>()
                .toSet()
                .length >
            1 ||
        first.endpoint.time == null ||
        sides.any(
          (side) =>
              side.mode != first.mode ||
              journeyText(side.cityCode)?.toUpperCase() != city ||
              side.endpoint.time != first.endpoint.time ||
              side.endpoint.time?.isUtc != first.endpoint.time?.isUtc,
        )) {
      continue;
    }
    final positions = <String, int>{};
    var conflictingPosition = false;
    for (final side in sides) {
      for (final slot in side.processPositions.entries) {
        if (!side.sourceIds.contains(slot.key) || slot.value <= 0) continue;
        if (positions.containsKey(slot.key) &&
            positions[slot.key] != slot.value) {
          conflictingPosition = true;
        }
        positions[slot.key] = slot.value;
      }
    }
    if (conflictingPosition) continue;
    sides.sort(
      (a, b) => a.evidenceSource.index.compareTo(b.evidenceSource.index),
    );
    aliases[indexes.first] = sides;
    consumed.addAll(indexes.skip(1));
  }
  return [
    for (var i = 0; i < events.length; i++)
      if (!consumed.contains(i))
        if (aliases[i] case final sides?)
          _JourneyOperation(_operationEvent(sides), sides)
        else
          _JourneyOperation(events[i], [events[i]]),
  ];
}

JourneyEvent<T> _operationEvent<T>(List<JourneyEvent<T>> sides) {
  final preferred = sides.first;
  final balanceOwner = sides
      .where((side) => side.processBalance != null)
      .singleOrNull;
  final originalBalance = balanceOwner?.processBalance;
  // Validate against the original owner before unioning side provenance.
  // Another application's batch/slot must not revive invalid 1E evidence.
  final processBalance = originalBalance == null
      ? null
      : JourneyProcessBalanceEvidence(
          recordedFen: originalBalance.recordedFen,
          amountFen: originalBalance.amountFen,
          currencyCode: originalBalance.currencyCode,
          currencySymbol: originalBalance.currencySymbol,
          minorUnitDigits: originalBalance.minorUnitDigits,
          balanceOffsetFen: originalBalance.balanceOffsetFen,
          positions: Map.unmodifiable({
            for (final slot in originalBalance.positions.entries)
              if (balanceOwner!.sourceIds.contains(slot.key) &&
                  balanceOwner.processPositions[slot.key] == slot.value)
                slot.key: slot.value,
          }),
        );
  final endpoint =
      sides
          .where((side) => side.evidenceSource == JourneyEvidenceSource.cycle)
          .firstOrNull ??
      preferred;
  return JourneyEvent(
    payload: preferred.payload,
    mode: preferred.mode,
    role: preferred.role,
    endpoint: endpoint.endpoint,
    scopeKey: preferred.scopeKey,
    sourceIds: {for (final side in sides) ...side.sourceIds},
    cityCode: preferred.cityCode,
    cityLabel: endpoint.cityLabel ?? preferred.cityLabel,
    sequence: sides.map((side) => side.sequence).whereType<int>().firstOrNull,
    railAppTypeCode: sides
        .map((side) => side.railAppTypeCode)
        .whereType<int>()
        .firstOrNull,
    processPositions: {for (final side in sides) ...side.processPositions},
    applicationRecordId: preferred.applicationRecordId,
    evidenceSource: preferred.evidenceSource,
    amountText: preferred.amountText ?? endpoint.amountText,
    balanceAfterText: preferred.balanceAfterText,
    confirmedBalanceFen: preferred.confirmedBalanceFen,
    walletDeltaFen: preferred.walletDeltaFen,
    processBalance: processBalance,
    seatLabel: preferred.seatLabel ?? endpoint.seatLabel,
  );
}

/// All balance proofs are local to one projection. Keep the full timeline
/// and accepted pairs together so a later proof cannot skip an intervening
/// operation or count a rejected pair as a balance anchor.
class _ProcessLedger<T> {
  _ProcessLedger(this.source);

  final List<JourneyEvent<T>> source;
  final completedPairs = <(JourneyEvent<T>, JourneyEvent<T>)>[];
  final _slotCounts = <(String?, String, int), int>{};

  void indexSlots(JourneyEvent<T> event) {
    for (final position in event.processPositions.entries) {
      if (!event.sourceIds.contains(position.key) || position.value <= 0) {
        continue;
      }
      final slot = (event.scopeKey, position.key, position.value);
      _slotCounts[slot] = (_slotCounts[slot] ?? 0) + 1;
    }
  }

  bool unique(JourneyEvent<T> event, String batch, int slot) =>
      _slotCounts[(event.scopeKey, batch, slot)] == 1;

  /// The immediately newer slot must be a verified zero-debit entry. An
  /// accepting-city check is separate because a bus can cross city boundaries.
  int? _nextEntryBalance(
    JourneyEvent<T> anchor,
    JourneyEvent<T> event,
    String batch,
    int currentSlot,
  ) {
    if (identical(anchor, event) ||
        anchor.role != JourneyEventRole.entry ||
        anchor.mode == TripModeFilter.other ||
        anchor.scopeKey != event.scopeKey) {
      return null;
    }
    final next = _balance(anchor);
    final time = anchor.endpoint.time;
    final end = event.endpoint.time!;
    if (next == null ||
        next.amountFen != 0 ||
        time == null ||
        time.isUtc != end.isUtc ||
        !time.isAfter(end) ||
        !_validProcessSlot(anchor, batch, currentSlot - 1) ||
        !_agrees(anchor, next.recordedFen)) {
      return null;
    }
    return next.recordedFen;
  }

  /// A single-charge bus has no entry half. Close its debit between the preceding
  /// independently balanced pair and an immediately newer zero-debit entry.
  /// Accepting-city changes do not change the wallet. Raw record values survive.
  String? singleBalanceText(JourneyEvent<T> event) {
    final evidence = _balance(event);
    if (event.role != JourneyEventRole.single ||
        event.mode != TripModeFilter.bus ||
        evidence == null ||
        evidence.amountFen <= 0 ||
        journeyText(event.scopeKey) == null ||
        _journeyCityCode(event.cityCode) == null ||
        event.endpoint.time == null) {
      return null;
    }
    final confirmed = <int>{};
    for (final slot in evidence.positions.entries) {
      final batch = slot.key;
      if (!_validProcessSlot(event, batch, slot.value)) continue;
      for (final anchor in source) {
        final postFen = _nextEntryBalance(anchor, event, batch, slot.value);
        if (postFen == null ||
            _journeyCityCode(anchor.cityCode) == null ||
            !_agrees(event, postFen) ||
            (evidence.recordedFen != postFen &&
                evidence.recordedFen - evidence.amountFen != postFen) ||
            _balanceIntervalBlocked(event, anchor, batch) ||
            !_singleProcessDebitCloses(event, batch, slot.value, postFen)) {
          continue;
        }
        confirmed.add(postFen);
      }
    }
    return confirmed.length == 1 ? evidence.format(confirmed.single) : null;
  }

  bool _singleProcessDebitCloses(
    JourneyEvent<T> event,
    String batch,
    int singleSlot,
    int postFen,
  ) {
    final debit = event.processBalance!.amountFen;
    // Reuse actual accepted pairs, including identity, sequence and ambiguity
    // guards. Monetary closure alone must not turn rejected sides into a journey.
    for (final (entry, exit) in completedPairs) {
      final after = _balance(exit);
      final end = exit.endpoint.time;
      if (entry.role != JourneyEventRole.entry ||
          exit.role != JourneyEventRole.exit ||
          exit.scopeKey != event.scopeKey ||
          after == null ||
          after.amountFen <= 0 ||
          after.recordedFen - debit != postFen ||
          !_agrees(exit, after.recordedFen) ||
          end == null ||
          end.isUtc != event.endpoint.time!.isUtc ||
          !end.isBefore(event.endpoint.time!) ||
          !_validProcessSlot(exit, batch, singleSlot + 1) ||
          _balanceIntervalBlocked(exit, event, batch)) {
        continue;
      }
      final before = _balance(entry);
      if (before == null ||
          before.amountFen != 0 ||
          before.recordedFen - after.amountFen != after.recordedFen ||
          !_agrees(entry, before.recordedFen) ||
          !_validProcessSlot(entry, batch, singleSlot + 2) ||
          _balanceIntervalBlocked(entry, exit, batch)) {
        continue;
      }
      return true;
    }
    return false;
  }

  bool _validProcessSlot(JourneyEvent<T> event, String batch, int slot) =>
      batch.trim().isNotEmpty &&
      slot > 0 &&
      event.sourceIds.contains(batch) &&
      event.processPositions[batch] == slot &&
      event.processBalance?.positions[batch] == slot &&
      unique(event, batch, slot);

  /// Prove each journey locally, rather than extending the 0x18 wallet ledger
  /// through 1E. Recharges can be absent from an otherwise contiguous 1E file.
  String? pairedBalanceText(JourneyEvent<T> entry, JourneyEvent<T> exit) {
    final before = _balance(entry);
    final after = _balance(exit);
    if (entry.role != JourneyEventRole.entry ||
        before == null ||
        after == null ||
        before.amountFen != 0 ||
        after.amountFen <= 0 ||
        !_agrees(entry, before.recordedFen)) {
      return null;
    }
    final postFen = before.recordedFen - after.amountFen;
    if (postFen < 0 ||
        !_agrees(exit, postFen) ||
        (after.recordedFen != postFen &&
            after.recordedFen != before.recordedFen)) {
      return null;
    }

    for (final position in after.positions.entries) {
      final batch = position.key;
      final exitSlot = position.value;
      if (!_validProcessSlot(exit, batch, exitSlot) ||
          !_validProcessSlot(entry, batch, exitSlot + 1)) {
        continue;
      }
      if (_balanceIntervalBlocked(entry, exit, batch)) continue;
      // Both halves independently explain the debit: this exit already contains
      // the post-fare value. Do not subtract the fare from it a second time.
      if (after.recordedFen == postFen) return after.format(postFen);

      // A recharge need not write 1E. Use its independently confirmed 0x18
      // balance only when the immediately newer physical 1E operation also has
      // a confirmed 0x18 debit, and every intervening operation closes exactly.
      if (_rechargeIntervalCloses(exit, batch, exitSlot, postFen)) {
        return after.format(postFen);
      }

      // Equal records alone cannot establish pre-fare semantics. Require the
      // immediately newer 1E operation to be a zero-debit entry with the expected
      // balance, and reject any known intervening operation (including recharge).
      for (final anchor in source) {
        if (identical(anchor, entry) ||
            _nextEntryBalance(anchor, exit, batch, exitSlot) != postFen ||
            journeyText(anchor.cityCode)?.toUpperCase() !=
                journeyText(exit.cityCode)?.toUpperCase()) {
          continue;
        }
        if (!_balanceIntervalBlocked(exit, anchor, batch)) {
          return after.format(postFen);
        }
      }
    }
    return null;
  }

  bool _rechargeIntervalCloses(
    JourneyEvent<T> exit,
    String batch,
    int exitSlot,
    int postFen,
  ) {
    final end = exit.endpoint.time!;
    for (final anchor in source) {
      if (anchor.evidenceSource != JourneyEvidenceSource.transaction ||
          (anchor.role != JourneyEventRole.single &&
              anchor.role != JourneyEventRole.exit) ||
          anchor.scopeKey != exit.scopeKey ||
          _journeyCityCode(anchor.cityCode) == null) {
        continue;
      }
      final evidence = _balance(anchor);
      final time = anchor.endpoint.time;
      final confirmed = anchor.confirmedBalanceFen;
      if (evidence == null ||
          evidence.amountFen <= 0 ||
          confirmed == null ||
          confirmed != evidence.recordedFen ||
          anchor.walletDeltaFen != -evidence.amountFen ||
          time == null ||
          time.isUtc != end.isUtc ||
          !time.isAfter(end) ||
          !_validProcessSlot(anchor, batch, exitSlot - 1)) {
        continue;
      }
      final recharges = <JourneyEvent<T>>[];
      var blocked = false;
      for (final other in source) {
        if (identical(other, exit) || identical(other, anchor)) continue;
        final otherTime = other.endpoint.time;
        if (otherTime == null) {
          if (other.scopeKey == exit.scopeKey &&
              other.sourceIds.contains(batch)) {
            blocked = true;
            break;
          }
          continue;
        }
        if (otherTime.isBefore(end) || otherTime.isAfter(time)) continue;
        final delta = other.walletDeltaFen;
        if (otherTime.isUtc != end.isUtc ||
            !otherTime.isAfter(end) ||
            !otherTime.isBefore(time) ||
            other.scopeKey != exit.scopeKey ||
            !other.sourceIds.contains(batch) ||
            other.evidenceSource != JourneyEvidenceSource.transaction ||
            other.role != JourneyEventRole.unknown ||
            other.processBalance != null ||
            other.processPositions.isNotEmpty ||
            delta == null ||
            delta <= 0 ||
            other.confirmedBalanceFen == null) {
          blocked = true;
          break;
        }
        recharges.add(other);
      }
      if (blocked) continue;
      recharges.sort((a, b) => a.endpoint.time!.compareTo(b.endpoint.time!));
      var running = postFen;
      DateTime? previous;
      for (final recharge in recharges) {
        final rechargeTime = recharge.endpoint.time!;
        if (previous == rechargeTime ||
            running + recharge.walletDeltaFen! !=
                recharge.confirmedBalanceFen) {
          blocked = true;
          break;
        }
        previous = rechargeTime;
        running = recharge.confirmedBalanceFen!;
      }
      if (!blocked && running + anchor.walletDeltaFen! == confirmed) {
        return true;
      }
    }
    return false;
  }

  bool _balanceIntervalBlocked(
    JourneyEvent<T> start,
    JourneyEvent<T> end,
    String batch,
  ) => source.any((other) {
    if (identical(other, start) || identical(other, end)) return false;
    final time = other.endpoint.time;
    if (time == null) {
      return other.scopeKey == start.scopeKey &&
          other.sourceIds.contains(batch);
    }
    return !time.isBefore(start.endpoint.time!) &&
        !time.isAfter(end.endpoint.time!);
  });

  bool _agrees(JourneyEvent<T> event, int value) =>
      event.confirmedBalanceFen == null || event.confirmedBalanceFen == value;

  JourneyProcessBalanceEvidence? _balance(JourneyEvent<T> event) {
    final evidence = event.processBalance;
    return evidence != null &&
            evidence.currencyCode == 'CNY' &&
            evidence.minorUnitDigits == 2 &&
            evidence.currencySymbol.trim().isNotEmpty &&
            evidence.recordedFen >= 0 &&
            evidence.amountFen >= 0
        ? evidence
        : null;
  }
}

bool _compatible<T>(JourneyEvent<T> entry, JourneyEvent<T> exit) {
  if (!_isJourneyStart(entry.role) ||
      exit.role != JourneyEventRole.exit ||
      (entry.role == JourneyEventRole.fareAdjustment &&
          entry.mode != TripModeFilter.rail) ||
      journeyText(entry.scopeKey) == null ||
      entry.scopeKey != exit.scopeKey ||
      entry.mode == TripModeFilter.other ||
      entry.mode != exit.mode ||
      (entry.railAppTypeCode != null &&
          exit.railAppTypeCode != null &&
          entry.railAppTypeCode != exit.railAppTypeCode)) {
    return false;
  }
  if (_journeyCityCode(entry.cityCode) == null ||
      _journeyCityCode(exit.cityCode) == null ||
      !entry.sourceIds.any(
        (id) => id.trim().isNotEmpty && exit.sourceIds.contains(id),
      )) {
    return false;
  }
  final start = entry.endpoint.time;
  final end = exit.endpoint.time;
  if (start == null ||
      end == null ||
      start.isUtc != end.isUtc ||
      !end.isAfter(start) ||
      end.difference(start) > const Duration(hours: 24)) {
    return false;
  }
  if (entry.mode == TripModeFilter.bus) {
    final line = journeyText(entry.endpoint.line);
    if (line == null || line != journeyText(exit.endpoint.line)) return false;
  }
  return true;
}

bool _isJourneyStart(JourneyEventRole role) =>
    role == JourneyEventRole.entry || role == JourneyEventRole.fareAdjustment;

/// A correction can supply the known point before an exit only when there is
/// no open entry or competing correction. An earlier exit closes the previous
/// journey. Unknown clocks cannot prove which side of this boundary they belong.
bool _unambiguousAdjustment<T>(
  JourneyEvent<T> adjustment,
  List<JourneyEvent<T>> source,
) {
  final start = adjustment.endpoint.time!;
  final earlier = <JourneyEvent<T>>[];
  for (final other in source) {
    if (identical(other, adjustment) ||
        other.scopeKey != adjustment.scopeKey ||
        other.mode != TripModeFilter.rail ||
        !other.sourceIds.any(adjustment.sourceIds.contains)) {
      continue;
    }
    final time = other.endpoint.time;
    if (time == null) return false;
    if (time.isUtc == start.isUtc &&
        time.isBefore(start) &&
        start.difference(time) <= const Duration(hours: 24)) {
      earlier.add(other);
    }
  }
  earlier.sort((a, b) => b.endpoint.time!.compareTo(a.endpoint.time!));
  for (final other in earlier) {
    if (other.role == JourneyEventRole.exit) return true;
    if (_isJourneyStart(other.role)) return false;
  }
  return true;
}

String? _journeyCityCode(String? value) {
  final city = journeyText(value)?.toUpperCase();
  return city == null || RegExp(r'^[0F]+$').hasMatch(city) ? null : city;
}

String? journeyText(String? value) {
  final text = value?.trim();
  return text == null || text.isEmpty ? null : text;
}

DateTime? _latestTime<T>(JourneyPresentation<T> journey) {
  DateTime? latest;
  for (final event in journey.events) {
    final time = event.endpoint.time;
    if (time != null && (latest == null || time.isAfter(latest))) latest = time;
  }
  return latest;
}
