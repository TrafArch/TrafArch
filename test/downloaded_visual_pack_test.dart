import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';

void main() {
  late Directory work;
  late Directory cache;
  late DownloadedVisualPackStore store;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('visual-test-');
    cache = Directory.fromUri(work.uri.resolve('cache/'));
    store = DownloadedVisualPackStore(() async => cache);
  });
  tearDown(() => work.delete(recursive: true));

  Future<void> install(int revision, Uint8List bytes, {String? digest}) =>
      store.install(
        revision: revision,
        sha256: digest ?? _hash(bytes),
        sqliteBytes: bytes,
      );

  test('reopens persisted revision with downloaded icons, colors, and bundled fallback', () async {
    expect(await store.load(), isNull);
    final bytes = _pack(work);
    await install(12, bytes);
    expect(store.changes.value, 12);
    final restarted = DownloadedVisualPackStore(() async => cache);
    expect(await restarted.identity(), (revision: 12, sha256: _hash(bytes)));
    final pack = (await restarted.load())!;
    expect(pack.revision, 12);
    expect(utf8.decode(pack.systemSvg('下载城市')!), contains('<svg'));
    expect(pack.systemSvg('unknown'), isNull);
    expect(pack.paletteOverride('city-id', 'line-id')?.mainColor, '#abcdef');
    expect(pack.paletteOverride('city-id', '1号线'), isNull);
    expect(pack.paletteOverride('city-id', 'line-id')?.swatches.values, [
      '#123456',
    ]);
    final bundled = GalleryRailLineCatalog.fromJson({
      '0100': {
        'name': '下载城市',
        'icons': {
          '1号线': ['bundled.svg', 2, 1],
          '2号线': ['local.svg', 1, 1],
        },
      },
    }, {});
    final catalog = bundled.withDownloaded(pack);
    expect(catalog.tuCode('9900', '下载城市', 'cu'), '0100');
    expect(catalog.icon('0100', '1号线')?.path, endsWith('/download.svg'));
    expect(
      catalog.icon('0100', '1号线')?.darkPath,
      endsWith('/download_black.svg'),
    );
    expect(catalog.icon('0100', '2号线')?.downloaded, isFalse);
    expect(
      catalog.bundledIconPath('0100', '1号线', dark: false),
      endsWith('/bundled.svg'),
    );
    expect(catalog.paletteColor('0100', '2号线')?.toARGB32(), 0xff010203);
  });

  test(
    'invalid SQLite, schema, references and digest leave active state alone',
    () async {
      final base = _pack(work);
      await install(5, base);
      final corrupt = Uint8List.fromList([1, 2, 3]);
      await expectLater(install(6, corrupt), throwsA(anything));
      await expectLater(
        install(7, _pack(work, invalidSql: 'PRAGMA user_version=2')),
        throwsFormatException,
      );
      await expectLater(
        install(8, _pack(work, invalidSql: 'DELETE FROM visual_pack_file')),
        throwsFormatException,
      );
      await expectLater(
        install(9, _pack(work, invalidSql: 'DELETE FROM svg_blob')),
        throwsFormatException,
      );
      await expectLater(
        install(10, base, digest: '0' * 64),
        throwsFormatException,
      );
      expect(await store.identity(), (revision: 5, sha256: _hash(base)));
      expect((await store.load())?.revision, 5);
      expect(store.changes.value, 5);
    },
  );

  test(
    'concurrent lower and conflicting revisions cannot replace newer content',
    () async {
      final base = _pack(work);
      final different = _pack(work, cityName: 'Other city');
      final newer = install(5, base);
      final older = install(4, base);
      await expectLater(older, throwsStateError);
      await newer;
      await expectLater(install(5, different), throwsStateError);
      expect(await store.identity(), (revision: 5, sha256: _hash(base)));
      await install(6, different);
      expect((await store.load())?.systemSvg('Other city'), isNotNull);
    },
  );

  test(
    'unreadable payload falls back without erasing persisted rollback floor',
    () async {
      final base = _pack(work);
      await install(7, base);
      File.fromUri(cache.uri.resolve('${_hash(base)}.sqlite'))
          .writeAsStringSync('broken');
      final restarted = DownloadedVisualPackStore(() async => cache);
      expect(await restarted.load(), isNull);
      expect(await restarted.identity(), (revision: 7, sha256: _hash(base)));
      await expectLater(
        restarted.install(revision: 6, sha256: _hash(base), sqliteBytes: base),
        throwsStateError,
      );
      await restarted.install(
        revision: 7,
        sha256: _hash(base),
        sqliteBytes: base,
      );
      expect((await restarted.load())?.revision, 7);
    },
  );
}

String _hash(Uint8List data) => sha256.convert(data).toString();

Uint8List _pack(
  Directory work, {
  String? invalidSql,
  String cityName = '下载城市',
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
    final digest = _hash(svg);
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
      "INSERT INTO visual_pack_file VALUES (0, '0100/download.svg', 'utf8', ?), (1, '0100/download_black.svg', 'utf8', ?)",
      [digest, digest],
    );
    db.execute('INSERT INTO visual_pack VALUES (1, 1, ?)', [
      jsonEncode({
        'format': 1,
        'cities': {
          '0100': {
            'name': cityName,
            'icons': {
              '1号线': ['download.svg', 2, 1],
            },
          },
        },
        'palette': {
          'cities': {
            '0100': {
              'name': cityName,
              'colors': {'2号线': '#010203'},
            },
          },
          'cuToTu': {'9900': '0100'},
          'rmgCities': {},
        },
      }),
    ]);
    if (invalidSql != null) db.execute(invalidSql);
  } finally {
    db.close();
  }
  return file.readAsBytesSync();
}
