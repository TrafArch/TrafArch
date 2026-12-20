import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/platform/attestation/reference_gateway_client.dart';
import 'package:transit_card_analyzer/services/downloaded_bus_tu.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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

  test('signed startup, mixed versions and visual-only rollback preserve independent caches', () async {
    final oldVisual = _pack(work);
    final sqlite = _pack(work, secondLine: true);
    final key = await Ed25519().newKeyPair();
    final spki = Uint8List.fromList([
      ..._spkiPrefix,
      ...(await key.extractPublicKey()).bytes,
    ]);
    final calls = <ReferenceUpdateStream>[];
    final blobs = <ReferenceUpdateStream>[];
    final stationInstalls = <ReferenceUpdateStream>[];
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathChannel, (_) async => work.path);
    addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
    final references = ReferenceDataController(rootBundle);
    addTearDown(references.dispose);
    final tuBefore = await references.activeVisualReference('TU');
    final cuBefore = await references.activeVisualReference('CU');
    final tu = await File('assets/data/TrafArch_Database_TU.sqlite')
        .readAsBytes();
    final cu = await File('assets/data/TrafArch_Database_CU.sqlite')
        .readAsBytes();
    final bus = await File('assets/data/TrafArch_Bus_TU.sqlite').readAsBytes();
    final busStore = DownloadedBusTuStore(
      () async => Directory.fromUri(work.uri.resolve('bus-cache/')),
    );
    final candidate = await File('${work.path}/tu-fixture.sqlite')
        .writeAsBytes(tu);
    final fixture = sqlite3.open(candidate.path);
    try {
      fixture.execute(
        "UPDATE reference_package SET value = 'mixed-version-test' WHERE key = 'content_version'",
      );
    } finally {
      fixture.close();
    }
    final newTu = await candidate.readAsBytes();
    final stations = {
      ReferenceUpdateStream.tu: (revision: 1, bytes: tu),
      ReferenceUpdateStream.cu: (revision: 1, bytes: cu),
    };
    for (final (protocol, bytes) in [('TU', tu), ('CU', cu)]) {
      await references.activateVisualReference(
        protocol,
        revision: 1,
        sha256: _hash(bytes),
        sqliteBytes: bytes,
      );
    }
    final badDownload = <ReferenceUpdateStream>{};
    var visualRevision = 12;
    var visualBytes = sqlite;
    var activeStore = store;
    ReferenceUpdateCoordinator startup() =>
        ReferenceUpdateCoordinator((stream) async {
          calls.add(stream);
          final station = stations[stream];
          final protocol = stream == ReferenceUpdateStream.tu ? 'TU' : 'CU';
          final isBus = stream == ReferenceUpdateStream.busTu;
          final slug = isBus ? 'bus-tu' : stream.name;
          final bytes = isBus ? bus : station?.bytes ?? visualBytes;
          final compressed = Uint8List.fromList(gzip.encode(bytes));
          final digest = _hash(bytes);
          final gzipDigest = _hash(compressed);
          final payload = utf8.encode(
            jsonEncode({
              'kind': 'trafarch.$slug',
              'version': 1,
              'schemaVersion': 1,
              'sequence': isBus ? 1 : station?.revision ?? visualRevision,
              'publishedAt': '2026-12-20T00:00:00.000Z',
              'contentVersion': digest,
              'sqlite': {'sha256': digest, 'bytes': bytes.length},
              'gzip': {
                'sha256': gzipDigest,
                'bytes': compressed.length,
                'path': '/reference/v1/$slug/blobs/$gzipDigest.sqlite.gz',
              },
            }),
          );
          final signature = await Ed25519().sign(payload, keyPair: key);
          return VisualUpdateService(
            gateway: _FixtureGateway(
              stream,
              {
                'algorithm': 'Ed25519',
                'keyId': _hash(spki),
                'payload': _unpadded(payload),
                'signature': _unpadded(signature.bytes),
              },
              (requested) {
                expect(requested, gzipDigest);
                blobs.add(stream);
                if (badDownload.contains(stream)) return Uint8List(1);
                return compressed;
              },
            ),
            trustedSpkiBase64: [base64Encode(spki)],
            readCachedRevision: isBus ? busStore.cachedRevision : null,
            readActiveRevision: isBus
                ? busStore.identity
                : station == null
                ? activeStore.identity
                : () => references.activeVisualReference(protocol),
            activate: isBus
                ? busStore.install
                : station == null
                ? activeStore.install
                : ({
                    required revision,
                    required sha256,
                    required sqliteBytes,
                  }) async {
                    await references.activateVisualReference(
                      protocol,
                      revision: revision,
                      sha256: sha256,
                      sqliteBytes: sqliteBytes,
                    );
                    stationInstalls.add(stream);
                  },
          ).update();
        });
    const order = [
      ReferenceUpdateStream.tu,
      ReferenceUpdateStream.cu,
      ReferenceUpdateStream.visuals,
      ReferenceUpdateStream.busTu,
    ];
    final first = startup();
    await first.checkAtStartup();
    first.dispose();
    expect(calls, order);
    expect(blobs, [ReferenceUpdateStream.visuals, ReferenceUpdateStream.busTu]);
    expect(await busStore.identity(), (revision: 1, sha256: _hash(bus)));
    final busReader = (await busStore.open())!;
    try {
      expect(busReader.select('SELECT * FROM regions'), hasLength(17));
      expect(
        () => busReader.execute('DELETE FROM regions'),
        throwsA(isA<SqliteException>()),
      );
    } finally {
      busReader.close();
    }

    activeStore = DownloadedVisualPackStore(() async => cache);
    expect(await activeStore.identity(), (revision: 12, sha256: _hash(sqlite)));
    final recovered = (await activeStore.load())!;
    expect(recovered.systemSvg('下载城市'), isNotNull);
    final catalog = GalleryRailLineCatalog.fromDownloaded(recovered);
    expect(catalog.icon('0100', '1号线')?.path, endsWith('/download.svg'));
    expect(
      catalog.icon('0100', '1号线')?.darkPath,
      endsWith('/download_black.svg'),
    );
    expect(catalog.icon('0100', '2号线')?.path, endsWith('/second.svg'));
    expect(
      catalog.icon('0100', '2号线')?.darkPath,
      endsWith('/second_black.svg'),
    );
    final second = startup();
    await second.checkAtStartup();
    second.dispose();
    expect(calls, [...order, ...order]);
    expect(blobs, [ReferenceUpdateStream.visuals, ReferenceUpdateStream.busTu]);
    expect(stationInstalls, isEmpty);

    // Old station data can be used with the new visual data. A later round
    // advances TU even though the CU and visual downloads fail validation.
    expect(tuBefore.sha256, _hash(tu));
    expect(cuBefore.sha256, _hash(cu));
    expect(references.knowledge!.packageHashes['TU'], tuBefore.sha256);
    expect(references.knowledge!.packageHashes['CU'], cuBefore.sha256);
    stations[ReferenceUpdateStream.tu] = (revision: 2, bytes: newTu);
    stations[ReferenceUpdateStream.cu] = (revision: 2, bytes: cu);
    visualRevision = 13;
    visualBytes = oldVisual;
    badDownload.addAll([
      ReferenceUpdateStream.cu,
      ReferenceUpdateStream.visuals,
    ]);
    final mixed = startup();
    expect((await mixed.check()).map((entry) => entry.message), [
      'TU：已更新',
      'CU：校验未通过，保留现有资料',
      '视觉库：校验未通过，保留现有资料',
      '公交库：已是最新',
    ]);
    mixed.dispose();
    expect(await references.activeVisualReference('TU'), (
      revision: 2,
      sha256: _hash(newTu),
    ));
    expect(await references.activeVisualReference('CU'), (
      revision: 1,
      sha256: _hash(cu),
    ));
    expect(await activeStore.identity(), (revision: 12, sha256: _hash(sqlite)));
    expect(references.knowledge!.loadIssues, isEmpty);

    // An old sequence is rejected, but the same old content is accepted
    // when reissued at a higher sequence. Neither case replaces TU or CU.
    stations[ReferenceUpdateStream.cu] = (revision: 1, bytes: cu);
    badDownload.clear();
    visualRevision = 11;
    blobs.clear();
    final restore = startup();
    expect((await restore.check())[2].message, '视觉库：校验未通过，保留现有资料');
    expect(blobs, isEmpty);
    expect(await activeStore.identity(), (revision: 12, sha256: _hash(sqlite)));
    visualRevision = 14;
    expect((await restore.check()).map((entry) => entry.message), [
      'TU：已是最新',
      'CU：已是最新',
      '视觉库：已更新',
      '公交库：已是最新',
    ]);
    restore.dispose();
    expect(blobs, [ReferenceUpdateStream.visuals]);
    expect(stationInstalls, [ReferenceUpdateStream.tu]);
    final restoredVisuals = DownloadedVisualPackStore(() async => cache);
    expect(await restoredVisuals.identity(), (
      revision: 14,
      sha256: _hash(oldVisual),
    ));
    final restoredCatalog = GalleryRailLineCatalog.fromDownloaded(
      (await restoredVisuals.load())!,
    );
    expect(
      restoredCatalog.icon('0100', '1号线')?.path,
      endsWith('/download.svg'),
    );
    expect(restoredCatalog.icon('0100', '2号线'), isNull);
    final restartedReferences = ReferenceDataController(rootBundle);
    addTearDown(restartedReferences.dispose);
    expect(await restartedReferences.activeVisualReference('TU'), (
      revision: 2,
      sha256: _hash(newTu),
    ));
    expect(await restartedReferences.activeVisualReference('CU'), (
      revision: 1,
      sha256: _hash(cu),
    ));
  });

  test(
    'reopens persisted revision with only downloaded icons and colors',
    () async {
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
      final catalog = GalleryRailLineCatalog.fromDownloaded(pack);
      expect(catalog.tuCode('9900', '下载城市', 'cu'), '0100');
      expect(catalog.icon('0100', '1号线')?.path, endsWith('/download.svg'));
      expect(
        catalog.icon('0100', '1号线')?.darkPath,
        endsWith('/download_black.svg'),
      );
      expect(catalog.icon('0100', '2号线'), isNull);
      expect(catalog.paletteColor('2900', '1号线'), isNull);
      expect(catalog.paletteColor('0100', '2号线')?.toARGB32(), 0xff010203);
    },
  );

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

const _spkiPrefix = [48, 42, 48, 5, 6, 3, 43, 101, 112, 3, 33, 0];
String _unpadded(List<int> data) => base64UrlEncode(data).replaceAll('=', '');

class _FixtureGateway extends ReferenceGatewayClient {
  _FixtureGateway(ReferenceUpdateStream stream, this.envelope, this.blob)
    : super(origin: Uri.https('example.invalid'), stream: stream);

  final Map<String, dynamic> envelope;
  final Uint8List Function(String) blob;

  @override
  Future<Map<String, dynamic>> fetchManifest() async => envelope;

  @override
  Future<Uint8List> fetchBlob(String sha256) async => blob(sha256);
}

Uint8List _pack(
  Directory work, {
  String? invalidSql,
  String cityName = '下载城市',
  bool secondLine = false,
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
    if (secondLine) {
      db.execute(
        "INSERT INTO visual_pack_file VALUES (2, '0100/second.svg', 'utf8', ?), (3, '0100/second_black.svg', 'utf8', ?)",
        [digest, digest],
      );
    }
    db.execute('INSERT INTO visual_pack VALUES (1, 1, ?)', [
      jsonEncode({
        'format': 1,
        'cities': {
          '0100': {
            'name': cityName,
            'icons': {
              '1号线': ['download.svg', 2, 1],
              if (secondLine) '2号线': ['second.svg', 2, 1],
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
