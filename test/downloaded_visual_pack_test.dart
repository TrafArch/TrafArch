import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/platform/attestation/reference_gateway_client.dart';
import 'package:transit_card_analyzer/services/downloaded_bus_tu.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';

import 'support/online_reference_fixture.dart';
import 'support/rail_visual_fixture.dart';
import 'support/reference_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory work;
  late Directory cache;
  late DownloadedVisualPackStore store;

  DownloadedVisualPackStore openStore() =>
      DownloadedVisualPackStore(() async => cache);

  setUp(() async {
    work = await Directory.systemTemp.createTemp('visual-test-');
    cache = Directory.fromUri(work.uri.resolve('cache/'));
    store = openStore();
  });
  tearDown(() => work.delete(recursive: true));

  void useSupportPath(Future<String?> Function(MethodCall) lookup) {
    setSupportPath(lookup);
    addTearDown(() => setSupportPath(null));
  }

  Future<void> install(int revision, Uint8List bytes, {String? digest}) =>
      installFixture(store.install, revision, bytes, digest: digest);

  Future<void> installDefault() => install(12, visualFixture(work));

  void expectIcon(GalleryRailLineCatalog catalog, String line, String name) {
    expect(catalog.icon('0100', line)?.path, endsWith('/$name.svg'));
    expect(
      catalog.icon('0100', line)?.darkPath,
      endsWith('/${name}_black.svg'),
    );
  }

  test('signed startup, mixed versions and visual-only rollback preserve independent caches', () async {
    final oldVisual = visualFixture(work);
    final sqlite = visualFixture(work, secondLine: true);
    final key = await Ed25519().newKeyPair();
    final spki = Uint8List.fromList([
      ..._spkiPrefix,
      ...(await key.extractPublicKey()).bytes,
    ]);
    final calls = <ReferenceUpdateStream>[];
    final blobs = <ReferenceUpdateStream>[];
    final stationInstalls = <ReferenceUpdateStream>[];
    useSupportPath((_) async => work.path);
    final references = testReferences();
    final tuBefore = await references.activeVisualReference('TU');
    final cuBefore = await references.activeVisualReference('CU');
    expectActive(tuBefore, 0, null);
    expectActive(cuBefore, 0, null);
    final source = StationFixtureBundle();
    final tu = source.tu;
    final cu = source.cu;
    final bus = busFixture();
    final busStore = DownloadedBusTuStore(
      () async => Directory.fromUri(work.uri.resolve('bus-cache/')),
    );
    final candidate = await File('${work.path}/tu-fixture.sqlite')
        .writeAsBytes(tu);
    editFixtureSql(
      candidate,
      "UPDATE reference_package SET value = 'mixed-version-test' WHERE key = 'content_version'",
    );
    final newTu = await candidate.readAsBytes();
    final stations = {
      ReferenceUpdateStream.tu: (revision: 1, bytes: tu),
      ReferenceUpdateStream.cu: (revision: 1, bytes: cu),
    };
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
          final digest = fixtureHash(bytes);
          final gzipDigest = fixtureHash(compressed);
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
                'keyId': fixtureHash(spki),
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
            readCachedRevision: isBus
                ? busStore.cachedRevision
                : station == null
                ? activeStore.cachedRevision
                : null,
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
    expect(blobs, order);
    expectActive(await busStore.identity(), 1, fixtureHash(bus));
    final busReader = (await busStore.open())!;
    try {
      expect(
        busReader.select('SELECT route_name FROM TU_2900 WHERE field_id = ?', [
          'M0.I.a',
        ]).single['route_name'],
        '示例支线',
      );
      expect(
        () => busReader.execute('DELETE FROM regions'),
        throwsA(isA<SqliteException>()),
      );
    } finally {
      busReader.close();
    }

    activeStore = openStore();
    expectActive(await activeStore.identity(), 12, fixtureHash(sqlite));
    final recovered = (await activeStore.load())!;
    expect(recovered.systemSvg('下载城市'), isNotNull);
    final catalog = GalleryRailLineCatalog.fromDownloaded(recovered);
    expectIcon(catalog, '1号线', 'download');
    expectIcon(catalog, '2号线', 'second');
    final second = startup();
    await second.checkAtStartup();
    second.dispose();
    expect(calls, [...order, ...order]);
    expect(blobs, order);
    expect(stationInstalls, [
      ReferenceUpdateStream.tu,
      ReferenceUpdateStream.cu,
    ]);
    stationInstalls.clear();

    // The second launch has a hot snapshot. Removing only the visual file
    // must trigger a signed, same-revision repair without fetching other data.
    final payload = File.fromUri(
      cache.uri.resolve('${fixtureHash(sqlite)}.sqlite'),
    );
    await payload.delete();
    blobs.clear();
    final repair = startup();
    expect((await repair.check())[2].message, '视觉库：已更新');
    repair.dispose();
    expect(blobs, [ReferenceUpdateStream.visuals]);
    expect(fixtureHash(await payload.readAsBytes()), fixtureHash(sqlite));

    // Old station data can be used with the new visual data. A later round
    // advances TU even though the CU and visual downloads fail validation.
    expect(references.knowledge!.packageHashes['TU'], fixtureHash(tu));
    expect(references.knowledge!.packageHashes['CU'], fixtureHash(cu));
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
    expectActive(
      await references.activeVisualReference('TU'),
      2,
      fixtureHash(newTu),
    );
    expectActive(
      await references.activeVisualReference('CU'),
      1,
      fixtureHash(cu),
    );
    expectActive(await activeStore.identity(), 12, fixtureHash(sqlite));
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
    expectActive(await activeStore.identity(), 12, fixtureHash(sqlite));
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
    final restoredVisuals = openStore();
    expectActive(await restoredVisuals.identity(), 14, fixtureHash(oldVisual));
    final restoredCatalog = GalleryRailLineCatalog.fromDownloaded(
      (await restoredVisuals.load())!,
    );
    expect(
      restoredCatalog.icon('0100', '1号线')?.path,
      endsWith('/download.svg'),
    );
    expect(restoredCatalog.icon('0100', '2号线'), isNull);
    final restartedReferences = testReferences();
    expectActive(
      await restartedReferences.activeVisualReference('TU'),
      2,
      fixtureHash(newTu),
    );
    expectActive(
      await restartedReferences.activeVisualReference('CU'),
      1,
      fixtureHash(cu),
    );
  });

  test('切换视觉库只清理旧包，保留前一版和摘要前缀相同的其他文件', () async {
    final first = visualFixture(work);
    final second = visualFixture(work, secondLine: true);
    final third = visualFixture(work, cityName: '新城市');
    await install(1, first);
    final backup = File.fromUri(
      cache.uri.resolve('${fixtureHash(first)}.backup.sqlite'),
    );
    await backup.writeAsString('保留副本');
    await install(2, second);
    await install(3, third);

    File payload(Uint8List bytes) =>
        File.fromUri(cache.uri.resolve('${fixtureHash(bytes)}.sqlite'));
    expect(await payload(first).exists(), isFalse);
    expect(await payload(second).exists(), isTrue);
    expect((await openStore().load())?.revision, 3);
    expect(await backup.exists(), isTrue);
    expect(await backup.readAsString(), '保留副本');
  });

  test(
    'V2 prefers protocol-scoped line overrides, then the city operator',
    () async {
      final cache = DownloadedVisualPackCache(() async => work);
      final bytes = visualOperatorFixture(work);
      await cache.install(
        schemaVersion: 2,
        revision: 1,
        sha256: fixtureHash(bytes),
        sqliteBytes: bytes,
      );
      final restored = (await DownloadedVisualPackCache(() async => work)
          .load())!;
      expect(restored.schemaVersion, 2);
      expect(restored.systemSvg('下载城市'), isNotNull);
      expect(
        restored.paletteOverride('city-id', 'line-id')?.mainColor,
        '#abcdef',
      );
      final city = restored.operatorIcon('0100')!;
      final line = restored.operatorIcon('0100', '000A', 'TU')!;
      expect(city.operatorId, fixtureCityOperator);
      expect(line.operatorId, fixtureLineOperator);
      expect(line.operatorName, '示例独立运营方');
      expect(line.svg, isNot(equals(city.svg)));
      expect(() => line.svg[0] = 0, throwsUnsupportedError);
      expect(restored.operatorIcon('0100', '110A', 'CU'), same(line));
      expect(restored.operatorIcon('0100', '000A'), same(line));
      expect(restored.operatorLineIcon('0100', '110A', 'CU'), same(line));
      expect(restored.operatorLineIcon('0100', '000A', 'CU'), isNull);
      for (final (source, protocol) in [
        ('000A', 'CU'),
        ('110A', 'TU'),
        ('A', 'TU'),
        ('000a', 'TU'),
        ('000A', 'XX'),
      ]) {
        expect(restored.operatorIcon('0100', source, protocol), same(city));
      }
      expect(restored.operatorIcon('100', '000A', 'TU'), isNull);
      expect(restored.operatorVisualCityCode('0100', 'TU'), '0100');
      expect(restored.operatorVisualCityCode('9900', 'cu'), '0100');
      expect(restored.operatorVisualCityCode('0100', 'CU'), isNull);
      expect(restored.operatorVisualCityCode('100', 'TU'), isNull);
    },
  );

  test(
    'V2 activation and repair never use or overwrite the V1 rollback floor',
    () async {
      final v1 = visualFixture(work);
      final v2 = visualOperatorFixture(work);
      final old = DownloadedVisualPackCache(() async => work);
      Future<void> install(
        DownloadedVisualPackCache cache,
        int schema,
        int revision,
        Uint8List bytes,
      ) => cache.install(
        schemaVersion: schema,
        revision: revision,
        sha256: fixtureHash(bytes),
        sqliteBytes: bytes,
      );
      await install(old, 1, 900, v1);
      final v1Pointer = File.fromUri(
        work.uri.resolve('visual-packs-v1/active.json'),
      );
      final v1Payload = File.fromUri(
        work.uri.resolve('visual-packs-v1/${fixtureHash(v1)}.sqlite'),
      );
      final oldPointer = await v1Pointer.readAsBytes();
      final cache = DownloadedVisualPackCache(() async => work);
      final schemas = <int?>[];
      cache.snapshot.addListener(
        () => schemas.add(cache.snapshot.value?.schemaVersion),
      );
      final previous = (await cache.load())!;
      expect(previous.schemaVersion, 1);
      expect(previous.operatorIcon('0100'), isNull);
      expectCached(
        await cache.cachedRevision(verifyFile: false),
        900,
        fixtureHash(v1),
        available: true,
      );
      expectCached(
        await cache.cachedUpdateRevision(),
        0,
        null,
        available: false,
      );

      // A signed request for V2 cannot silently activate V1 SQLite bytes.
      await expectLater(install(cache, 2, 1, v1), throwsFormatException);
      expect(await cache.load(), same(previous));
      expect(await cache.updateIdentity(), (revision: 0, sha256: null));

      final key = await Ed25519().newKeyPair();
      final spki = [..._spkiPrefix, ...(await key.extractPublicKey()).bytes];
      final compressed = Uint8List.fromList(gzip.encode(v2));
      final gzipDigest = fixtureHash(compressed);
      final sqliteDigest = fixtureHash(v2);
      final payload = utf8.encode(
        jsonEncode({
          'kind': 'trafarch.visuals',
          'version': 1,
          'schemaVersion': 2,
          'sequence': 1,
          'publishedAt': '2027-01-02T00:00:00.000Z',
          'contentVersion': sqliteDigest,
          'sqlite': {'sha256': sqliteDigest, 'bytes': v2.length},
          'gzip': {
            'sha256': gzipDigest,
            'bytes': compressed.length,
            'path': '/reference/v2/visuals/blobs/$gzipDigest.sqlite.gz',
          },
        }),
      );
      final signature = await Ed25519().sign(payload, keyPair: key);
      final updater = VisualUpdateService(
        gateway: _FixtureGateway(
          ReferenceUpdateStream.visuals,
          {
            'algorithm': 'Ed25519',
            'keyId': fixtureHash(spki),
            'payload': _unpadded(payload),
            'signature': _unpadded(signature.bytes),
          },
          (requested) {
            expect(requested, gzipDigest);
            expect(cache.snapshot.value, same(previous));
            return compressed;
          },
          version: ReferenceGatewayVersion.v2,
        ),
        trustedSpkiBase64: [base64Encode(spki)],
        readActiveRevision: cache.updateIdentity,
        readCachedRevision: cache.cachedUpdateRevision,
        activate:
            ({required revision, required sha256, required sqliteBytes}) =>
                cache.install(
                  schemaVersion: 2,
                  revision: revision,
                  sha256: sha256,
                  sqliteBytes: sqliteBytes,
                ),
      );
      expect(await updater.update(), VisualUpdateResult.updated);
      final active = (await cache.load())!;
      expect(active.schemaVersion, 2);
      expect(active.revision, 1);
      expect(schemas, [1, 2]);
      expect(
        (await DownloadedVisualPackCache(
          () async => work,
        ).load())?.schemaVersion,
        2,
      );
      expect(await v1Pointer.readAsBytes(), oldPointer);
      expect(fixtureHash(await v1Payload.readAsBytes()), fixtureHash(v1));

      final v2Payload = File.fromUri(
        work.uri.resolve('visual-packs-v2/${fixtureHash(v2)}.sqlite'),
      );
      await v2Payload.delete();
      expect(await cache.load(), same(active));
      final restarted = DownloadedVisualPackCache(() async => work);
      expect((await restarted.load())?.schemaVersion, 1);
      expectCached(
        await restarted.cachedUpdateRevision(),
        1,
        fixtureHash(v2),
        available: false,
      );
      await expectLater(
        install(
          restarted,
          2,
          1,
          visualOperatorFixture(
            work,
            invalidSql: "UPDATE operator_icon SET operator_name = 'Different'",
          ),
        ),
        throwsStateError,
      );
      await install(restarted, 2, 1, v2);
      expect((await restarted.load())?.schemaVersion, 2);
    },
  );

  test('same revision in V1 and V2 changes the visible snapshot', () async {
    final cache = DownloadedVisualPackCache(() async => work);
    final revisions = <int>[];
    cache.changes.addListener(() => revisions.add(cache.changes.value));
    for (final (schema, bytes) in [
      (1, visualFixture(work)),
      (2, visualOperatorFixture(work)),
    ]) {
      await cache.install(
        schemaVersion: schema,
        revision: 7,
        sha256: fixtureHash(bytes),
        sqliteBytes: bytes,
      );
    }
    expect(revisions, [7, 7]);
    expect((await cache.load())?.schemaVersion, 2);
  });

  test('invalid operator rows and bad activation pointers cannot displace a usable pack', () async {
    final cache = DownloadedVisualPackCache(() async => work);
    Future<void> install(Uint8List bytes, int schema) => cache.install(
      schemaVersion: schema,
      revision: 1,
      sha256: fixtureHash(bytes),
      sqliteBytes: bytes,
    );
    await install(visualFixture(work), 1);
    for (final sql in [
      'DROP TABLE line_operator_alias',
      'DROP TABLE city_operator_mapping; CREATE TABLE city_operator_mapping '
          '(city_code TEXT, operator_id TEXT REFERENCES operator_icon(operator_id))',
      "UPDATE operator_icon SET sha256 = 'missing'",
      "UPDATE operator_icon SET operator_name = ' '",
      "UPDATE operator_icon SET operator_id = 'bad-id' WHERE operator_id = '$fixtureCityOperator'; UPDATE city_operator_mapping SET operator_id = 'bad-id'",
      "UPDATE city_operator_mapping SET city_code = '100'",
      "UPDATE line_operator_alias SET source_line_code = '000a'",
      "UPDATE line_operator_alias SET source_line_code = '0000'",
      "UPDATE line_operator_alias SET protocol = 'OTHER'",
      "UPDATE line_operator_alias SET line_code = 'UNMAPPED'",
    ]) {
      await expectLater(
        install(visualOperatorFixture(work, invalidSql: sql), 2),
        throwsFormatException,
      );
      expect((await cache.load())?.schemaVersion, 1, reason: sql);
    }
    await install(visualOperatorFixture(work), 2);
    await File.fromUri(work.uri.resolve('visual-packs-v2/active.json'))
        .writeAsString('{}');
    final restarted = DownloadedVisualPackCache(() async => work);
    expect((await restarted.load())?.schemaVersion, 1);
    expect((await restarted.cachedRevision()).available, isTrue);
    await expectLater(restarted.cachedUpdateRevision(), throwsFormatException);
  });

  test('视觉库检查更新时核对已载入的下载原件，并保留本次仍可用的图标', () async {
    useSupportPath((_) async => work.path);
    final bytes = visualFixture(work);
    final digest = fixtureHash(bytes);
    Future<void> activate() => installDownloadedVisualPack(
      revision: 12,
      sha256: digest,
      sqliteBytes: bytes,
    );
    await activate();
    final original = (await loadDownloadedVisualPack())!;
    expect((await cachedDownloadedVisualRevision()).available, isTrue);
    final file = File.fromUri(
      work.uri.resolve('visual-packs-v1/$digest.sqlite'),
    );
    await file.writeAsBytes(Uint8List(bytes.length));
    expectCached(
      await cachedDownloadedVisualRevision(),
      12,
      digest,
      available: false,
    );
    expect(await loadDownloadedVisualPack(), same(original));
    final data = testReferences();
    final update = ReferenceUpdateCoordinator.production(data);
    addTearDown(update.dispose);
    final usable = await update.readCache!(ReferenceUpdateStream.visuals);
    expect(usable.available, isTrue);
    await file.delete();
    expect((await cachedDownloadedVisualRevision()).available, isFalse);
    expect((await loadDownloadedVisualPack())!.systemSvg('下载城市'), isNotNull);
    await activate();
    expect((await cachedDownloadedVisualRevision()).available, isTrue);
    expect(fixtureHash(await file.readAsBytes()), digest);
  });

  test('目录暂时不可读时，离线提示仍识别本次已加载的站点和视觉资料', () async {
    var blocked = false;
    useSupportPath((_) async {
      if (blocked) throw PlatformException(code: 'TEMPORARILY_UNAVAILABLE');
      return work.path;
    });
    final source = StationFixtureBundle();
    final data = testReferences();
    for (final (protocol, revision, bytes) in [
      ('TU', 9, source.tu),
      ('CU', 7, source.cu),
    ]) {
      await installStations(data, protocol, revision, bytes);
    }
    final bytes = visualFixture(work);
    await install(12, bytes);
    final visuals = DownloadedVisualPackStore(() async {
      await getApplicationSupportDirectory();
      return cache;
    });
    final production = ReferenceUpdateCoordinator.production(data);
    addTearDown(production.dispose);
    final restarted = testReferences();
    await restarted.initialize();
    final offline = ReferenceUpdateCoordinator.withDetails(
      (_) async =>
          throw const VisualUpdateException(VisualUpdateFailure.gateway),
      prepare: production.prepare,
      readCache: (stream) => stream == ReferenceUpdateStream.visuals
          ? visuals.cachedRevision(verifyFile: false)
          : production.readCache!(stream),
    );
    addTearDown(offline.dispose);
    expect((await visuals.load())!.revision, 12);
    blocked = true;
    final report = await offline.check();
    expect(data.knowledge!.packagePaths.keys, unorderedEquals(['TU', 'CU']));
    expect((await visuals.load())!.systemSvg('下载城市'), isNotNull);
    expect(report.map((entry) => entry.available), [true, true, true, false]);
    expect((await offline.readCache!(ReferenceUpdateStream.tu)).revision, 9);
    expect((await offline.readCache!(ReferenceUpdateStream.cu)).revision, 7);
    expectCached(
      await restarted.cachedStationReference('TU', verifyFile: false),
      9,
      fixtureHash(source.tu),
      available: true,
    );
    expectCached(
      await visuals.cachedRevision(verifyFile: false),
      12,
      fixtureHash(bytes),
      available: true,
    );
    // Actual update checks still need to verify the stored activation.
    await expectLater(
      data.cachedStationReference('TU'),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      visuals.cachedRevision(),
      throwsA(isA<PlatformException>()),
    );
  });

  test('冷启动并发检查只读一次目录，徽章可复用快照，后续检查仍核对原件', () async {
    final bytes = visualFixture(work);
    final digest = fixtureHash(bytes);
    await install(12, bytes);
    var requests = 0;
    final restarted = DownloadedVisualPackStore(() async {
      requests++;
      return cache;
    });
    final pending = restarted.cachedRevision();
    expect(restarted.cachedRevision(), same(pending));
    expectCached(await pending, 12, digest, available: true);
    final pack = (await restarted.load())!;
    expect(pack.systemSvg('下载城市'), isNotNull);
    expect(requests, 1);
    final catalog = GalleryRailLineCatalog.fromDownloaded(pack);
    expect(GalleryRailLineCatalog.fromDownloaded(pack), same(catalog));
    await File.fromUri(cache.uri.resolve('$digest.sqlite'))
        .writeAsBytes(Uint8List(bytes.length));
    expect((await restarted.cachedRevision()).available, isFalse);
    expect(await restarted.load(), same(pack));
    expect(
      (await restarted.cachedRevision(verifyFile: false)).available,
      isTrue,
    );
    expect(requests, 2);
  });

  test('徽章与更新检查同时首次读取时共用同一次目录和资料读取', () async {
    await installDefault();
    for (final badgeFirst in [false, true]) {
      final gate = Completer<Directory>();
      var requests = 0;
      final restarted = DownloadedVisualPackStore(() {
        requests++;
        return gate.future;
      });
      final early = badgeFirst ? restarted.load() : null;
      final check = restarted.cachedRevision();
      final badge = early ?? restarted.load();
      expect(restarted.load(), same(badge));
      gate.complete(cache);
      expect((await check).available, isTrue);
      expect((await badge)?.revision, 12);
      expect(requests, 1, reason: 'badgeFirst=$badgeFirst');
    }
  });

  test('旧检查尚未结束时启用新版，后续检查和线路索引立即使用新快照', () async {
    final bytes = visualFixture(work);
    final replacement = visualFixture(work, secondLine: true);
    await install(12, bytes);
    final old = GalleryRailLineCatalog.fromDownloaded((await store.load())!);
    final updated = Directory.fromUri(work.uri.resolve('updated/'));
    final gate = Completer<Directory>();
    var requests = 0;
    final restarted = DownloadedVisualPackStore(() {
      if (++requests == 1) return gate.future;
      return Future.value(updated);
    });
    final pending = restarted.cachedRevision();
    await installFixture(restarted.install, 13, replacement);
    final fresh = restarted.cachedRevision();
    expect(fresh, isNot(same(pending)));
    expect((await fresh).revision, 13);
    gate.complete(cache);
    expect((await pending).revision, 12);
    final pack = (await restarted.load())!;
    final current = GalleryRailLineCatalog.fromDownloaded(pack);
    expect(current.icon('0100', '2号线'), isNotNull);
    expect(old.icon('0100', '2号线'), isNull);
    expect(pack.revision, 13);
  });

  test('视觉库检查遇到损坏的版本指针不能当成未安装，修复后可重新检查', () async {
    await installDefault();
    final pointer = File.fromUri(cache.uri.resolve('active.json'));
    final saved = await pointer.readAsBytes();
    await pointer.writeAsString('{}');
    final restarted = openStore();
    await expectLater(restarted.cachedRevision(), throwsFormatException);
    await pointer.writeAsBytes(saved);
    expect((await restarted.cachedRevision()).available, isTrue);
  });

  for (final verifyFile in [false, true]) {
    test('冷启动视觉原件缺失，同版恢复后复用本地文件并通知图标 verifyFile=$verifyFile', () async {
      final bytes = visualFixture(work);
      final digest = fixtureHash(bytes);
      await install(12, bytes);
      final payload = File.fromUri(cache.uri.resolve('$digest.sqlite'));
      await payload.delete();
      var reads = 0;
      final restarted = DownloadedVisualPackStore(() async {
        reads++;
        return cache;
      });
      final revisions = <int>[];
      restarted.changes.addListener(
        () => revisions.add(restarted.changes.value),
      );
      expect(await restarted.load(), isNull);
      expect(await restarted.load(), isNull);
      expect(reads, 1);
      expect(revisions, isEmpty);

      await install(12, bytes);
      final check = restarted.cachedRevision(verifyFile: verifyFile);
      final other = restarted.cachedRevision(verifyFile: !verifyFile);
      expectCached(await check, 12, digest, available: true);
      expectCached(await other, 12, digest, available: true);
      expect((await restarted.load())?.systemSvg('下载城市'), isNotNull);
      expect(revisions, [12]);
      expect(reads, 2);
    });
  }

  test('启动时临时无法访问视觉目录，后续加载重试并刷新已显示的线路图标', () async {
    await installDefault();
    var requests = 0;
    final interrupted = DownloadedVisualPackStore(() async {
      if (++requests == 1) throw const FileSystemException('temporarily busy');
      return cache;
    });
    final revisions = <int>[];
    interrupted.changes.addListener(
      () => revisions.add(interrupted.changes.value),
    );
    expect(await interrupted.load(), isNull);
    expect(revisions, isEmpty);
    final retry = interrupted.load();
    expect(interrupted.load(), same(retry));
    expect((await retry)?.systemSvg('下载城市'), isNotNull);
    expect(revisions, [12]);
    expect(await interrupted.load(), same(await retry));
    expect(requests, 2);
  });

  test('系统首次未返回应用支持目录，后续离线检查可重新载入本机视觉库', () async {
    final bytes = visualFixture(work);
    await install(12, bytes);
    var ready = false;
    useSupportPath((_) async => ready ? cache.path : null);
    final restarted = DownloadedVisualPackStore(getApplicationSupportDirectory);
    expect(await restarted.load(), isNull);
    ready = true;
    final session = await restarted.cachedRevision(verifyFile: false);
    expectCached(session, 12, fixtureHash(bytes), available: true);
    expect((await restarted.load())!.systemSvg('下载城市'), isNotNull);
    expect(restarted.changes.value, 12);
  });

  test('迟到的视觉目录错误不撤下已成功启用的新版', () async {
    final bytes = visualFixture(work);
    final first = Completer<Directory>();
    var requests = 0;
    final interrupted = DownloadedVisualPackStore(() {
      if (++requests == 1) return first.future;
      return Future.value(cache);
    });
    final old = interrupted.load();
    await installFixture(interrupted.install, 15, bytes);
    final active = interrupted.load();
    first.completeError(const FileSystemException('late error'));
    expect(await old, isNull);
    expect(interrupted.load(), same(active));
    expect((await active)?.revision, 15);
    expect(interrupted.changes.value, 15);
    expect(requests, 2);
  });

  test(
    'reopens persisted revision with only downloaded icons and colors',
    () async {
      expect(await store.load(), isNull);
      final bytes = visualFixture(work);
      await install(12, bytes);
      expect(store.changes.value, 12);
      final restarted = openStore();
      expectActive(await restarted.identity(), 12, fixtureHash(bytes));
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
      expectIcon(catalog, '1号线', 'download');
      expect(catalog.icon('0100', '2号线'), isNull);
      expect(catalog.paletteColor('2900', '1号线'), isNull);
      expect(catalog.paletteColor('0100', '2号线')?.toARGB32(), 0xff010203);
    },
  );

  test(
    'invalid SQLite, schema, references and digest leave active state alone',
    () async {
      final base = visualFixture(work);
      await install(5, base);
      final corrupt = Uint8List.fromList([1, 2, 3]);
      await expectLater(install(6, corrupt), throwsA(anything));
      for (final (revision, sql) in [
        (7, 'PRAGMA user_version=2'),
        (8, 'DELETE FROM visual_pack_file'),
        (9, 'DELETE FROM svg_blob'),
      ]) {
        await expectLater(
          install(revision, visualFixture(work, invalidSql: sql)),
          throwsFormatException,
        );
      }
      await expectLater(
        install(10, base, digest: '0' * 64),
        throwsFormatException,
      );
      expectActive(await store.identity(), 5, fixtureHash(base));
      expect((await store.load())?.revision, 5);
      expect(store.changes.value, 5);
    },
  );

  test(
    'concurrent lower and conflicting revisions cannot replace newer content',
    () async {
      final base = visualFixture(work);
      final different = visualFixture(work, cityName: 'Other city');
      final newer = install(5, base);
      final older = install(4, base);
      await expectLater(older, throwsStateError);
      await newer;
      await expectLater(install(5, different), throwsStateError);
      expectActive(await store.identity(), 5, fixtureHash(base));
      await install(6, different);
      expect((await store.load())?.systemSvg('Other city'), isNotNull);
    },
  );

  test(
    'unreadable payload falls back without erasing persisted rollback floor',
    () async {
      final base = visualFixture(work);
      await install(7, base);
      File.fromUri(cache.uri.resolve('${fixtureHash(base)}.sqlite'))
          .writeAsStringSync('broken');
      final restarted = openStore();
      expect(await restarted.load(), isNull);
      expectActive(await restarted.identity(), 7, fixtureHash(base));
      await expectLater(
        installFixture(restarted.install, 6, base),
        throwsStateError,
      );
      await installFixture(restarted.install, 7, base);
      expect((await restarted.load())?.revision, 7);
    },
  );
}

const _spkiPrefix = [48, 42, 48, 5, 6, 3, 43, 101, 112, 3, 33, 0];
String _unpadded(List<int> data) => base64UrlEncode(data).replaceAll('=', '');

class _FixtureGateway extends ReferenceGatewayClient {
  _FixtureGateway(
    ReferenceUpdateStream stream,
    this.envelope,
    this.blob, {
    super.version,
  }) : super(origin: Uri.https('example.invalid'), stream: stream);

  final Map<String, dynamic> envelope;
  final Uint8List Function(String) blob;

  @override
  Future<Map<String, dynamic>> fetchManifest() async => envelope;

  @override
  Future<Uint8List> fetchBlob(String sha256) async => blob(sha256);
}
