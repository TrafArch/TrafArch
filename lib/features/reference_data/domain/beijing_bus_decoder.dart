import 'tunion_city_bus_decoder.dart';

/// Decoded display fields from a Beijing TU 0x1E line/station field.
///
/// Raw codes are exact slices of the input, including leading zeros and case.
class BeijingBusDecodeResult {
  /// Four HEX characters at offsets [0, 4), before decimal route decoding.
  final String rawLineCode;

  /// All four HEX characters at offsets [4, 8), including the ordinal marker.
  final String rawStationCode;

  /// Four HEX characters at offsets [8, 12).
  final String rawOperatorCode;

  /// Simplified Chinese display text from the original Beijing bus rules.
  final String? lineLabel;

  /// A stop ordinal (e.g. 第10站), never an inferred station name.
  final String? stationLabel;

  const BeijingBusDecodeResult({
    required this.rawLineCode,
    required this.rawStationCode,
    required this.rawOperatorCode,
    this.lineLabel,
    this.stationLabel,
  });
}

final _beijingBusField = RegExp(r'^[0-9A-Fa-f]{14}$');

/// Decodes a complete seven-byte TU `txLine` / 0x1E `lineStationCode` field.
///
/// Only city `1000` and exactly 14 HEX characters are accepted. A zero line
/// code or malformed field returns null. A valid but unlabeled route retains
/// its raw segments with null labels. Unknown operators/categories retain the
/// original `其他N` fallback; that label is not a verified route name.
///
/// This is a bus display fallback: the caller must establish bus mode and apply
/// any exact station/BRT database match first. The final byte has no display
/// semantics in the original Beijing branch.
///
/// Sources in TripReader-bus-location-20261020/source:
/// - jadx-simple/sources/p031L0/AbstractC0299a0.java, m764r:1107–1123,
///   7564–8135 (simplified Chinese labels and the entire city 1000 branch).
/// - jadx/sources/p040O0/C0597u0.java:669–684 (station display gate).
/// String helpers are p015F/AbstractC0144e.java: m463g prefixes the number,
/// while m465i/m466j/m467k/m469m concatenate their arguments in order.
/// Unlike the original UI, a zero ordinal deliberately has no display label.
BeijingBusDecodeResult? decodeBeijingBus({
  required String cityCode,
  required String field,
}) {
  if (cityCode != '1000' ||
      field.length != 14 ||
      !_beijingBusField.hasMatch(field)) {
    return null;
  }

  final rawLineCode = field.substring(0, 4);
  final line = int.parse(rawLineCode, radix: 16);
  if (line == 0) return null;

  final rawStationCode = field.substring(4, 8);
  final rawOperatorCode = field.substring(8, 12);
  final lineLabel = decodeTunionCityBusLine(cityCode: cityCode, field: field);
  String? stationLabel;
  if (lineLabel != null && rawStationCode.startsWith('00')) {
    final ordinal = int.parse(rawStationCode.substring(2), radix: 16);
    if (ordinal > 0) stationLabel = '第$ordinal站';
  }

  return BeijingBusDecodeResult(
    rawLineCode: rawLineCode,
    rawStationCode: rawStationCode,
    rawOperatorCode: rawOperatorCode,
    lineLabel: lineLabel,
    stationLabel: stationLabel,
  );
}
