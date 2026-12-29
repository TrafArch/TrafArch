import '../../protocols/transit/tunion/tunion_models.dart';
import '../../protocols/transit/tunion/tunion_trip_matcher.dart';
import '../transit_analysis/process_journey_positions.dart';
import '../transit_analysis/src/journey_links.dart';
import '../transit_analysis/tunion_analysis_models.dart';
import '../transit_analysis/tunion_record_context.dart';
import 'journey_presentation.dart';
import 'trip_filters.dart';
import 'trip_journey_adapter.dart'
    show journeyApplicationIdentity, journeyTransactionMode;

typedef LiveJourneyEvidence = ({
  String? applicationRecordId,
  Map<String, int> processPositions,
});

/// Verify display links before they can contribute physical slots or an
/// application identity to journey pairing. POS-only annotations stay display
/// annotations. The raw stream, transaction ledger and saved JSON are untouched.
Map<TripEntry, LiveJourneyEvidence> buildLiveJourneyEvidence({
  required List<TripEntry> stream,
  required Iterable<TUnionProcessRecord> processRecords,
  required Iterable<TransitRecord> rails,
  required Iterable<BusTransitRecord> buses,
}) {
  final records = processRecords.toList();
  final positions = buildProcessJourneyPositions(records);
  final cycles = [
    for (final record in records)
      if (record.sfi == 0x1E && !record.isBlank && record.trip != null)
        record.trip!,
  ];
  final applications = [
    for (final rail in rails.toSet())
      for (final entry in [true, false])
        if (entry || rail.statusCode != 1)
          TunionApplicationSide(rail: rail, isEntry: entry),
    for (final bus in buses.toSet())
      for (final entry in [true, false])
        TunionApplicationSide(bus: bus, isEntry: entry),
  ];
  String identity(TunionApplicationSide side) => journeyApplicationIdentity(
    (side.rail ?? side.bus)!,
    side.rail != null ? 'rail' : 'bus',
  );
  final cycleApplications = uniqueJourneyLinks(
    cycles,
    (cycle) => applications.where((side) => side.matchesCycle(cycle)),
  );

  final purchases = stream.whereType<TransactionTripEntry>().where(
    (entry) => !entry.trip.isRecharge,
  );
  final transactionCycles = uniqueJourneyLinks(purchases, (entry) {
    final trip = entry.trip;
    final key = trip.processEvidenceKey;
    if (key == null) return const <TUnionTripRecord>[];
    return cycles.where(
      (cycle) =>
          key == cycleDisplayKey(cycle) &&
          _transactionMatchesCycle(trip, cycle),
    );
  });
  final transactionApplications = uniqueJourneyLinks(purchases, (entry) {
    final trip = entry.trip;
    if (trip.displayApplicationKey == null) {
      return const <TunionApplicationSide>[];
    }
    return applications.where(
      (side) =>
          trip.displayApplicationKey == side.key &&
          trip.time == side.time &&
          _city(trip.cityCode) != null &&
          _city(trip.cityCode) == _city(side.cityCode) &&
          _hasRole(
            trip,
            side.rail != null ? TripModeFilter.rail : TripModeFilter.bus,
            side.isEntry ? JourneyEventRole.entry : JourneyEventRole.exit,
          ) &&
          (side.rail == null ||
              trip.appTypeCode == null ||
              trip.appTypeCode == 0x01) &&
          (side.amountFen == null || trip.amountFen == side.amountFen),
    );
  });

  LiveJourneyEvidence transactionEvidence(TransactionTripEntry entry) {
    final cycle = transactionCycles[entry];
    final direct = transactionApplications[entry];
    final indirect = cycleApplications[cycle];
    final conflict =
        direct != null &&
        indirect != null &&
        identity(direct) != identity(indirect);
    final side = conflict ? null : direct ?? indirect;
    return (
      applicationRecordId: side == null ? null : identity(side),
      processPositions: positions[cycle] ?? const {},
    );
  }

  return {
    for (final entry in stream)
      entry: switch (entry) {
        ProcessTripEntry(:final record) => (
          applicationRecordId: cycleApplications[record] == null
              ? null
              : identity(cycleApplications[record]!),
          processPositions: positions[record] ?? const {},
        ),
        RailRecordEntry(:final record) => (
          applicationRecordId: journeyApplicationIdentity(record, 'rail'),
          processPositions: const {},
        ),
        BusRecordEntry(:final record) => (
          applicationRecordId: journeyApplicationIdentity(record, 'bus'),
          processPositions: const {},
        ),
        TransactionTripEntry() => transactionEvidence(entry),
      },
  };
}

bool _transactionMatchesCycle(TransitTrip trip, TUnionTripRecord cycle) {
  final mode = isTunionBusCycle(cycle)
      ? TripModeFilter.bus
      : cycle.isRailTransit
      ? TripModeFilter.rail
      : TripModeFilter.other;
  final role = journeyProcessRole(cycle.journeyTypeCode, mode);
  return role != JourneyEventRole.unknown &&
      mode != TripModeFilter.other &&
      _hasRole(trip, mode, role) &&
      (trip.appTypeCode == null || trip.appTypeCode == cycle.appTypeCode) &&
      trip.time == cycle.time &&
      trip.amountFen == cycle.amountFen &&
      _city(trip.cityCode) != null &&
      _city(trip.cityCode) == _city(cycle.cityCode);
}

bool _hasRole(
  TransitTrip trip,
  TripModeFilter mode,
  JourneyEventRole expected,
) {
  if (journeyTransactionMode(trip) != mode) return false;
  // Matching is stricter than presentation. Use the captured status verbatim,
  // require explicit consumption for a single ride and never infer it by fare.
  final role =
      journeyStatusRole(trip.rideStatusName, mode) ??
      (trip.isEntry
          ? JourneyEventRole.entry
          : journeyProcessRole(
              trip.matchedProcessTrip?.journeyTypeCode ?? 0,
              mode,
            ));
  return role == expected &&
      (role != JourneyEventRole.single || trip.isConsume);
}

String? _city(String? value) {
  final city = value?.trim().toUpperCase();
  return city != null &&
          RegExp(r'^[0-9A-F]{4}$').hasMatch(city) &&
          !RegExp(r'^[0F]+$').hasMatch(city)
      ? city
      : null;
}
