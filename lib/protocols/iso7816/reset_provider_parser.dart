import '../bytes.dart';

enum ResetProviderSource {
  historicalBytes,
  higherLayerResponse,
  nfcBApplicationData,
  nfcBProtocolInfo,
}

enum ResetProviderLayout {
  tUnionHistoricalBytes,
  atr,
  providerBlock,
  providerBlockWithoutHighByte,
}

class ResetProviderCandidate {
  const ResetProviderCandidate({
    required this.chipProviderCode,
    required this.icCardProviderCode,
    required this.layout,
    required this.byteOffset,
  });

  /// Only the observed low byte for [ResetProviderLayout.providerBlockWithoutHighByte].
  final String chipProviderCode;
  final String icCardProviderCode;
  final ResetProviderLayout layout;
  final int byteOffset;
}

/// Extracts provider codes at known positions in reset information.
/// Registry lookup is independent of decoding.
class ResetProviderParser {
  static Iterable<ResetProviderCandidate> parse(
    String? hex,
    ResetProviderSource source,
  ) sync* {
    final bytes = _decodeHex(hex);
    if (bytes.length < 6) return;

    // 标准块和 MT 块的机构代码偏移不同，都相对于已确认的块起点。
    ResetProviderCandidate candidate(
      int start, {
      bool mt = false,
      ResetProviderLayout layout = ResetProviderLayout.providerBlock,
    }) {
      String code(int offset) =>
          compactMaskedHex(bytes.sublist(start + offset, start + offset + 2));
      return ResetProviderCandidate(
        chipProviderCode: code(mt ? 2 : 0),
        icCardProviderCode: code(mt ? 6 : 5),
        layout: layout,
        byteOffset: start,
      );
    }

    // PC/SC readers can wrap the same ATS historical bytes in a synthetic ATR.
    final pcscWrapped =
        bytes[0] == 0x3B &&
        (bytes[1] & 0xF0) == 0x80 &&
        bytes[2] == 0x80 &&
        bytes[3] == 0x01;
    final historyOffset = pcscWrapped ? 4 : 0;
    final historyLength = pcscWrapped ? bytes[1] & 0x0F : bytes.length;
    final validPcscAtr = pcscWrapped && _hasValidPcscAtr(bytes, historyLength);
    if (bytes[historyOffset] == 0x4D && bytes[historyOffset + 1] == 0x54) {
      if (source != ResetProviderSource.historicalBytes ||
          historyLength < 8 ||
          (pcscWrapped && !validPcscAtr)) {
        return;
      }
      // The bundled chip registry uses the 00xx and FFxx ranges. Check the
      // range so an unrelated MT-prefixed value such as MTCOS is rejected.
      final chipHighByte = bytes[historyOffset + 2];
      if (chipHighByte != 0x00 && chipHighByte != 0xFF) return;
      yield candidate(
        historyOffset,
        mt: true,
        layout: ResetProviderLayout.tUnionHistoricalBytes,
      );
      return;
    }

    // Legacy 3B 8D inputs may omit the TCK but still carry all 13 bytes.
    final legacyPcscAtr =
        pcscWrapped &&
        bytes[1] == 0x8D &&
        (validPcscAtr || bytes.length == historyOffset + historyLength);
    final legacyAtr =
        legacyPcscAtr ||
        (bytes[0] == 0x3B && (bytes[1] == 0x6B || bytes[1] == 0x6D));
    final blockOffset = legacyAtr || validPcscAtr ? 4 : 0;
    final blockLength = validPcscAtr
        ? historyLength
        : bytes.length - blockOffset;
    if (blockLength >= 7) {
      final hasLegacyMarker = _hasLegacyMarker(bytes, blockOffset + 2);
      if (hasLegacyMarker || legacyAtr) {
        yield candidate(
          blockOffset,
          layout: hasLegacyMarker
              ? ResetProviderLayout.providerBlock
              : ResetProviderLayout.atr,
        );
        return;
      }
    }

    // A shifted legacy block only counts inside a 3B… reset frame close to its
    // start; arbitrary payload bytes stay uninterpreted.
    final lastStart = bytes[0] == 0x3B ? 8 : 0;
    for (
      var offset = 0;
      offset <= lastStart && offset + 7 <= bytes.length;
      offset++
    ) {
      if (_hasLegacyMarker(bytes, offset + 2)) {
        yield candidate(offset);
        return;
      }
    }

    // "MT" provider block: M T chip(2) 00 kind icCard(2). The trailing codes
    // are only read from a complete block anchored at the start of the reset
    // information (or inside a 3B ATR envelope); partial or shifted matches
    // must never surface as provider codes.
    for (
      var offset = 0;
      offset <= lastStart && offset + 8 <= bytes.length;
      offset++
    ) {
      if (bytes[offset] != 0x4D ||
          bytes[offset + 1] != 0x54 ||
          bytes[offset + 4] != 0x00) {
        continue;
      }
      yield candidate(offset, mt: true);
    }

    if (_hasLegacyMarker(bytes, 1)) {
      yield ResetProviderCandidate(
        chipProviderCode: formatHexByte(bytes[0]),
        icCardProviderCode: compactMaskedHex(bytes.sublist(4, 6)),
        layout: ResetProviderLayout.providerBlockWithoutHighByte,
        byteOffset: 0,
      );
    }
  }

  static bool _hasValidPcscAtr(List<int> bytes, int historyLength) =>
      // TS, T0, TD1, TD2, historical bytes, and a TCK covering all but TS.
      bytes.length == historyLength + 5 &&
      bytes.skip(1).fold(0, (checksum, byte) => checksum ^ byte) == 0;

  static bool _hasLegacyMarker(List<int> bytes, int offset) =>
      bytes[offset] == 0x54 &&
      bytes[offset + 1] == 0x31 &&
      bytes[offset + 2] == 0x00;

  static List<int> _decodeHex(String? value) {
    if (value == null) return const [];
    final compact = value.replaceAll(RegExp(r'\s+'), '');
    if (compact.length.isOdd || !_hexPattern.hasMatch(compact)) return const [];
    return [
      for (var index = 0; index < compact.length; index += 2)
        int.parse(compact.substring(index, index + 2), radix: 16),
    ];
  }

  static final _hexPattern = RegExp(r'^[0-9A-Fa-f]+$');
}
