import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/scan/domain/scan_presentation.dart';
import 'package:transit_card_analyzer/features/transit_analysis/tunion_analysis_models.dart';
import 'package:transit_card_analyzer/features/trips/journey_presentation.dart';
import 'package:transit_card_analyzer/features/trips/trip_entry_presenter.dart';
import 'package:transit_card_analyzer/features/trips/trip_journey_adapter.dart';
import 'package:transit_card_analyzer/features/trips/trip_journey_evidence.dart';
import 'package:transit_card_analyzer/features/trips/trip_presentation_context.dart';
import 'package:transit_card_analyzer/protocols/transit/tunion/tunion_models.dart';

TripPresentationContext journeyDisplay(
  ReferenceDataController reference,
  Currency currency,
) => TripPresentationContext(
  currency: currency,
  cityNameOf: reference.cityNameOf,
  resolveStationMatch: reference.resolveStationMatch,
  resolveCycleStationMatch: reference.resolveCycleStationMatch,
  resolveLineName: reference.resolveLineName,
  resolveBusLocation: reference.resolveBusLocation,
);

typedef LiveJourneyProbe = ({
  List<TripEntry> stream,
  Map<TripEntry, LiveJourneyEvidence> evidence,
  List<JourneyEvent<TripEntryInfo>> events,
});

List<JourneyEvent<TripEntryInfo>> liveJourneyEvents(
  ScanPresentation view,
  ReferenceDataController reference,
) => liveJourneyProbe(view, reference).events;

LiveJourneyProbe liveJourneyProbe(
  ScanPresentation view,
  ReferenceDataController reference,
) {
  final rails = [for (final r in view.transitProcessRecords) ?r.railTransit];
  final buses = [for (final r in view.transitProcessRecords) ?r.busTransit];
  final stream = buildTripStream(
    trips: view.analysis!.trips,
    rails: rails,
    buses: buses,
    processTrips: view.cycleProcessTrips,
  );
  return presentJourneyStream(
    view,
    reference,
    stream,
    rails: rails,
    buses: buses,
  );
}

/// Some replays intentionally project only their observed 1A records.
LiveJourneyProbe presentJourneyStream(
  ScanPresentation view,
  ReferenceDataController reference,
  List<TripEntry> stream, {
  List<TransitRecord> rails = const [],
  List<BusTransitRecord> buses = const [],
}) {
  final evidence = buildLiveJourneyEvidence(
    stream: stream,
    processRecords: view.transitProcessRecords,
    rails: rails,
    buses: buses,
  );
  final display = journeyDisplay(reference, view.cardCurrency);
  return (
    stream: stream,
    evidence: evidence,
    events: [
      for (final entry in stream)
        describeJourneyEvent(
          entry,
          display,
          describeTripEntry(entry, display, remote: false),
          applicationRecordId: evidence[entry]?.applicationRecordId,
          processPositions: evidence[entry]?.processPositions ?? const {},
        ),
    ],
  );
}
