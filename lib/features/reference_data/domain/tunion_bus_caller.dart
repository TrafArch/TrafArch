/// Transaction classification and carrier gating for TU records.
/// Frozen from TripReader 1.7.17-cn m750d and C0304d's TU carrier construction.
/// Source subtype/carrier numbers remain separate from protocol industry codes.
library;

import 'dart:typed_data';

part 'tunion_bus_caller_data.dart';

class TunionBusCaller {
  const TunionBusCaller._();

  /// L0.n.a is shared by the TU local terminals and the CU lookup.
  static const carrierPrefixes = _carrierA;

  static int? carrierForKey(String key) => _prefix(carrierPrefixes, key);

  /// Exact TU cycle terminal evidence, before route lookup fallbacks.
  static int? exactCarrier(String city, String terminal) =>
      _carrierC['$city$terminal'];

  static int? _prefix(Map<String, int> values, String key) {
    for (var n = key.length; n > 4; n--) {
      final value = values[key.substring(0, n)];
      if (value != null) return value;
    }
    return null;
  }

  /// m750d's Beijing terminal exception, used only to permit a location query
  /// for industry 00. It does not assign a ride mode or transaction meaning.
  static bool hasBeijingRailTerminal(String? city, String? terminal) {
    if (city != '1000' || terminal == null) return false;
    final key = terminal.toUpperCase();
    return RegExp(r'^0000[0-9A-F]{12}$').hasMatch(key) &&
        carrierForKey('1000${key.substring(4)}') == 2;
  }

  /// Known source classifications only. The original default maps every
  /// unrecognized subtype to bus; the app deliberately keeps those unknown.
  static int classification({
    required String city,
    required String terminal,
    required String field,
    required int industry,
    required int type,
    required int signedAmountFen,
    String? rawHex,
  }) {
    if (field.length < 12 || terminal.length != 16) return 99;
    // Only four-digit canonical city codes have exceptions. Keep global and
    // industry rules when no such city was supplied.
    return _classify(
      city.length == 4 ? int.tryParse(city, radix: 10) ?? -1 : -1,
      industry,
      type,
      signedAmountFen,
      terminal: terminal,
      pos: field.substring(0, 12).toUpperCase(),
      raw: rawHex?.toUpperCase(),
    );
  }

  /// Check the entire source, including bytes beyond the last indexed field.
  static bool validRecord(List<int> raw, int minimumLength) {
    if (raw.length < minimumLength) return false;
    if (raw is Uint8List) return true;
    for (final byte in raw) {
      if (byte < 0 || byte > 255) return false;
    }
    return true;
  }

  /// The standalone classifier reads through byte 37.
  static int? classifyRecord(int city, List<int> record, int amount) {
    if (!validRecord(record, 38)) return null;
    return _classify(city, record[9], record[0], amount, record: record);
  }

  // Partial or malformed pairs must not match a marker. Unlike int.tryParse,
  // do not accept signs or whitespace. Other bytes remain independently usable.
  static int _nibble(int c) {
    if (c >= 0x30 && c <= 0x39) return c - 0x30;
    if (c >= 0x41 && c <= 0x46) return c - 0x41 + 10;
    return -1;
  }

  // m750d applies terminal overrides before the information markers, then
  // city rules before general subtypes. The catalog and the app differ at
  // city 3610 and when no known subtype matches.
  static int _classify(
    int city,
    int industry,
    int type,
    int amount, {
    String? terminal,
    String? pos,
    String? raw,
    List<int>? record,
  }) {
    int byte(int offset) {
      if (record != null) return record[10 + offset];
      final index = 2 * offset;
      return _nibble(pos!.codeUnitAt(index)) << 4 |
          _nibble(pos.codeUnitAt(index + 1));
    }

    int word(int offset) => byte(offset) << 8 | byte(offset + 1);
    bool cityTerminal(int prefix) => record == null
        ? terminal!.startsWith('${city}0000')
        : (record[1] << 8 | record[2]) == prefix &&
              record[3] == 0 &&
              record[4] == 0;

    if ((city == 4520 && cityTerminal(0x4520)) ||
        (city == 7910 && cityTerminal(0x7910)) ||
        (city == 8210 && cityTerminal(0x8210))) {
      return 2;
    }
    final line = word(0);
    if ((line == 0x9999 || line == 0x270F) && amount >= -1) return 40;
    final zeroAmountType6 = industry == 1 && amount == 0 && type == 6;
    if (city == 3380 && line == 0x0999 && industry == 2) return 40;
    if (city == 2900 && word(2) == 0x0178 && industry == 2) return 7;
    if (city == 3010) {
      final operator = word(4);
      if (byte(0) == 0 && industry == 2 && operator == 4) return 3;
      if (line == 0x9001 && (operator == 0 || operator == 0x15)) return 7;
      if (industry == 254) return 40;
      if (industry == 255 && type == 6) return 25;
    }
    if (city == 4530 && line == 0 && word(2) == 1 && word(4) == 0x31) {
      return 40;
    }
    if (city == 4680 &&
        line == 2 &&
        word(2) == 0 &&
        word(4) == 0 &&
        amount == 0) {
      return 40;
    }
    if (city == 3720 && byte(0) == 0xFE && type == 6) return 40;
    if (city == 5850 && industry == 2 && byte(1) == 9) return 7;
    if ((city == 5810 || city == 5880) && zeroAmountType6) return 40;
    if (city == 3350 && industry == 1 && line == 0 && type == 6) return 7;
    if (city == 1121 && const {5, 6, 7}.contains(type)) return 1;
    if (city == 3050 && cityTerminal(0x3050) && industry == 2) return 2;
    if (city == 3610) {
      if (record != null) {
        if (record[25] == 25) return 2;
      } else if (zeroAmountType6 &&
          raw != null &&
          raw.length >= 52 &&
          raw.startsWith('19', 50)) {
        return 40;
      }
    }
    if (city == 1340 && industry == 3) return 1;
    if (city == 6510 && industry == 1 && line == 0x0098) return 7;
    if (city == 1000 && industry == 0) {
      if (record == null) {
        if (terminal!.startsWith('0000')) {
          return carrierForKey('1000${terminal.substring(4)}') ?? 40;
        }
      } else if (record[1] == 0 && record[2] == 0) {
        final key = StringBuffer('1000');
        for (var i = 3; i < 9; i++) {
          key.write(record[i].toRadixString(16).padLeft(2, '0').toUpperCase());
        }
        return carrierForKey(key.toString()) ?? 40;
      }
    }
    if (city == 7010) {
      final matches = record != null
          ? record[34] == 0x12 &&
                record[35] == 0x69 &&
                record[36] == 0x70 &&
                record[37] == 0x10
          : raw != null && raw.length >= 76 && raw.startsWith('12697010', 68);
      if (matches) return 1;
    }
    if (industry == 2 &&
        const {4910, 3320, 7310, 3620, 5880}.contains(city) &&
        type != 5 &&
        type != 6) {
      return 2;
    }
    if (industry == 1 && const {1380, 6560, 8210, 4220}.contains(city)) {
      return 1;
    }
    return switch (industry) {
      1 => 2,
      2 || 11 || 13 => 1,
      3 || 9 => 3,
      4 || 5 => 6,
      6 => 14,
      7 => 22,
      8 => 10,
      10 || 14 => 4,
      12 => 24,
      _ => record == null ? 99 : 1,
    };
  }

  /// The caller passes the validated 12-character position and optional terminal.
  static String? specialRailKey(String city, String pos, String? terminal) =>
      switch (city) {
        '3910' || '7010' => '$city${pos.substring(2, 4)}${pos.substring(6, 8)}',
        '4520'
            when terminal != null &&
                terminal.length == 16 &&
                terminal.startsWith('45200000') =>
          '$city${terminal.substring(8, 12)}',
        '3320' when !pos.startsWith('00') =>
          '${city}00${pos.substring(0, 2)}00${pos.substring(2, 4)}',
        '6510' => '$city${pos.substring(4, 8)}',
        _ => null,
      };

  /// 7910 is a fallback after the generic station key, but takes priority for
  /// the carrier. Keep that ordering at each caller.
  static String? terminalRailKey(String city, String? terminal) {
    if (city != '7910' ||
        terminal == null ||
        terminal.length != 16 ||
        !terminal.startsWith('79100000') ||
        terminal.substring(8, 10) == '00') {
      return null;
    }
    final number = int.tryParse(terminal.substring(10, 12));
    if (number == null) return null;
    return '${city}00${terminal.substring(8, 10)}${number.toRadixString(16).toUpperCase().padLeft(4, '0')}';
  }

  /// Carrier precedence from the source reader: exact terminal; Shenzhen
  /// local prefix; bus prefix (unless rail-classified); then classification.
  /// Rail prefix values are used solely to prevent a bus fallback on rail.
  static int carrier({
    required String city,
    required String terminal,
    required String field,
    required int classification,
  }) {
    if (field.length < 12 || terminal.length != 16) return classification;
    final pos = field.substring(0, 12).toUpperCase();
    var carrier = exactCarrier(city, terminal) ?? 99;
    if (city == '5840' && terminal.startsWith('00000002')) {
      carrier = carrierForKey('5180${terminal.substring(8)}') ?? carrier;
    }
    if (classification != 2 && classification != 4) {
      final bus = _prefix(_carrierE, '$city$pos');
      if (bus != null) return bus;
      if (carrier == 99) return classification;
      if (carrier != 2) return carrier;
    }
    // These are the source rail carrier prefix inputs, not station lookups.
    final special =
        specialRailKey(city, pos, terminal) ?? terminalRailKey(city, terminal);
    final rail =
        (special == null ? null : _prefix(_carrierF, special)) ??
        _prefix(_carrierF, '$city$pos');
    return rail ?? (carrier == 99 || carrier == 1 ? classification : carrier);
  }

  static bool routeFallbackAllowed(int classification, int carrier) =>
      (classification == 1 && carrier != 13) || carrier == 1;

  /// The same classification boundary also suppresses a bus-only formula
  /// when the generic caller already identified rail.
  static bool hasRailPrefix(String key) => _prefix(_carrierF, key) != null;
}
