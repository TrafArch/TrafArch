import '../../protocols/transit/multiapp/application_evidence.dart';
import '../reference_data/data/city_union_lookup_rules.dart';
import '../reference_data/domain/station_codes.dart';
import '../reference_data/domain/tu_lookup_service.dart';

/// TripReader m789e uses the six-byte TFT terminal as an exact M0.b.a key.
/// That dictionary is published in TU region 6510. The local card uses 6100.
void identifyTftTerminals(
  Iterable<ApplicationEvidence> applications,
  TuLookupService? lookup,
) {
  for (final app in applications.where(
    (a) => a.appId == 'tft' && a.confirmed,
  )) {
    for (final trip in app.trips) {
      final terminal = trip.terminalHex;
      if (terminal == null || terminal.length != 12) continue;
      final match = lookup?.resolveBasic(city: '6510', terminal: terminal);
      final carrier = switch (match?.confidence) {
        StationMatchConfidence.exact || StationMatchConfidence.ambiguous => 13,
        StationMatchConfidence.unmatched =>
          CityUnionLookupRules.identifyTerminal(
                terminal,
                profile: CuLocalTerminalProfile.chengdu,
              )?.carrier ??
              (trip.directory == '1002' ? 1 : null),
        StationMatchConfidence.unavailable || null => null,
      };
      if (carrier == null) continue;
      trip.cityCode = 6100;
      trip.terminalCarrier = carrier;
      trip.terminalStation = match?.stationName;
    }
  }
}
