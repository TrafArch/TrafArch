import '../../trips/journey_presentation.dart';
import '../../trips/trip_card_presentation.dart';
import '../../trips/trip_filters.dart';
import '../application/archive_history.dart';

typedef _Entry = TripCardPresentation<ArchiveRecordKind>;
typedef _Journey = JourneyPresentation<_Entry>;
typedef _Event = JourneyEvent<_Entry>;

/// Captured transaction facts, excluding display/classification annotations.
class ArchiveTransactionObservation {
  const ArchiveTransactionObservation({
    required this.sources,
    required this.occurrenceIdentity,
    required this.identity,
    required this.balanceFen,
    required this.balanceIsRecorded,
    required this.hasWalletMirror,
  });

  final List<ArchiveRecordSource> sources;
  final String occurrenceIdentity;
  final String identity;
  final int? balanceFen;
  final bool balanceIsRecorded;
  final bool hasWalletMirror;
}

/// Attach repeated observations to a completed ride or a classified wallet
/// mirror. Every presented operation must already exist within one capture.
/// Original captures remain the authority for multiplicity and conflicts, even
/// when an earlier presentation merge has already combined their events.
List<JourneyPresentation<TripCardPresentation<ArchiveRecordKind>>>
attachArchivePartialCaptures(
  List<JourneyPresentation<TripCardPresentation<ArchiveRecordKind>>> journeys, {
  required List<JourneyPresentation<TripCardPresentation<ArchiveRecordKind>>>
  originalCaptures,
  required Map<
    TripCardPresentation<ArchiveRecordKind>,
    ArchiveTransactionObservation
  >
  observations,
}) {
  if (observations.isEmpty ||
      journeys.every((journey) => journey.state == JourneyState.completed)) {
    return journeys.toList();
  }
  ArchiveTransactionObservation? observation(_Event event) =>
      event.payload.source == ArchiveRecordKind.transaction
      ? observations[event.payload]
      : null;

  final occurrences = <String, List<_Event>>{};
  final counts = <(String, String), int>{};
  for (final capture in originalCaptures) {
    for (final event in capture.events) {
      final witness = observation(event);
      if (witness == null) continue;
      occurrences.putIfAbsent(witness.occurrenceIdentity, () => []).add(event);
      for (final batch in event.sourceIds) {
        final key = (witness.occurrenceIdentity, batch);
        counts[key] = (counts[key] ?? 0) + 1;
      }
    }
  }

  bool consistent(List<_Event> events) {
    final witnesses = [for (final event in events) observation(event)!];
    // The witness already includes the wallet and clock scope. It discounts
    // a proven device conversion only for the same complete TU wallet bytes.
    if (witnesses.map((w) => w.identity).toSet().length != 1) return false;
    final balances = {
      for (final witness in witnesses)
        if (witness.balanceFen != null)
          (witness.balanceFen, witness.balanceIsRecorded),
    };
    if (balances.length > 1) return false;
    bool unique<V>(V? Function(_Event) field) =>
        events.map(field).whereType<V>().toSet().length <= 1;
    return unique<DateTime>((e) => e.endpoint.time) &&
        events
                .map((e) => e.endpoint.time?.isUtc)
                .whereType<bool>()
                .toSet()
                .length <=
            1 &&
        unique<String>((e) => e.cityCode) &&
        unique<int>((e) => e.sequence) &&
        unique<int>((e) => e.railAppTypeCode) &&
        unique<String>((e) => e.amountText) &&
        unique<String>((e) => e.balanceAfterText) &&
        unique<int>((e) => e.confirmedBalanceFen) &&
        unique<String>((e) => e.seatLabel) &&
        events
                .where((e) => e.mode != TripModeFilter.other)
                .map((e) => e.mode)
                .toSet()
                .length <=
            1 &&
        events
                .where((e) => e.role != JourneyEventRole.unknown)
                .map((e) => e.role)
                .toSet()
                .length <=
            1;
  }

  final safe = <String>{};
  for (final occurrence in occurrences.entries) {
    if (occurrence.value.every(
          (event) =>
              event.sourceIds.isNotEmpty &&
              event.sourceIds.every(
                (batch) =>
                    batch.trim().isNotEmpty &&
                    counts[(occurrence.key, batch)] == 1,
              ),
        ) &&
        consistent(occurrence.value)) {
      safe.add(occurrence.key);
    }
  }

  Set<String> batches(_Journey journey) => {
    for (final event in journey.events) ...event.sourceIds,
  };
  final completed = <String, Set<_Journey>>{};
  final classifiedMirrors = <String, List<_Journey>>{};
  for (final journey in journeys) {
    if (journey.state == JourneyState.completed) {
      for (final event in journey.events) {
        final id = observation(event)?.occurrenceIdentity;
        if (id != null) (completed[id] ??= {}).add(journey);
      }
      continue;
    }
    if (journey.mode == TripModeFilter.other ||
        !journey.events.any((e) => observation(e)?.hasWalletMirror == true)) {
      continue;
    }
    final identities = journey.events
        .map((e) => observation(e)?.occurrenceIdentity)
        .toSet();
    if (identities.length == 1 && identities.single != null) {
      classifiedMirrors.putIfAbsent(identities.single!, () => []).add(journey);
    }
  }
  final proposals = <_Journey, List<_Journey>>{};
  for (final partial in journeys) {
    if (partial.state == JourneyState.completed || partial.events.isEmpty) {
      continue;
    }
    final ids = <String>[];
    for (final event in partial.events) {
      final witness = observation(event);
      if (witness == null) break;
      ids.add(witness.occurrenceIdentity);
    }
    if (ids.length != partial.events.length) continue;
    // Count structural choices before checking balances, batch overlap or
    // ambiguity. A conflicting candidate must not manufacture uniqueness.
    final candidates = [
      for (final target in completed[ids.first] ?? const <_Journey>{})
        if (ids.every((id) => completed[id]?.contains(target) == true)) target,
    ];
    // Older captures of a standalone debit can lack both mode and location.
    // Match only one raw operation, leaving classified or conflicting rows alone.
    if (candidates.isEmpty &&
        ids.toSet().length == 1 &&
        partial.mode == TripModeFilter.other &&
        partial.events.every(
          (e) =>
              e.role == JourneyEventRole.unknown &&
              e.payload.info.category == null &&
              e.endpoint.line == null &&
              e.endpoint.station == null,
        )) {
      candidates.addAll(classifiedMirrors[ids.first] ?? const []);
    }
    if (candidates.length != 1 || !ids.every(safe.contains)) continue;
    final target = candidates.single;
    final targetBatches = batches(target);
    final partialBatches = batches(partial);
    if (partialBatches.isEmpty || partialBatches.any(targetBatches.contains)) {
      continue;
    }
    proposals.putIfAbsent(target, () => []).add(partial);
  }

  final absorbed = <_Journey>{};
  final replacements = <_Journey, _Journey>{};
  for (final proposal in proposals.entries) {
    final target = proposal.key;
    final additions = proposal.value;
    // Validate the complete proposal, not an order-dependent growing target.
    final byOccurrence = <String, List<_Event>>{};
    for (final journey in [target, ...additions]) {
      for (final event in journey.events) {
        final witness = observation(event);
        if (witness != null) {
          byOccurrence
              .putIfAbsent(witness.occurrenceIdentity, () => [])
              .add(event);
        }
      }
    }
    if (!byOccurrence.values.every(consistent)) continue;
    replacements[target] = JourneyPresentation(
      events: List.unmodifiable([
        ...target.events,
        for (final addition in additions) ...addition.events,
      ]),
      mode: target.mode,
      state: target.state,
      cityLabel: target.cityLabel,
      start: target.start,
      end: target.end,
      duration: target.duration,
      amountText: target.amountText,
      fareAdjustmentAmountText: target.fareAdjustmentAmountText,
      balanceAfterText: target.balanceAfterText,
      seatLabel: target.seatLabel,
    );
    absorbed.addAll(additions);
  }
  // The caller sorts this new list before freezing the public projection.
  return [
    for (final journey in journeys)
      if (!absorbed.contains(journey)) replacements[journey] ?? journey,
  ];
}
