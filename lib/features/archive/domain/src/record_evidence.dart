/// The archive accepts spaced hex, but never an odd byte or non-hex input.
/// Whether fill bytes are usable depends on the kind of evidence requested.
String? archiveEvidenceHex(Object? value) {
  if (value is! String) return null;
  final hex = value.replaceAll(RegExp(r'\s+'), '').toUpperCase();
  return hex.isNotEmpty &&
          hex.length.isEven &&
          RegExp(r'^[0-9A-F]+$').hasMatch(hex)
      ? hex
      : null;
}

/// The caller verifies the captured format and byte length first.
List<int> archiveHexBytes(String hex) => [
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
];

/// Shape of the 1E witness, independent of epoch or currency interpretation.
bool hasArchiveProcessFields(Map<String, dynamic> fields) =>
    fields['typeCode'] is int &&
    fields['appTypeCode'] is int &&
    fields['amountFen'] is int &&
    fields['balanceFen'] is int &&
    fields['time'] is int &&
    fields['terminalId'] is String &&
    fields['lineStationCode'] is String;
