import '../../shared/card_clock.dart';
import '../../protocols/transit/tunion/tunion_models.dart';
import '../transit_analysis/src/journey_links.dart';
import '../reference_data/domain/rail_visual_evidence.dart';
import '../reference_data/domain/station_codes.dart';
import '../transit_analysis/tunion_analysis_models.dart';
import '../transit_analysis/tunion_record_context.dart';
import 'journey_presentation.dart';
import 'trip_entry_presenter.dart';
import 'trip_filters.dart';
import 'trip_presentation_context.dart';

export '../transit_analysis/process_journey_positions.dart';

/// Adapts current-read evidence without parsing labels from the detail title.
/// Amounts never establish entry/exit roles and unknown seat data stays absent.
JourneyEvent<TripEntryInfo> describeJourneyEvent(
  TripEntry entry,
  TripPresentationContext display,
  TripEntryInfo info, {
  String? applicationRecordId,
  Map<String, int> processPositions = const {},
}) {
  final TripModeFilter mode;
  final JourneyEventRole role;
  final DateTime? time;
  final String? cityCode;
  final String? station;
  String? cityLabel;
  String? locationCityCode;
  String? locationCityLabel;
  JourneyRailVisualEndpoint? railVisual;
  String? decodedBusLine;
  String? balanceAfterText;
  int? confirmedBalanceFen;
  int? walletDeltaFen;
  TUnionTripRecord? balanceProcess;
  int? fareFen;
  var isSeatConsume = false;
  int? sequence;
  var recordId = applicationRecordId;

  switch (entry) {
    case TransactionTripEntry(:final trip):
      final process = trip.isRecharge ? null : trip.matchedProcessTrip;
      mode = journeyTransactionMode(trip);
      role = trip.isRecharge
          ? JourneyEventRole.unknown
          : journeyStatusRole(journeyText(trip.rideStatusName), mode) ??
                (process == null
                    ? null
                    : journeyProcessRole(process.journeyTypeCode, mode)) ??
                (trip.isEntry
                    ? JourneyEventRole.entry
                    : mode == TripModeFilter.bus && trip.isConsume
                    ? JourneyEventRole.single
                    : JourneyEventRole.unknown);
      time = trip.time;
      cityCode = _cityCode(trip.cityCode);
      cityLabel = journeyText(trip.cityName);
      locationCityCode = mappedJourneyCityCode(trip.locationCityCode);
      locationCityLabel = journeyText(trip.locationCityName);
      sequence = trip.sequence;
      decodedBusLine = trip.resolvedBusLineLabel;
      fareFen = trip.amountFen;
      isSeatConsume = trip.isConsume;
      if (trip.balanceAfterIsRecorded == false) {
        balanceAfterText = display.formatBalance(trip.balanceAfterFen);
        confirmedBalanceFen = trip.balanceAfterFen;
        if (trip.amountFen >= 0 && trip.currency.code == 'CNY') {
          walletDeltaFen = trip.isConsume
              ? -trip.amountFen
              : trip.isRecharge
              ? trip.amountFen
              : null;
        }
      }
      balanceProcess = process;
      station = trip.isRecharge
          ? null
          : mode == TripModeFilter.bus
          ? journeyBusStation(
              trip.stationLabel,
              rawCode: trip.stationConfidence != StationMatchConfidence.exact,
            )
          : journeyIdentifier(trip.stationLabel);

    case ProcessTripEntry(:final record):
      mode = _processMode(record);
      role = journeyProcessRole(record.journeyTypeCode, mode);
      time = record.time;
      cityCode = _cityCode(record.cityCode);
      fareFen = record.amountFen;
      balanceProcess = record;
      isSeatConsume = record.isConsume;
      if (record.isRecharge) {
        station = null;
      } else if (mode == TripModeFilter.bus) {
        final location = display.cycleBus(record);
        decodedBusLine = location.lineLabel;
        locationCityCode = location.match.resolvedCityCode;
        station =
            journeyBusStation(
              location.stationLabel ?? location.match.stationName,
            ) ??
            journeyBusStation(record.stationCode, rawCode: true);
      } else {
        final match = display.cycleStation(record);
        locationCityCode = match.resolvedCityCode;
        if (mode == TripModeFilter.rail) {
          railVisual = confirmedTuRailVisualEndpoint(
            match,
            sourceCityCode: cycleAcquirerCity(record),
          );
        }
        station =
            journeyIdentifier(match.stationName) ??
            (record.appTypeCode == 0x0A
                ? journeyIdentifier(record.lineStationCode)
                : null);
      }

    case RailRecordEntry(applicationSide: final side) ||
        BusRecordEntry(applicationSide: final side):
      final rail = side.rail;
      mode = rail == null ? TripModeFilter.bus : TripModeFilter.rail;
      fareFen = side.amountFen;
      time = side.time;
      cityCode = _cityCode(side.cityCode);
      if (rail != null) {
        final match = display.resolveStationMatch(
          cityCode,
          side.railStation,
          lineValue: side.railLine,
        );
        locationCityCode = match.resolvedCityCode;
        railVisual = confirmedTuRailVisualEndpoint(
          match,
          sourceCityCode: cityCode,
        );
        station =
            journeyIdentifier(match.stationName) ??
            journeyIdentifier(
              side.isEntry ? rail.entryStationName : rail.exitStationName,
            ) ??
            journeyIdentifier(side.railStation);
      } else {
        final location = display.busSide(side, cityCode);
        decodedBusLine = location.lineLabel;
        locationCityCode = location.match.resolvedCityCode;
        station =
            journeyBusStation(
              location.stationLabel ?? location.match.stationName,
            ) ??
            journeyBusStation(side.busStation, rawHex: true);
      }
      // An entering record can retain an older exit field. Retain its source
      // details, but never use that field to complete the current journey.
      final staleExit = !side.isEntry && rail?.statusCode == 0x01;
      if (time == null || staleExit) {
        role = JourneyEventRole.unknown;
        recordId = null;
        railVisual = null;
      } else {
        role = side.isEntry ? JourneyEventRole.entry : JourneyEventRole.exit;
        isSeatConsume =
            role == JourneyEventRole.exit &&
            rail?.entryTime?.isAfter(time) != true &&
            (fareFen ?? 0) > 0;
        recordId ??= journeyApplicationIdentity((rail ?? side.bus)!, mode.name);
      }
  }

  cityLabel ??= cityCode == null
      ? null
      : journeyText(display.cityNameOf(cityCode));
  locationCityLabel ??= locationCityCode == null
      ? null
      : journeyText(display.cityNameOf(locationCityCode));
  cityLabel = journeyCityLabel(cityLabel);
  locationCityLabel = journeyCityLabel(locationCityLabel);
  final facility = info.facility;
  return JourneyEvent(
    payload: info,
    mode: mode,
    role: facility == null ? role : JourneyEventRole.single,
    endpoint: JourneyEndpoint(
      line:
          facility?.nameLabel ??
          (mode == TripModeFilter.bus
              ? formatJourneyBusLine(decodedBusLine) ?? journeyText(info.line)
              : journeyText(info.line)),
      station: facility == null ? station : null,
      time: time,
      timeText: time == null ? null : cardClockText(time),
      locationCityCode: locationCityCode,
      locationCityLabel: locationCityLabel,
      railVisual: railVisual,
    ),
    scopeKey: 'live:TU:${display.currency.code}',
    sourceIds: const {'live'},
    cityCode: cityCode,
    cityLabel: cityLabel,
    sequence: sequence,
    isWalletRecharge:
        entry is TransactionTripEntry &&
        entry.trip.isRecharge &&
        !entry.trip.isConsume &&
        entry.trip.amountFen > 0,
    railAppTypeCode: mode != TripModeFilter.rail
        ? null
        : switch (entry) {
            ProcessTripEntry(:final record) => record.appTypeCode,
            TransactionTripEntry(:final trip) => trip.appTypeCode,
            RailRecordEntry() => 0x01,
            _ => null,
          },
    processPositions: Map.unmodifiable(processPositions),
    applicationRecordId: recordId,
    evidenceSource: switch (entry) {
      TransactionTripEntry() => JourneyEvidenceSource.transaction,
      ProcessTripEntry() => JourneyEvidenceSource.cycle,
      RailRecordEntry() ||
      BusRecordEntry() => JourneyEvidenceSource.application,
    },
    amountText: info.amountText,
    balanceAfterText: balanceAfterText,
    confirmedBalanceFen: confirmedBalanceFen,
    walletDeltaFen: walletDeltaFen,
    processBalance:
        display.currency.code == 'CNY' &&
            balanceProcess != null &&
            processPositions.isNotEmpty
        ? JourneyProcessBalanceEvidence(
            recordedFen: balanceProcess.balanceFen,
            balanceOffsetFen: display.balanceDisplay.offsetFen,
            amountFen: balanceProcess.amountFen,
            currencyCode: display.currency.code,
            currencySymbol: display.currency.symbol,
            positions: Map.unmodifiable(processPositions),
          )
        : null,
    seatLabel: mode == TripModeFilter.rail
        ? journeySeatLabel(
            line: info.line,
            amountFen: fareFen,
            isConsume: isSeatConsume,
            currencyCode: display.currency.code,
          )
        : null,
  );
}

TripModeFilter journeyTransactionMode(TransitTrip trip) {
  if (trip.isRecharge) return TripModeFilter.other;
  final process = trip.matchedProcessTrip;
  if (process != null && isTunionBusCycle(process)) return TripModeFilter.bus;
  final declared = tripModeOf(TransactionTripEntry(trip));
  if (declared != TripModeFilter.other) return declared;
  return switch (trip.stationType) {
    '公交' || 'BRT' || '公共汽电车' || 'bus' || 'brt' => TripModeFilter.bus,
    '地铁' || '城市轨道交通' || 'metro' || 'rail' => TripModeFilter.rail,
    _ => TripModeFilter.other,
  };
}

TripModeFilter _processMode(TUnionTripRecord record) => record.isRecharge
    ? TripModeFilter.other
    : isTunionBusCycle(record)
    ? TripModeFilter.bus
    : record.isRailTransit
    ? TripModeFilter.rail
    : TripModeFilter.other;

// Object identity supplies the relationship, not matching raw values. Expando
// does not retain old read sessions and does not rely on hash-code uniqueness.
final _applicationIds = Expando<String>('journey-application-record');
var _nextApplicationId = 0;
String journeyApplicationIdentity(Object record, String kind) =>
    _applicationIds[record] ??= 'live:$kind:${_nextApplicationId++}';

String? _cityCode(String? value) {
  final text = journeyText(value);
  return text == null || RegExp(r'^[0Ff]+$').hasMatch(text) ? null : text;
}
