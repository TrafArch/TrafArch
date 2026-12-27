import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'online_reference_fixture.dart';

/// Assemble only the evidence required by one parser or journey scenario.
/// Test labels are arbitrary. No snapshot or release package is read.
typedef TuSetup = void Function(TuScenario data);

StationFixtureBundle stationScenario(TuSetup setup) =>
    StationFixtureBundle(tu: sqliteFixture((db) => _populate(db, setup)));

Database tuScenario(TuSetup setup) {
  final db = sqlite3.openInMemory();
  _populate(db, setup);
  return db;
}

void _populate(Database db, TuSetup setup) {
  final scenario = TuScenario._(db);
  setup(scenario);
  db.execute('INSERT INTO reference_documents VALUES (?,?)', [
    'tu_lookup',
    jsonEncode({
      'format_version': 1,
      'namespace': 'TU',
      'terminal_aliases': scenario.aliases,
      'rail_history': scenario.history,
      'rail_prefixes': scenario.prefixes,
    }),
  ]);
}

class TuScenario {
  TuScenario._(this._db) {
    _db.execute('''
      CREATE TABLE regions(region_id INTEGER PRIMARY KEY,region_code TEXT,
        region_name TEXT,province TEXT,table_name TEXT,code_source TEXT);
      CREATE TABLE region_aliases(region_id INTEGER,source_region_name TEXT);
      CREATE TABLE record_provenance(table_name TEXT,station_id INTEGER,
        native_namespace TEXT,copy_role TEXT,record_kind TEXT,lookup_key_namespace TEXT);
      CREATE TABLE reference_documents(name TEXT PRIMARY KEY,json TEXT);
    ''');
  }

  final Database _db;
  final _cities = <String, String>{};
  final prefixes = <Map<String, Object>>[];
  final aliases = <Map<String, Object>>[];
  final history = <Map<String, Object>>[];
  int _id = 0;

  void city(String code, [String? name]) {
    if (_cities.containsKey(code)) return;
    if (!RegExp(r'^\d{4}$').hasMatch(code)) throw ArgumentError.value(code);
    final label = name ?? '测试$code';
    _cities[code] = label;
    _db.execute('INSERT INTO regions VALUES (?,?,?,?,?,?)', [
      _cities.length,
      code,
      label,
      '测试省',
      'city$code',
      'tu',
    ]);
    _db.execute('''CREATE TABLE city$code(
      station_id INTEGER PRIMARY KEY, transport_type TEXT, line_name TEXT,
      station_name TEXT, system_name TEXT, source_field TEXT, source_key TEXT,
      source_region_code TEXT, source_region_name TEXT, raw_value_json TEXT,
      confidence TEXT, native_namespace TEXT, copy_role TEXT, record_kind TEXT,
      lookup_key_namespace TEXT)''');
  }

  void add(
    String code,
    String key,
    String field,
    String line,
    String station, {
    String kind = 'metro',
    String? owner,
    String? prefix,
    String? rawValueJson,
  }) {
    city(code);
    final role = owner == null ? 'native' : 'compatibility';
    final table = 'city$code';
    final id = ++_id;
    _db.execute('INSERT INTO $table VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)', [
      id,
      kind,
      line,
      station,
      '',
      field,
      key,
      owner ?? code,
      _cities[code],
      rawValueJson ??
          jsonEncode(
            field == 'M0.n0.a' || field == 'M0.C.b'
                ? [line, station]
                : ['', line, station],
          ),
      'high',
      'TU',
      role,
      'station_mapping',
      'TU',
    ]);
    _db.execute('INSERT INTO record_provenance VALUES (?,?,?,?,?,?)', [
      table,
      id,
      'TU',
      role,
      'station_mapping',
      'TU',
    ]);
    if (prefix != null && !prefixes.any((row) => row['source_key'] == prefix)) {
      prefixes.add({
        'source_field': field,
        'source_key': prefix,
        'raw_value': ['', line, ''],
      });
    }
  }
}

// Shared endpoints of the two intercity replay tests. Keep original record
// keys so the parser's city, padding and namespace checks are exercised.
void intercityExample(TuScenario data) {
  data.add('3320', '33201135', 'M0.W.a', '乙城际', '终点站', prefix: '332011');
  data.add('3370', '33700121', 'M0.W.a', '甲城际', '起点站', prefix: '337001');
}

void transferExample(TuScenario data) {
  data.city('3310', '杭州');
  data.city('3370', '绍兴');
  data.add('3310', '331000040014', 'M0.W.a', '4号线', '甲站');
  data.add('3310', '331000030035', 'M0.W.a', '3号线', '乙站');
  data.add('3370', '337000890010', 'M0.W.a', '1号线', '丙站');
}
