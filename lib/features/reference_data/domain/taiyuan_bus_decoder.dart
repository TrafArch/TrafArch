import 'tunion_city_bus_decoder.dart';

/// Taiyuan TU bus route names from the complete TripReader 1.7.17-cn city
/// 1610 branch, not from a conversion of the numeric line code or terminal ID.
///
/// The caller must establish bus mode and supply the accepting city. This
/// rule resolves only a route; it provides no station name or stop ordinal.
/// Unknown codes remain null so the caller can retain the original code.
///
/// Frozen source: outputs/TripReader-bus-location-20261020/source/
/// - jadx-simple/sources/p031L0/AbstractC0299a0.java:1104-1136,6559-7259
///   (m764r, city 1610, txLine.substring(0, 4), all 174 keys).
/// - apktool/smali/L0/a0.smali:36119-39408,44884-45061
///   (return paths and the original string-hash dispatch).
///   SHA-256: 61cfd977c08834bf791a88fe690caea4639c802abfd878cf40fbdef7bed50b80
/// - jadx/sources/p040O0/C0597u0.java:669-684: bus-only fallback after
///   station lookup; arguments are txTUCity and txLine, not the issuing city.
///
/// The published M0.n0.a rows are terminal-keyed station data. They are not
/// this code-to-route table and must not be used to derive these names.
String? decodeTaiyuanBusLine({
  required String cityCode,
  required String field,
}) {
  if (cityCode != '1610') return null;
  return decodeTunionCityBusLine(cityCode: cityCode, field: field);
}
