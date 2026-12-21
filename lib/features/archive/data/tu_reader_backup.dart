import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../protocols/transit/city_union/city_union_reader.dart';
import '../../../protocols/transit/tunion/tunion_codec.dart';
import '../../../protocols/transit/tunion/tunion_reader.dart';

typedef TuReaderFields = Map<String, dynamic>;

class TuReaderCard {
  const TuReaderCard(this.id, this.name, this.records, this.evidence);
  final String id;
  final String name;
  final List<TuReaderFields> records;
  final TuReaderFields evidence;

  // Selection keys are trimmed, but SQLite row ownership uses the exact ID.
  String get sourceId => switch (evidence['card']) {
    {'card_id': final String source} when tuReaderText(source) == id => source,
    _ => id,
  };
}

String? tuReaderText(Object? value) =>
    value is String && value.trim().isNotEmpty && value.trim() != '-'
    ? value.trim()
    : null;

String? tuReaderHex(Object? value) {
  final hex = tuReaderText(value)?.replaceAll(RegExp(r'\s'), '').toUpperCase();
  return hex != null && RegExp(r'^(?:[0-9A-F]{2})+$').hasMatch(hex)
      ? hex
      : null;
}

final _tuWallet = tuReaderHex(TUnionCodec.hexBytes(CommonUnitTu.walletAid));
final _cuWallet = tuReaderHex(TUnionCodec.hexBytes(CommonUnitCu.walletAid));
const tuReaderAppyAid = '5041592E41505059';

String? tuReaderProtocolForAid(String? aid) {
  if (aid == null) return null;
  if (aid == _tuWallet) return 'TU';
  if (aid == _cuWallet) return 'CU';
  return null;
}

// Normalize only when comparing recognized 0x15 observations. Some exports
// keep SW1/SW2. A body that itself ends in 9000 must stay intact.
String tuReaderPublicInfoBody(String? aid, String hex) {
  if (!hex.endsWith('9000')) return hex;
  if (hex.length == 64 && tuReaderProtocolForAid(aid) != null) {
    return hex.substring(0, 60);
  }
  if (hex.length == 144 && aid == tuReaderAppyAid) return hex.substring(0, 140);
  return hex;
}

int? tuReaderSfi(Object? value) => switch (value) {
  int() when value >= 0 && value <= 31 => value,
  String() => tuReaderSfi(int.tryParse(value)),
  _ => null,
};

List<TuReaderFields> tuReaderOriginals(TuReaderFields row) {
  final raw = row['tu_reader_originals'];
  if (raw is! String) return const [];
  try {
    final decoded = jsonDecode(raw);
    return decoded is List
        ? decoded
              .whereType<TuReaderFields>()
              .where((source) => source['data'] is Map<String, dynamic>)
              .toList()
        : [];
  } on FormatException {
    return const [];
  }
}

Iterable<TuReaderFields> tuReaderStoredCards(
  Map<String, dynamic> cardExtensions, {
  bool includeHistory = false,
}) sync* {
  final sources = cardExtensions['tuReaderDatabase'];
  if (sources is! Map) return;
  for (final snapshots in sources.values) {
    if (snapshots is! List) continue;
    if (includeHistory) {
      yield* snapshots.whereType<TuReaderFields>();
    } else if (tuReaderCurrentSnapshot(snapshots) case final snapshot?) {
      yield snapshot;
    }
  }
}

/// Imports are appended in file selection order. A demonstrably older,
/// incomplete backup must not displace a later read of the same applications.
/// Keep the original list and every READ BINARY observation unchanged.
TuReaderFields? tuReaderCurrentSnapshot(List<dynamic> snapshots) {
  final last = snapshots.lastOrNull;
  if (last is! TuReaderFields) return null;
  if (snapshots.length == 1 || last['raw'] is! List) return last;
  final raw = last['raw'] as List;
  if (raw.any(_hasPublicInfoEvidence)) return last;
  final current = _applicationTimes(last);
  if (current == null) return last;
  final card = last['card'];
  if (card is! Map || tuReaderText(card['card_id']) == null) return last;
  TuReaderFields? selected;
  Set<(int, String)>? identity;
  for (final snapshot
      in snapshots.reversed.skip(1).whereType<TuReaderFields>()) {
    final other = snapshot['card'];
    final files = snapshot['raw'];
    if (other is! Map ||
        other['card_id'] != card['card_id'] ||
        files is! List) {
      continue;
    }
    final times = _applicationTimes(snapshot);
    if (times == null ||
        times.length != current.length ||
        current.entries.any((e) => (times[e.key] ?? 0) <= e.value)) {
      continue;
    }
    final public = <(int, String)>{};
    final aids = {for (final (id, aid, _) in times.keys) id: aid};
    for (final file in files.where(_hasPublicInfoEvidence)) {
      if ((file['app_id'], tuReaderHex(file['hex'])) case (
        final int id,
        final String hex,
      )) {
        public.add((id, tuReaderPublicInfoBody(aids[id], hex)));
      } else {
        return last;
      }
    }
    if (public.isEmpty) continue;
    if (identity != null &&
        (identity.length != public.length || !identity.containsAll(public))) {
      return last;
    }
    identity = public;
    selected ??= snapshot;
  }
  return selected ?? last;
}

final _blankPublicInfo = RegExp(r'^(?:(?:00)+|(?:FF)+)?(?:9000)?$');

bool _hasPublicInfoEvidence(Object? row) {
  if (row is! Map || row['rec_no'] != 0 || tuReaderSfi(row['sfi']) != 0x15) {
    return false;
  }
  // A filler body or just the success status contains no identity. Keep
  // nonblank, even malformed, input as a barrier to automatic association.
  final value = row['hex'];
  if (value == null || (value is String && value.trim().isEmpty)) return false;
  final hex = tuReaderHex(value);
  return hex == null || !_blankPublicInfo.hasMatch(hex);
}

Map<(int, String, String?), int>? _applicationTimes(TuReaderFields snapshot) {
  final apps = snapshot['apps'];
  if (apps is! List || apps.isEmpty) return null;
  final result = <(int, String, String?), int>{};
  for (final app in apps) {
    if (app is! Map) return null;
    final id = app['app_id'];
    final aid = tuReaderHex(app['selected_aid']);
    final at = app['read_at'];
    if (id is! int || aid == null || at is! int || at <= 0) return null;
    result[(id, aid, tuReaderText(app['app_card_number']))] = at;
  }
  return result.length == apps.length ? result : null;
}

bool isTuReaderSqlite(Uint8List bytes) {
  const magic = 'SQLite format 3\u0000';
  if (bytes.length < magic.length) return false;
  for (var i = 0; i < magic.length; i++) {
    if (bytes[i] != magic.codeUnitAt(i)) return false;
  }
  return true;
}

Future<List<TuReaderCard>> readTuReaderDatabase(Uint8List bytes) async {
  final cachePath = (await getTemporaryDirectory()).path;
  return Isolate.run(() => _readDatabase(bytes, cachePath));
}

Future<List<TuReaderCard>> _readDatabase(
  Uint8List bytes,
  String cachePath,
) async {
  final temporary = await Directory(cachePath).createTemp('trafarch-import-');

  try {
    final file = await File('${temporary.path}/backup.sqlite')
        .writeAsBytes(bytes);
    final db = sqlite3.open(
      '${file.uri}?immutable=1',
      mode: OpenMode.readOnly,
      uri: true,
    );
    try {
      db.execute('PRAGMA trusted_schema=OFF');
      final tables = db.select(
        "SELECT name FROM sqlite_schema WHERE type='table' AND "
        "name IN ('cards','card_app','transactions_archive','raw_records')",
      );
      if (tables.length != 4) {
        throw const FormatException('SQLite 文件缺少行旅录备份表');
      }
      final cards = db.select('SELECT * FROM cards ORDER BY card_id');
      final apps = db.select('SELECT * FROM card_app ORDER BY app_id');
      final transactions = db.select(
        'SELECT * FROM transactions_archive ORDER BY row_id',
      );
      final raw = db.select('SELECT * FROM raw_records ORDER BY row_id');
      _checkColumns(cards, [
        'card_id',
        'name',
        'card_type',
        'chip_uid',
        'gradient_start_color',
        'gradient_end_color',
        'created_at',
        'last_read_at',
      ]);
      _checkColumns(apps, [
        'app_id',
        'card_id',
        'selected_aid',
        'app_card_number',
        'select_resp',
        'balance_fen',
        'balance_resp',
        'read_at',
      ]);
      const evidenceColumns = [
        'row_id',
        'app_id',
        'sfi',
        'hex',
        'content_hash',
        'first_seen_at',
        'last_seen_at',
      ];
      _checkColumns(transactions, [...evidenceColumns, 'resolved_date']);
      _checkColumns(raw, [...evidenceColumns, 'rec_no']);
      final byCard = <Object?, List<Row>>{};
      final byApp = <Object?, Row>{};
      final txByCard = <Object?, List<({Row app, Row record})>>{};
      final rawByCard = <Object?, List<Row>>{};
      final cardIds = {for (final card in cards) card['card_id']};
      if (cardIds.length != cards.length) {
        throw const FormatException('行旅录备份存在重复卡片标识');
      }
      for (final app in apps) {
        if (!cardIds.contains(app['card_id']) ||
            byApp.containsKey(app['app_id'])) {
          throw const FormatException('行旅录备份中的卡应用归属无效');
        }
        byApp[app['app_id']] = app;
        (byCard[app['card_id']] ??= []).add(app);
      }
      for (final record in transactions) {
        final app = byApp[record['app_id']];
        if (app == null) throw const FormatException('行旅录交易缺少所属应用');
        (txByCard[app['card_id']] ??= []).add((app: app, record: record));
      }
      for (final record in raw) {
        final app = byApp[record['app_id']];
        if (app == null) throw const FormatException('行旅录原始记录缺少所属应用');
        (rawByCard[app['card_id']] ??= []).add(record);
      }
      return [
        for (final card in cards)
          TuReaderCard(
            tuReaderText(card['card_id']) ??
                (throw const FormatException('行旅录备份缺少卡片标识')),
            tuReaderText(card['name']) ?? '行旅录卡片',
            [
              for (final item in txByCard[card['card_id']] ?? [])
                _original({
                  'cardId': card['card_id'],
                  'applicationNumber': item.app['app_card_number'],
                  'selectedAid': item.app['selected_aid'],
                  'sfi': item.record['sfi'],
                  'hex': item.record['hex'],
                  'data': Map<String, dynamic>.of(item.record),
                }),
            ],
            {
              'card': Map<String, dynamic>.of(card),
              'apps': [
                for (final app in byCard[card['card_id']] ?? [])
                  Map<String, dynamic>.of(app),
              ],
              'raw': [
                for (final record in rawByCard[card['card_id']] ?? [])
                  Map<String, dynamic>.of(record),
              ],
            },
          ),
      ];
    } finally {
      db.close();
    }
  } on SqliteException {
    throw const FormatException('行旅录数据库损坏或表结构暂不支持');
  } finally {
    // This newly created directory contains only the staged input.
    final staged = File('${temporary.path}/backup.sqlite');
    if (await staged.exists()) await staged.delete();
    await temporary.delete();
  }
}

void _checkColumns(ResultSet result, List<String> columns) {
  if (!columns.every(result.columnNames.contains)) {
    throw const FormatException('行旅录数据库表结构暂不支持');
  }
}

TuReaderFields _original(TuReaderFields source) => {
  'tu_reader_originals': jsonEncode([source]),
};
