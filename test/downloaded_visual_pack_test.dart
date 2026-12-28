import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/platform/attestation/reference_gateway_client.dart';
import 'package:transit_card_analyzer/services/downloaded_bus_tu.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';

import 'support/online_reference_fixture.dart';
import 'support/rail_visual_fixture.dart';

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
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathChannel, (_) async => work.path);
    addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
    final references = ReferenceDataController(rootBundle);
    addTearDown(references.dispose);
    final tuBefore = await references.activeVisualReference('TU');
    final cuBefore = await references.activeVisualReference('CU');
    expect(tuBefore, (revision: 0, sha256: null));
    expect(cuBefore, (revision: 0, sha256: null));
    final source = StationFixtureBundle();
    final tu = source.tu;
    final cu = source.cu;
    final bus = busFixture();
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
    expect(await busStore.identity(), (revision: 1, sha256: _hash(bus)));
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
    expect(blobs, order);
    expect(stationInstalls, [
      ReferenceUpdateStream.tu,
      ReferenceUpdateStream.cu,
    ]);
    stationInstalls.clear();

    // The second launch has a hot snapshot. Removing only the visual file
    // must trigger a signed, same-revision repair without fetching other data.
    final payload = File.fromUri(cache.uri.resolve('${_hash(sqlite)}.sqlite'));
    await payload.delete();
    blobs.clear();
    final repair = startup();
    expect((await repair.check())[2].message, '视觉库：已更新');
    repair.dispose();
    expect(blobs, [ReferenceUpdateStream.visuals]);
    expect(_hash(await payload.readAsBytes()), _hash(sqlite));

    // Old station data can be used with the new visual data. A later round
    // advances TU even though the CU and visual downloads fail validation.
    expect(references.knowledge!.packageHashes['TU'], _hash(tu));
    expect(references.knowledge!.packageHashes['CU'], _hash(cu));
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

  test('视觉库检查更新时核对已载入的下载原件，并保留本次仍可用的图标', () async {
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathChannel, (_) async => work.path);
    addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
    final bytes = visualFixture(work);
    final digest = _hash(bytes);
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
    expect(await cachedDownloadedVisualRevision(), (
      revision: 12,
      sha256: digest,
      available: false,
    ));
    expect(await loadDownloadedVisualPack(), same(original));
    final data = ReferenceDataController(rootBundle);
    addTearDown(data.dispose);
    final update = ReferenceUpdateCoordinator.production(data);
    addTearDown(update.dispose);
    final usable = await update.readCache!(ReferenceUpdateStream.visuals);
    expect(usable.available, isTrue);
    await file.delete();
    expect((await cachedDownloadedVisualRevision()).available, isFalse);
    expect((await loadDownloadedVisualPack())!.systemSvg('下载城市'), isNotNull);
    await activate();
    expect((await cachedDownloadedVisualRevision()).available, isTrue);
    expect(_hash(await file.readAsBytes()), digest);
  });

  test('目录暂时不可读时，离线提示仍识别本次已加载的站点和视觉资料', () async {
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var blocked = false;
    messenger.setMockMethodCallHandler(paths, (_) async {
      if (blocked) throw PlatformException(code: 'TEMPORARILY_UNAVAILABLE');
      return work.path;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final source = StationFixtureBundle();
    final data = ReferenceDataController(rootBundle);
    addTearDown(data.dispose);
    for (final (protocol, revision, bytes) in [
      ('TU', 9, source.tu),
      ('CU', 7, source.cu),
    ]) {
      await data.activateVisualReference(
        protocol,
        revision: revision,
        sha256: _hash(bytes),
        sqliteBytes: bytes,
      );
    }
    final bytes = visualFixture(work);
    await install(12, bytes);
    final visuals = DownloadedVisualPackStore(() async {
      await getApplicationSupportDirectory();
      return cache;
    });
    final production = ReferenceUpdateCoordinator.production(data);
    addTearDown(production.dispose);
    final restarted = ReferenceDataController(rootBundle);
    addTearDown(restarted.dispose);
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
    expect(await restarted.cachedStationReference('TU', verifyFile: false), (
      revision: 9,
      sha256: _hash(source.tu),
      available: true,
    ));
    expect(await visuals.cachedRevision(verifyFile: false), (
      revision: 12,
      sha256: _hash(bytes),
      available: true,
    ));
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
    final digest = _hash(bytes);
    await install(12, bytes);
    var requests = 0;
    final restarted = DownloadedVisualPackStore(() async {
      requests++;
      return cache;
    });
    final pending = restarted.cachedRevision();
    expect(restarted.cachedRevision(), same(pending));
    expect(await pending, (revision: 12, sha256: digest, available: true));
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
    final bytes = visualFixture(work);
    await install(12, bytes);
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
    await restarted.install(
      revision: 13,
      sha256: _hash(replacement),
      sqliteBytes: replacement,
    );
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
    final bytes = visualFixture(work);
    await install(12, bytes);
    final pointer = File.fromUri(cache.uri.resolve('active.json'));
    final saved = await pointer.readAsBytes();
    await pointer.writeAsString('{}');
    final restarted = DownloadedVisualPackStore(() async => cache);
    await expectLater(restarted.cachedRevision(), throwsFormatException);
    await pointer.writeAsBytes(saved);
    expect((await restarted.cachedRevision()).available, isTrue);
  });

  test('启动时临时无法访问视觉目录，后续加载重试并刷新已显示的线路图标', () async {
    final bytes = visualFixture(work);
    await install(12, bytes);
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
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var ready = false;
    messenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => ready ? cache.path : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
    final restarted = DownloadedVisualPackStore(getApplicationSupportDirectory);
    expect(await restarted.load(), isNull);
    ready = true;
    final session = await restarted.cachedRevision(verifyFile: false);
    expect(session, (revision: 12, sha256: _hash(bytes), available: true));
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
    await interrupted.install(
      revision: 15,
      sha256: _hash(bytes),
      sqliteBytes: bytes,
    );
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
      final base = visualFixture(work);
      await install(5, base);
      final corrupt = Uint8List.fromList([1, 2, 3]);
      await expectLater(install(6, corrupt), throwsA(anything));
      await expectLater(
        install(7, visualFixture(work, invalidSql: 'PRAGMA user_version=2')),
        throwsFormatException,
      );
      await expectLater(
        install(
          8,
          visualFixture(work, invalidSql: 'DELETE FROM visual_pack_file'),
        ),
        throwsFormatException,
      );
      await expectLater(
        install(9, visualFixture(work, invalidSql: 'DELETE FROM svg_blob')),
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
      final base = visualFixture(work);
      final different = visualFixture(work, cityName: 'Other city');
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
      final base = visualFixture(work);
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
