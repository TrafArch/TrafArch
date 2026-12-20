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

  final transactionType = raw[0];
  final subtype = raw[9];
  final terminalPrefix = _word(raw, 1);
  final terminalPrefixTail = _word(raw, 3);
  final linePrefix = _word(raw, 10);
  final lineMiddle = _word(raw, 12);
  final lineSuffix = _word(raw, 14);

  // First handle terminal-based rail overrides, before the POS markers.
  final railTerminal = switch (cityCode) {
    4520 => terminalPrefix == 0x4520,
    7910 => terminalPrefix == 0x7910,
    8210 => terminalPrefix == 0x8210,
    _ => false,
  };
  if (railTerminal && terminalPrefixTail == 0) return 2;
  if ((linePrefix == 0x9999 || linePrefix == 0x270f) && amountCents >= -1) {
    return 40;
  }

  if (cityCode == 3380 && linePrefix == 0x0999 && subtype == 2) return 40;
  if (cityCode == 2900 && lineMiddle == 0x0178 && subtype == 2) return 7;
  if (cityCode == 3010) {
    if (raw[10] == 0 && subtype == 2 && lineSuffix == 0x0004) return 3;
    if (linePrefix == 0x9001 && (lineSuffix == 0 || lineSuffix == 0x0015)) {
      return 7;
    }
    if (subtype == 254) return 40;
  }
  if (cityCode == 4530 &&
      linePrefix == 0 &&
      lineMiddle == 0x0001 &&
      lineSuffix == 0x0031) {
    return 40;
  }
  if (cityCode == 4680 &&
      linePrefix == 0x0002 &&
      lineMiddle == 0 &&
      lineSuffix == 0 &&
      amountCents == 0) {
    return 40;
  }
  if (cityCode == 3720 && raw[10] == 0xfe && transactionType == 6) return 40;
  if (cityCode == 3010 && subtype == 255 && transactionType == 6) return 25;
  if (cityCode == 5850 && subtype == 2 && raw[11] == 0x09) return 7;
  if ((cityCode == 5810 || cityCode == 5880) &&
      subtype == 1 &&
      amountCents == 0 &&
      transactionType == 6) {
    return 40;
  }
  if (cityCode == 3350 &&
      subtype == 1 &&
      linePrefix == 0 &&
      transactionType == 6) {
    return 7;
  }
  if (cityCode == 1121 && const {5, 6, 7}.contains(transactionType)) return 1;
  if (cityCode == 3050 &&
      terminalPrefix == 0x3050 &&
      terminalPrefixTail == 0 &&
      subtype == 2) {
    return 2;
  }
  if (cityCode == 3610 && raw[25] == 25) return 2;
  if (cityCode == 1340 && subtype == 3) return 1;
  if (cityCode == 6510 && subtype == 1 && linePrefix == 0x0098) return 7;
  if (cityCode == 1000 && subtype == 0 && terminalPrefix == 0) {
    return _beijingTerminalClassification(raw);
  }
  if (cityCode == 7010 &&
      _word(raw, 34) == 0x1269 &&
      _word(raw, 36) == 0x7010) {
    return 1;
  }
  if (subtype == 2 &&
      const {4910, 3320, 7310, 3620, 5880}.contains(cityCode) &&
      transactionType != 5 &&
      transactionType != 6) {
    return 2;
  }
  if (subtype == 1 && const {1380, 6560, 8210, 4220}.contains(cityCode)) {
    return 1;
  }
  return switch (subtype) {
    1 => 2,
    3 || 9 => 3,
    4 || 5 => 6,
    6 => 14,
    7 => 22,
    8 => 10,
    10 || 14 => 4,
    12 => 24,
    _ => 1,
  };
}

int _word(List<int> raw, int offset) => raw[offset] << 8 | raw[offset + 1];

int _beijingTerminalClassification(List<int> raw) {
  final key = StringBuffer('1000');
  for (var index = 3; index < 9; index++) {
    key.write(raw[index].toRadixString(16).padLeft(2, '0').toUpperCase());
  }
  final terminal = key.toString();
  for (var length = terminal.length; length >= 5; length--) {
    final classification =
        _beijingTerminalPrefixes[terminal.substring(0, length)];
    if (classification != null) return classification;
  }
  return 40;
}

// L0.n.a contains multiple cities. This classifier queries only Beijing keys.
const _beijingTerminalPrefixes = <String, int>{
  '10000': 1,
  '100011': 25,
  '100011001910': 40,
  '1000300': 2,
  '100030079': 7,
  '100030082': 4,
  '100030083': 4,
  '100030084': 4,
  '100030085': 4,
  '100030089': 7,
  '100030091': 5,
  '10004000': 26,
  '10004004': 40,
};
