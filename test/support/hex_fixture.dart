/// Decode test captures independently of production parsers. Read pairs
/// exactly as provided so a truncated capture still fails the test.
List<int> fromHex(String hex) => [
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
];

String hexByte(int value) =>
    value.toRadixString(16).padLeft(2, '0').toUpperCase();

String toHex(List<int> bytes) => bytes.map(hexByte).join();

List<int> okHex(String hex) => [...fromHex(hex), 0x90, 0x00];
