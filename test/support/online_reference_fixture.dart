import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:sqlite3/sqlite3.dart';

import 'published_reference_fixture.dart';

/// Tiny, disposable packages for tests which opt in to a reference source.
/// The production rootBundle is never intercepted. No release data is needed.
Uint8List sqliteFixture(void Function(Database) populate) {
  final work = Directory.systemTemp.createTempSync('ta-test-package-');
  try {
    final file = File.fromUri(work.uri.resolve('test.sqlite'));
    final db = sqlite3.open(file.path);
    try {
      db.execute('BEGIN');
      populate(db);
      db.execute('COMMIT');
    } finally {
      db.close();
    }
    return file.readAsBytesSync();
  } finally {
    work.deleteSync(recursive: true);
  }
}

class StationFixtureBundle extends CachingAssetBundle {
  StationFixtureBundle({Uint8List? tu, Uint8List? cu}) {
    final packages = <String, Object>{};
    void add(String protocol, Uint8List bytes, Map<String, int> tables) {
      final file = '$protocol-test.sqlite';
      files['assets/data/$file'] = bytes;
      packages[protocol] = {
        'file': file,
        'sha256': sha256.convert(bytes).toString(),
        'bytes': bytes.length,
        'content_version': 'fixture-v1',
        'tables': tables,
      };
    }

    final published = publishTuFixture(tu, {});
    final manifest = jsonDecode(utf8.decode(published[manifestPath]!)) as Map;
    add(
      'TU',
      published['assets/data/TrafArch_Database_TU.sqlite']!,
      Map<String, int>.from(manifest['packages']['TU']['tables'] as Map),
    );
    add('CU', cu ?? cuFixture(), const {});
    files[manifestPath] = Uint8List.fromList(
      utf8.encode(jsonEncode({'format_version': 1, 'packages': packages})),
    );
  }

  static const manifestPath = 'assets/data/reference_manifest.json';
  final files = <String, Uint8List>{};
  Uint8List get tu => files['assets/data/TU-test.sqlite']!;
  Uint8List get cu => files['assets/data/CU-test.sqlite']!;

  @override
  Future<ByteData> load(String key) async {
    final data = files[key];
    return data == null ? rootBundle.load(key) : ByteData.sublistView(data);
  }
}

enum CuView { codes, labels }

/// Only the schema exercised by the CU reader, with a made-up issuer and route.
Uint8List cuFixture({CuView? view}) => sqliteFixture((db) {
  const labels = 'station_id,region_code,line_name,station_name';
  final stationColumns = switch (view) {
    CuView.labels => labels,
    CuView.codes => '$labels,source_key,source_field',
    null => '*',
  };
  db.execute('''
    CREATE TABLE reference_package(key TEXT PRIMARY KEY, value TEXT);
    INSERT INTO reference_package VALUES
      ('protocol','CU'),('format_version','1'),('content_version','fixture-v1');
    CREATE TABLE reference_documents(name TEXT PRIMARY KEY,json TEXT);
    INSERT INTO reference_documents VALUES ('card_catalog',
      '{"issuerNames":[{"issuer_code":"86980009","name_zh_cn":"示例交通卡"}],"nameOverrides":[]}');
    CREATE TABLE regions(region_id INTEGER, region_code TEXT, postal_code TEXT,
      region_name TEXT, table_name TEXT, record_count INTEGER);
    CREATE TABLE region_codes(region_code TEXT,region_name TEXT);
    INSERT INTO region_codes VALUES ('0009','测试城市');
    CREATE TABLE station_lookup(region_code TEXT,match_key TEXT,match_mode TEXT,
      required_transaction_type INTEGER,priority INTEGER,station_id INTEGER,
      transport_type TEXT,line_name TEXT,station_name TEXT,system_name TEXT,
      source_field TEXT,source_key TEXT,source_region_code TEXT,
      source_region_name TEXT,raw_value_json TEXT,line_key TEXT,line_code TEXT,
      line_number TEXT,station_code TEXT,line_prefix_name TEXT,line_code_basis TEXT,
      line_name_matches_prefix INTEGER);
    CREATE VIEW stations AS SELECT $stationColumns FROM station_lookup;
    INSERT INTO regions VALUES (1,'2000','2000','测试城市','station_lookup',1);
    INSERT INTO station_lookup (region_code,match_key,match_mode,required_transaction_type,
      priority,station_id,transport_type,line_name,station_name,system_name,source_field,source_key,
      source_region_code,source_region_name,raw_value_json,line_key,line_code,station_code)
      VALUES ('2000','200011023400','exact',-1,1,1,'metro','测试线','测试站','测试地铁',
      'M0.B.b','200011023400','2000','测试城市','[]','20001102','1102','3400');
    CREATE TABLE terminal_index(region_code TEXT,match_key TEXT,match_mode TEXT,
      required_transaction_type INTEGER,station_id INTEGER,priority INTEGER);
    INSERT INTO terminal_index SELECT region_code,match_key,match_mode,
      required_transaction_type,station_id,priority FROM station_lookup;
    CREATE TABLE routes(region_code TEXT,source_field TEXT,source_entry_index INTEGER,
      line_key TEXT,line_code TEXT,line_number TEXT,line_name TEXT,
      lookup_namespace TEXT,value_json TEXT);
    INSERT INTO region_codes VALUES ('1000','北京市');
    INSERT INTO routes VALUES('1000','fixture',1,'100030010','30010',NULL,
        '测试路线','CU','[]');
    CREATE TABLE bus_routes(region_code TEXT,terminal_suffix TEXT,route_number TEXT,
      source_field TEXT,source_entry_index INTEGER,required_transaction_type INTEGER,
      valid_before_unix_ms INTEGER,requires_station_missing INTEGER,
      requires_bus_lookup_enabled INTEGER,value_json TEXT);
    INSERT INTO bus_routes VALUES
      ('5180','20ABCDEF','测试快线','M0.J.a',1,1,1735675200000,1,1,'"测试快线"');
    CREATE TABLE cu_prefix_dictionary(region_code TEXT,match_key TEXT,
      record_kind TEXT,system_name TEXT,line_name TEXT,station_name TEXT,
      source_field TEXT,source_entry_index INTEGER,value_json TEXT);
    CREATE TABLE station_registry(region_code TEXT,station_id INTEGER);
  ''');
});

/// Small schema-valid public test data for the signed bus stream. Each city
/// has its own table so a lookup must still respect the city directory.
void populateBusFixture(Database db) {
  db.execute('''
    CREATE TABLE metadata(name TEXT,value TEXT);
    INSERT INTO metadata VALUES ('language','zh-CN');
    CREATE TABLE source_fields(field_id TEXT);
    CREATE TABLE regions(tu_city_code TEXT,city_name TEXT,table_name TEXT,entry_count INTEGER);
  ''');
  final counts = <String, int>{};
  void row(
    String city,
    String field,
    String key, {
    String? route,
    String? stop,
    int carrier = 1,
    int? before,
  }) {
    final cityName = '测试$city';
    if (!counts.containsKey(city)) {
      db.execute('''CREATE TABLE TU_$city(
        city TEXT, tu_city_code TEXT, record_type TEXT, code_system TEXT,
        field_id TEXT, value_json TEXT, carrier_code INTEGER, entry_index INTEGER,
        lookup_code TEXT, route_name TEXT, stop_name TEXT, service_name TEXT,
        operator_name TEXT, area_label TEXT, vehicle_label TEXT, network_label TEXT,
        lookup_before_ms INTEGER)''');
      counts[city] = 0;
    }
    final index = counts[city]!;
    counts[city] = index + 1;
    db.execute(
      'INSERT INTO TU_$city (city,tu_city_code,record_type,code_system,'
      'field_id,value_json,carrier_code,entry_index,lookup_code,route_name,'
      'stop_name,lookup_before_ms) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)',
      [
        cityName,
        city,
        'fixture',
        'TU',
        field,
        jsonEncode(['', route ?? '', stop ?? '']),
        carrier,
        index,
        key,
        route,
        stop,
        before,
      ],
    );
  }

  row(
    '1000',
    'M0.S.c',
    '10000443000A',
    route: '测试快线',
    stop: '测试站',
    carrier: 13,
  );
  row('1000', 'M0.S.c', '10000443', route: '测试快线', carrier: 13);
  row('6900', 'M0.S.c', '69000444', route: '示例BRT', carrier: 13);
  row('1000', 'M0.S.a', '1000000000000000ABCD', route: '终端线', stop: '终端站');
  row('5810', 'M0.y.a', 'ABCDEF010203', stop: '地方终端');
  row('5810', 'M0.S.b', '5810ABCDEF010203', stop: 'CU终端');
  row('5810', 'M0.S.c', '5810ABCDEF010203', stop: 'TU位置');
  row('2900', 'M0.S.c', '2900260');
  row('2900', 'M0.I.a', '3114', route: '示例支线');
  row('5840', 'M0.K.a', '24ABCDEF', route: '测试2路', before: 1735675200000);
  row('5840', 'M0.K.a', '24ABCD12', route: 'M12路', before: 1735675200000);
  row('5840', 'M0.K.a', '24ABCD02', route: 'M02路', before: 1735675200000);
  for (final entry in counts.entries) {
    db.execute('INSERT INTO regions VALUES(?,?,?,?)', [
      entry.key,
      '测试${entry.key}',
      'TU_${entry.key}',
      entry.value,
    ]);
  }
  final union = counts.keys
      .map((code) => 'SELECT * FROM TU_$code')
      .join(' UNION ALL ');
  db.execute('CREATE VIEW bus_entries AS $union');
  db.execute(
    'INSERT INTO source_fields SELECT DISTINCT field_id FROM bus_entries',
  );
}

Uint8List busFixture() => sqliteFixture(populateBusFixture);
