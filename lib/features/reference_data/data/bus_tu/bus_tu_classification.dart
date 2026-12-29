import '../../domain/tunion_bus_caller.dart';

/// Computes the generic TU classification used by the reference lookup in Trip
/// Reader 1.7.17-cn. [cityCode] can be the corrected city from the caller's
/// parser. [amountCents] is signed, with consumption recorded as negative.
///
/// The original classifier reads through byte 37. Invalid byte values or a
/// shorter [raw] transaction return null.
int? classifyTuBusRecord({
  required int cityCode,
  required List<int> raw,
  required int amountCents,
}) {
  if (raw.length < 38 || raw.any((byte) => byte < 0 || byte > 255)) {
    return null;
  }

  return TunionBusCaller.classifyRecord(cityCode, raw, amountCents);
}
