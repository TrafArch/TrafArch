import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';

/// Drive the same install and in-memory SVG path as the app.
Future<GalleryRailLineCatalog> loadRailVisualFixture({
  String code = '0100',
  String label = '1号线',
  String city = '下载城市',
}) async {
  final work = await Directory.systemTemp.createTemp('test-rail-');
  try {
    final bytes = visualFixture(work, code: code, label: label, cityName: city);
    final store = DownloadedVisualPackStore(() async => work);
    await store.install(
      revision: 1,
      sha256: sha256.convert(bytes).toString(),
      sqliteBytes: bytes,
    );
    return GalleryRailLineCatalog.fromDownloaded((await store.load())!);
  } finally {
    await work.delete(recursive: true);
  }
}

Uint8List visualFixture(
  Directory work, {
  String? invalidSql,
  String cityName = '下载城市',
  bool secondLine = false,
  String code = '0100',
  String label = '1号线',
  void Function(Database db)? prepare,
}) {
  final temp = work.createTempSync('fixture-');
  final file = File.fromUri(temp.uri.resolve('fixture.sqlite'));
  final db = sqlite3.open(file.path);
  try {
    db.execute('''
      PRAGMA user_version=1;
      CREATE TABLE svg_blob (sha256 TEXT PRIMARY KEY NOT NULL, content BLOB NOT NULL) WITHOUT ROWID;
      CREATE TABLE svg_asset (source TEXT NOT NULL, path TEXT NOT NULL, category TEXT NOT NULL,
        variant_hint TEXT, sha256 TEXT NOT NULL REFERENCES svg_blob(sha256), PRIMARY KEY(source,path)) WITHOUT ROWID;
      CREATE TABLE system_icon (city_name TEXT PRIMARY KEY NOT NULL, source TEXT NOT NULL, path TEXT NOT NULL,
        FOREIGN KEY(source,path) REFERENCES svg_asset(source,path)) WITHOUT ROWID;
      CREATE TABLE visual_pack (id INTEGER PRIMARY KEY, version INTEGER NOT NULL, metadata TEXT NOT NULL);
      CREATE TABLE visual_pack_file (ordinal INTEGER PRIMARY KEY, path TEXT UNIQUE NOT NULL,
        encoding TEXT NOT NULL, sha256 TEXT NOT NULL REFERENCES svg_blob(sha256));
      CREATE TABLE palette_city (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, details TEXT NOT NULL) WITHOUT ROWID;
      CREATE TABLE palette_line (city_id TEXT NOT NULL REFERENCES palette_city(id), id TEXT NOT NULL,
        label TEXT NOT NULL, main_color TEXT NOT NULL, details TEXT NOT NULL, PRIMARY KEY (city_id,id)) WITHOUT ROWID;
      CREATE TABLE palette_swatch (city_id TEXT NOT NULL, line_id TEXT NOT NULL, usage TEXT NOT NULL,
        theme TEXT NOT NULL, icon_label TEXT NOT NULL, ordinal INTEGER NOT NULL, hex TEXT NOT NULL,
        PRIMARY KEY(city_id,line_id,usage,theme,icon_label,ordinal),
        FOREIGN KEY(city_id,line_id) REFERENCES palette_line(city_id,id)) WITHOUT ROWID;
      INSERT INTO palette_city VALUES ('city-id', 'Example', '{}');
      INSERT INTO palette_line VALUES ('city-id', 'line-id', '1号线', '#abcdef', '{}');
      INSERT INTO palette_swatch VALUES ('city-id', 'line-id', 'badge', 'dark', '', 0, '#123456');
    ''');
    final svg = utf8.encode(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 2"><path d="M0 0H4V2H0Z"/></svg>',
    );
    final digest = sha256.convert(svg).toString();
    db.execute('INSERT INTO svg_blob VALUES (?, ?)', [digest, svg]);
    db.execute(
      "INSERT INTO svg_asset VALUES ('app','metro/metro_logo_new.svg','system',NULL,?)",
      [digest],
    );
    db.execute(
      "INSERT INTO system_icon VALUES (?, 'app', 'metro/metro_logo_new.svg')",
      [cityName],
    );
    db.execute(
      "INSERT INTO visual_pack_file VALUES (0, '$code/download.svg', 'utf8', ?), (1, '$code/download_black.svg', 'utf8', ?)",
      [digest, digest],
    );
    if (secondLine) {
      db.execute(
        "INSERT INTO visual_pack_file VALUES (2, '$code/second.svg', 'utf8', ?), (3, '$code/second_black.svg', 'utf8', ?)",
        [digest, digest],
      );
    }
    db.execute('INSERT INTO visual_pack VALUES (1, 1, ?)', [
      jsonEncode({
        'format': 1,
        'cities': {
          code: {
            'name': cityName,
            'icons': {
              label: ['download.svg', 2, 1],
              if (secondLine) '2号线': ['second.svg', 2, 1],
            },
          },
        },
        'palette': {
          'cities': {
            code: {
              'name': cityName,
              'colors': {'2号线': '#010203'},
            },
          },
          'cuToTu': {'9900': code},
          'rmgCities': {},
        },
      }),
    ]);
    prepare?.call(db);
    if (invalidSql != null) db.execute(invalidSql);
  } finally {
    db.close();
  }
  return file.readAsBytesSync();
}

const fixtureCityOperator = 'OP-00000000-0000-4000-8000-000000000001';
const fixtureLineOperator = 'OP-00000000-0000-4000-8000-000000000002';

Uint8List visualOperatorFixture(
  Directory work, {
  String code = '0100',
  String? invalidSql,
  void Function(Database db)? prepareOperators,
}) => visualFixture(
  work,
  code: code,
  invalidSql: invalidSql,
  prepare: (db) {
    db.execute('''
      PRAGMA user_version=2;
      CREATE TABLE operator_icon (
        operator_id TEXT PRIMARY KEY NOT NULL, operator_name TEXT NOT NULL,
        sha256 TEXT NOT NULL REFERENCES svg_blob(sha256)) WITHOUT ROWID;
      CREATE TABLE city_operator_mapping (
        city_code TEXT PRIMARY KEY NOT NULL,
        operator_id TEXT NOT NULL REFERENCES operator_icon(operator_id)) WITHOUT ROWID;
      CREATE TABLE line_operator_mapping (
        city_code TEXT NOT NULL, line_code TEXT NOT NULL,
        operator_id TEXT NOT NULL REFERENCES operator_icon(operator_id),
        PRIMARY KEY(city_code, line_code)) WITHOUT ROWID;
      CREATE TABLE line_operator_alias (
        city_code TEXT NOT NULL, protocol TEXT NOT NULL, source_line_code TEXT NOT NULL,
        line_code TEXT NOT NULL,
        PRIMARY KEY(city_code, protocol, source_line_code),
        FOREIGN KEY(city_code, line_code) REFERENCES line_operator_mapping(city_code,line_code)) WITHOUT ROWID;
      INSERT INTO operator_icon SELECT '$fixtureCityOperator', '示例城轨', sha256 FROM svg_blob;
    ''');
    final svg = utf8.encode(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2 2"><path d="M0 0H2V2Z"/></svg>',
    );
    final digest = sha256.convert(svg).toString();
    db.execute('INSERT INTO svg_blob VALUES (?, ?)', [digest, svg]);
    db.execute('INSERT INTO operator_icon VALUES (?, ?, ?)', [
      fixtureLineOperator,
      '示例独立运营方',
      digest,
    ]);
    db.execute('INSERT INTO city_operator_mapping VALUES (?, ?)', [
      code,
      fixtureCityOperator,
    ]);
    db.execute('INSERT INTO line_operator_mapping VALUES (?, ?, ?)', [
      code,
      '000A',
      fixtureLineOperator,
    ]);
    db.execute('INSERT INTO line_operator_alias VALUES (?, ?, ?, ?)', [
      code,
      'TU',
      '000A',
      '000A',
    ]);
    db.execute('INSERT INTO line_operator_alias VALUES (?, ?, ?, ?)', [
      code,
      'CU',
      '110A',
      '000A',
    ]);
    prepareOperators?.call(db);
  },
);
