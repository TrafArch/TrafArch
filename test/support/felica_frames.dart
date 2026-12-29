// Synthetic replies for NFC-F readers. Keep these frames independent of the
// production command builders and response decoders.
const sampleIdm = [0x01, 0x2E, 0x3A, 0x4B, 0x5C, 0x6D, 0x7E, 0x8F];

List<int> felicaFrame(List<int> body) => [body.length + 1, ...body];

List<int> _be16(int value) => [value >> 8, value & 255];

List<int> pollReply(List<int> idm, {int ic = 0, int? system}) => felicaFrame([
  1,
  ...idm,
  ..._be16(ic),
  ...List.filled(6, 0),
  if (system != null) ..._be16(system),
]);

List<int> systemsReply(List<int> idm, List<int> systems) => felicaFrame([
  13,
  ...idm,
  systems.length,
  for (final code in systems) ..._be16(code),
]);

List<int> serviceReply(List<int> idm, {bool available = true}) => felicaFrame([
  3,
  ...idm,
  if (available) ...[1, 0, 0] else 0,
]);

/// An explicit count lets fixtures preserve the request byte or simulate a
/// malformed reply whose block count disagrees with its data.
List<int> blocksReply(
  List<int> idm,
  List<List<int>> blocks, {
  int? count,
  List<int> status = const [0, 0],
}) => felicaFrame([
  7,
  ...idm,
  ...status,
  count ?? blocks.length,
  for (final block in blocks) ...block,
]);

List<int> octopusBlock(int raw, {int counter = 0}) => [
  ..._be16(raw >> 16),
  ..._be16(raw & 0xffff),
  ...List.filled(11, 0),
  counter,
];
