library;

import '../apdu_exchange.dart';
import '../card_aid.dart';
import '../local_card_models.dart';
import '../local_hex.dart';
import '../../tunion/tunion_codec.dart';
import 'local_wallet_session.dart';

/// SELECT TFT
class TftLocalCard implements LocalWalletReader {
  TftLocalCard(this._apdu);
  final ApduExchange _apdu;

  static const String moduleName = '天府通';
  static const firstPassYear = 1970;
  static const lastPassYear = 2099;
  static final _passMonth = RegExp(r'^(\d{4})-(?:0[1-9]|1[0-2])$');

  /// Read a captured 1002 table without altering its original observations.
  /// Each physical month holds one unsigned two-byte counter.
  static Map<String, int> capturedPassCounts(Object? source) {
    if (source is! Map) return const {};
    final counts = <String, int>{};
    for (final entry in source.entries) {
      final key = entry.key;
      final count = entry.value;
      if (key is! String || count is! int || count < 0 || count > 0xffff) {
        continue;
      }
      final match = _passMonth.firstMatch(key);
      if (match == null) continue;
      final year = int.parse(match[1]!);
      if (year >= firstPassYear && year <= lastPassYear) counts[key] = count;
    }
    return counts;
  }

  static const _mainFiles = [TripFile.metro, TripFile.suxinTx, TripFile.bus];

  /// Older snapshots retained the selected directory in the slot label.
  /// Accept only labels produced by the matching file and physical slot.
  static String? legacyDirectory(
    Object? label,
    Object? selector,
    Object? slot,
  ) {
    if (slot is! int || slot < 1 || slot > 31) return null;
    for (final file in _mainFiles) {
      if (selector != file.p2) continue;
      final suffix = file.recordLabel(slot);
      if (label == 'TFT / $suffix') return 'TFT';
      if (file != TripFile.suxinTx && label == '1002 / $suffix') {
        return '1002';
      }
    }
    return null;
  }

  @override
  Future<bool> select(CardInfo info, List<ApduRecord> records) async {
    final r = await _apdu(CardAid.tft, 'SELECT TFT', records: records);
    if (r == null) return false;
    info
      ..isTFT = true
      ..timezoneOffsetMinutes = 8 * 60;
    return true;
  }

  @override
  Future<void> read(LocalWalletSession session) async {
    await session.readPurse(suxin: false);
    final stats = await session.readFile(0x1A, 51, record: 2, optional: true);
    final slots = session.extras.slots;
    if (stats != null && stats[46] != 0) {
      if (LocalHex.statsMonth(stats, 46) case final month?) {
        slots['tft.statsMonth'] = month;
      }
      slots['tft.statsCount'] = LocalHex.readBEInt(stats.sublist(37, 39));
      slots['tft.statsAmountFen'] = LocalHex.readBEInt(stats.sublist(39, 42));
    }
    for (final file in _mainFiles) {
      await session.readTransactions(file);
    }
    if (await session.read(CardAid.select1002, 'SELECT 1002', optional: true) ==
        null) {
      return;
    }
    session.directory = '1002';
    final table = await session.readFile(0x1A, 48, optional: true);
    if (table != null) {
      final months = <String, int>{};
      for (var i = 0; i < 12; i++) {
        final offset = i * 4;
        final yearBytes = table.sublist(offset, offset + 2);
        if (!yearBytes.every(TUnionCodec.isBcdByte)) continue;
        final year = TUnionCodec.bcdToInt(yearBytes);
        if (year < firstPassYear || year > lastPassYear) continue;
        final key = '$year-${(i + 1).toString().padLeft(2, '0')}';
        months[key] = LocalHex.readBEInt(table.sublist(offset + 2, offset + 4));
      }
      slots['tft.monthlyCounts'] = months;
    }
    await session.readTransactions(TripFile.metro);
    await session.readTransactions(TripFile.bus);
  }
}
