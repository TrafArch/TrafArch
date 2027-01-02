import 'station_codes.dart';

/// A rail endpoint resolved independently of its displayed line or city name.
/// The city and raw line belong to the same reference namespace.
typedef JourneyRailVisualEndpoint = ({
  String protocol,
  String cityCode,
  String lineCode,
});

JourneyRailVisualEndpoint? journeyRailVisualEndpoint({
  required String protocol,
  required String? cityCode,
  required String? lineCode,
}) {
  final city = cityCode?.trim();
  final line = lineCode?.trim().toUpperCase();
  final protocolCode = protocol.toUpperCase();
  final validLine =
      line != null &&
      switch (protocolCode) {
        'TU' =>
          RegExp(r'^[0-9A-F]{1,32}$').hasMatch(line) &&
              !RegExp(r'^0+$|^F+$').hasMatch(line),
        'CU' => RegExp(r'^[A-Z0-9]{1,32}$').hasMatch(line),
        _ => false,
      };
  if (city == null ||
      !RegExp(r'^\d{4}$').hasMatch(city) ||
      city == '0000' ||
      city == '9999' ||
      line == null ||
      !validLine) {
    return null;
  }
  return (protocol: protocolCode, cityCode: city, lineCode: line);
}

/// Read only native TU reference keys from an exact, same-owner rail match.
/// Protocol fields (0x1A ordinals, 0x1E slices, terminal fragments) do not all
/// use this key space. The lookup must establish the reference row first.
JourneyRailVisualEndpoint? confirmedTuRailVisualEndpoint(
  StationMatch match, {
  required String? sourceCityCode,
}) {
  if (match.confidence != StationMatchConfidence.exact || match.entry == null) {
    return null;
  }
  final city = match.resolvedCityCode ?? sourceCityCode;
  if (city == null) return null;
  final results = <JourneyRailVisualEndpoint>{};
  for (final entry
      in match.candidates.isEmpty ? [match.entry!] : match.candidates) {
    final key = entry.sourceKey?.toUpperCase();
    if (entry.system != 'tu' ||
        !StationCodeTable.isRailFallback(entry) ||
        !StationCodeTable.isTuRailSourceField(city, entry.sourceField) ||
        key == null ||
        !key.startsWith(city) ||
        !RegExp(r'^[0-9A-F]+$').hasMatch(key)) {
      return null;
    }
    final (line, _) = StationCodeTable.keySegments(key);
    final evidence = journeyRailVisualEndpoint(
      protocol: 'TU',
      cityCode: city,
      // An 8-character native line-only prefix can also denote a compact
      // station key. Without a verified station role it proves no width.
      lineCode: key.length == 8 && (entry.station ?? '').trim().isEmpty
          ? null
          : line,
    );
    if (evidence == null) return null;
    results.add(evidence);
  }
  return results.singleOrNull;
}

/// Missing witnesses cannot supply a code; confirmed witnesses must agree on
/// the complete protocol/city/line tuple for the same display side.
JourneyRailVisualEndpoint? agreedRailVisualEndpoint(
  Iterable<JourneyRailVisualEndpoint?> witnesses,
) => witnesses.nonNulls.toSet().singleOrNull;
