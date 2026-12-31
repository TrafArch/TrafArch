import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_cache.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_updates.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/station_codes.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';
import 'package:transit_card_analyzer/gallery/gallery_knowledge_index.dart';

import 'support/reference_storage.dart';
import 'support/online_reference_fixture.dart';
import 'support/test_database.dart' show MissingTestAssets;
import 'support/tu_scenario.dart';

class _ObservedAssets extends CachingAssetBundle {
  final keys = <String>{};

  @override
  Future<ByteData> load(String key) {
    keys.add(key);
    return rootBundle.load(key);
  }
}

class _InterruptedAssets extends MissingTestAssets {
  VoidCallback? onLoad;

  @override
  Future<ByteData> load(String key) {
    onLoad?.call();
    return super.load(key);
  }
}

// Observe the actual reads of downloaded and installed fixture files. SQLite
// still opens the real paths, and all metadata comes from the filesystem.
final class _PackageReads extends IOOverrides {
  final counts = <String, int>{};
  Future<void> Function(String name)? beforeRead;
  void Function(String name, bool syncStat)? beforeAccess;
  Uint8List? inspectionReplacement;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    final name = file.uri.pathSegments.last;
    if (name == 'candidate.sqlite' && inspectionReplacement != null) {
      return _ReplacedCandidate(file, inspectionReplacement!);
    }
    if (!RegExp(r'^(?:tu-|cu-)?[0-9a-f]{64}\.sqlite$').hasMatch(name)) {
      return file;
    }
    return _ObservedPackage(file, () async {
      counts.update(name, (n) => n + 1, ifAbsent: () => 1);
      await beforeRead?.call(name);
    }, (syncStat) => beforeAccess?.call(name, syncStat));
  }
}

class _ReplacedCandidate extends Fake implements File {
  _ReplacedCandidate(this.file, this.replacement);
  final File file;
  final Uint8List replacement;

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) => file.writeAsBytes(replacement, mode: mode, flush: flush);
}

class _ObservedPackage extends ObservedFixtureFile {
  _ObservedPackage(super.file, this.beforeRead, this.beforeAccess);
  final Future<void> Function() beforeRead;
  final void Function(bool syncStat) beforeAccess;

  @override
  String get path {
    beforeAccess(false);
    return file.path;
  }

  @override
  FileStat statSync() {
    beforeAccess(true);
    return file.statSync();
  }

  @override
  Future<Uint8List> readAsBytes() async {
    await beforeRead();
    return file.readAsBytes();
  }

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    await beforeRead();
    yield* file.openRead(start, end);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory support;
  late Uint8List tu;
  late Uint8List cu;

  setUpAll(() {
    final fixture = StationFixtureBundle();
    tu = fixture.tu;
    cu = fixture.cu;
  });

  setUp(() async {
    support = await Directory.systemTemp.createTemp('protected-reference-');
    setSupportPath((_) async => support.path);
  });

  tearDown(() async {
    setSupportPath(null);
    await support.delete(recursive: true);
  });

  File installed(String name) =>
      File('${support.path}/trafarch_reference_updates/$name');

  File installedPayload(Uint8List bytes) =>
      installed('${fixtureHash(bytes)}.sqlite');

  File runtimeCopy(String protocol, String hash) =>
      File('${support.path}/trafarch_reference/$protocol-$hash.sqlite');

  Future<FileSystemEntity> damageTu(
    File file, {
    required bool missing,
    required int offset,
  }) {
    if (missing) return file.delete();
    final altered = Uint8List.fromList(tu)..[offset] ^= 1;
    return file.writeAsBytes(altered, flush: true);
  }

  Future<void> rejectTu(
    ReferenceDataController controller,
    int revision,
    Uint8List bytes, {
    String? digest,
  }) => expectLater(
    installStations(controller, 'TU', revision, bytes, digest: digest),
    throwsFormatException,
  );

  Future<void> installPair([AssetBundle? assets]) async {
    final first = ReferenceDataController(assets ?? MissingTestAssets());
    try {
      await installStations(first, 'TU', 9, tu);
      await installStations(first, 'CU', 7, cu);
    } finally {
      first.dispose();
    }
  }

  Future<List<ReferenceUpdateEntry>> failedCheck(
    ReferenceDataController controller, [
    VisualUpdateException failure = const VisualUpdateException(
      VisualUpdateFailure.gateway,
    ),
  ]) {
    final production = ReferenceUpdateCoordinator.production(controller);
    addTearDown(production.dispose);
    final update = ReferenceUpdateCoordinator.withDetails(
      (_) async => throw failure,
      prepare: production.prepare,
      readCache: production.readCache,
    );
    addTearDown(update.dispose);
    return update.check();
  }

  test('全新安装和更新只从应用资源读取发行方与 Suica，重启可还原两个站点包', () async {
    final assets = _ObservedAssets();
    final first = ReferenceDataController(assets);
    try {
      await first.initialize();
      expect(first.error, isNull);
      expect(first.knowledge!.loadIssues, isEmpty);
      expect(first.knowledge!.packagePaths, isEmpty);
      expect(first.knowledge!.suicaStations, isNotNull);
      expect(
        first.resolveStationMatch('1000', '0001').confidence,
        StationMatchConfidence.unavailable,
      );
      expectCached(
        await first.cachedStationReference('TU'),
        0,
        null,
        available: false,
      );

      await installStations(first, 'CU', 3, cu);
      expect(first.knowledge!.packagePaths.keys, ['CU']);
      expect(
        assets.keys,
        unorderedEquals([
          'assets/data/card_provider_registry.json',
          'assets/suica/manifest.json',
          'assets/suica/suica_stationcode.db',
        ]),
      );
      expectCached(
        await first.cachedStationReference('CU'),
        3,
        fixtureHash(cu),
        available: true,
      );
      await rejectTu(first, 1, cu);
      expect(first.knowledge!.packagePaths.keys, ['CU']);
    } finally {
      first.dispose();
    }

    final restart = ReferenceDataController(rootBundle);
    try {
      await restart.initialize();
      expect(restart.knowledge!.packagePaths.keys, ['CU']);
      expect(restart.knowledge!.loadIssues, isEmpty);
      await installStations(restart, 'TU', 1, tu);
      expect(
        restart.knowledge!.packagePaths.keys,
        unorderedEquals(['TU', 'CU']),
      );
    } finally {
      restart.dispose();
    }
  });

  test('恢复 TU 时目录短暂不可读，保持 CU 查询并在下次离线检查重试 TU', () async {
    await installPair(rootBundle);
    var calls = 0;
    var blocked = true;
    setSupportPath((_) async {
      // Reading the update directory succeeds. Only the first package's
      // access to local storage is interrupted.
      if (blocked && ++calls == 2) {
        throw PlatformException(code: 'TEMPORARILY_UNAVAILABLE');
      }
      return support.path;
    });
    final controller = testReferences();
    await controller.initialize();
    final partial = controller.knowledge!;
    expect(partial.packagePaths.keys, ['CU']);
    calls = 0;
    await controller.initialize();
    expect(controller.knowledge, same(partial));
    blocked = false;
    final report = await failedCheck(controller);
    expect(
      controller.knowledge!.packagePaths.keys,
      unorderedEquals(['TU', 'CU']),
    );
    expect(report.take(2).every((entry) => entry.available == true), isTrue);
    final loaded = controller.knowledge;
    await controller.initialize();
    expect(controller.knowledge, same(loaded));
  });

  test('并发初始化共用一次 TU/CU 原件和运行副本校验，直接用已核验的连接查询', () async {
    await installPair();
    final reads = _PackageReads();
    final controller = testReferences(MissingTestAssets());
    await IOOverrides.runWithIOOverrides(
      () => Future.wait([controller.initialize(), controller.initialize()]),
      reads,
    );
    expect(controller.error, isNull);
    final knowledge = controller.knowledge!;
    expect(knowledge.packageHashes, {
      'TU': fixtureHash(tu),
      'CU': fixtureHash(cu),
    });
    expect(knowledge.tuStations!.db.select('SELECT 1'), hasLength(1));
    expect(
      knowledge.cuRepository!.package.document('card_catalog'),
      isA<Map>(),
    );
    expect(reads.counts, {
      '${fixtureHash(tu)}.sqlite': 1,
      'tu-${fixtureHash(tu)}.sqlite': 1,
      '${fixtureHash(cu)}.sqlite': 1,
      'cu-${fixtureHash(cu)}.sqlite': 1,
    });
  });

  Uint8List largeCu({String city = '测试城市', int tables = 0}) => cuFixture(
    addRows: (db) {
      db.execute(
        'CREATE TABLE padding(data BLOB);'
        'INSERT INTO padding VALUES(zeroblob(1048576))',
      );
      db.execute(
        "UPDATE region_codes SET region_name=? WHERE region_code='0009'",
        [city],
      );
      for (var i = 0; i < tables; i++) {
        db.execute('CREATE TABLE sample_$i (id INTEGER)');
      }
    },
  );

  test('热更新大包复用已验证的运行库，不在主线程回读原件，保留缺原件的同版另一库', () async {
    final large = largeCu(tables: 16);
    final hash = fixtureHash(large);
    final controller = testReferences(MissingTestAssets());
    await installStations(controller, 'TU', 5, tu);
    await installedPayload(tu).delete();
    final reads = _PackageReads();
    await IOOverrides.runWithIOOverrides(
      () => installStations(controller, 'CU', 9, large),
      reads,
    );
    final knowledge = controller.knowledge!;
    expect(knowledge.packageHashes, {'TU': fixtureHash(tu), 'CU': hash});
    expect(controller.cuCityNameOf('0009'), '测试城市');
    expect(knowledge.tuStations!.db.select('SELECT 1'), hasLength(1));
    expect(reads.counts['$hash.sqlite'], isNull);
    expect(fixtureHash(await installed('$hash.sqlite').readAsBytes()), hash);
    expect((await controller.cachedStationReference('CU')).available, isTrue);
  });

  test('热更新交接时退出，未领用的运行副本可清理且不切换发布记录', () async {
    final large = largeCu();
    final hash = fixtureHash(large);
    final controller = ReferenceDataController(MissingTestAssets());
    await controller.initialize();
    var stopped = false;
    final reads = _PackageReads()
      ..beforeAccess = (name, _) {
        if (!stopped && name == '$hash.sqlite') {
          stopped = true;
          controller.dispose();
        }
      };
    addTearDown(() {
      if (!stopped) controller.dispose();
    });
    await expectLater(
      IOOverrides.runWithIOOverrides(
        () => installStations(controller, 'CU', 9, large),
        reads,
      ),
      throwsStateError,
    );
    expect(stopped, isTrue);
    expect(await installed('CU.json').exists(), isFalse);
    await ReferenceCache.prune(const {});
    expect(await runtimeCopy('cu', hash).exists(), isFalse);
  });

  for (final changeRuntimeCopy in [false, true]) {
    test('热更新核验实际发布文件和交接副本，失败仍用旧库 runtime=$changeRuntimeCopy', () async {
      final controller = testReferences(MissingTestAssets());
      await installStations(controller, 'CU', 7, cu);
      final previous = controller.knowledge;
      final large = largeCu();
      final hash = fixtureHash(large);
      final payload = installed('$hash.sqlite');
      final runtime = runtimeCopy('cu', hash);
      var changed = false;
      final reads = _PackageReads()
        ..beforeAccess = (name, finalStat) {
          if (changed || name != '$hash.sqlite' || !payload.existsSync()) {
            return;
          }
          if (changeRuntimeCopy) {
            if (!finalStat) return;
            // Invalidate the checked runtime file between verification and
            // handoff, even though its length and table counts still match.
            runtime.setLastModifiedSync(DateTime.utc(2020));
          } else {
            final altered = Uint8List.fromList(large)..[large.length - 1] ^= 1;
            payload.writeAsBytesSync(altered, flush: true);
          }
          changed = true;
        };
      await expectLater(
        IOOverrides.runWithIOOverrides(
          () => installStations(controller, 'CU', 8, large),
          reads,
        ),
        throwsFormatException,
      );
      expect(changed, isTrue);
      expect(controller.knowledge, same(previous));
      expect((await controller.cachedStationReference('CU')).revision, 7);
      await installStations(controller, 'CU', 8, large);
      expect(controller.knowledge!.packageHashes['CU'], hash);
      expect(fixtureHash(await payload.readAsBytes()), hash);
      expect(controller.cuCityNameOf('0009'), '测试城市');
    });
  }

  for (final large in [false, true]) {
    test('站点库交接期间下载原件丢失或损坏，保留冷启动可用的旧版 large=$large', () async {
      final assets = _InterruptedAssets();
      final controller = testReferences(assets);
      await installStations(controller, 'CU', 7, cu);
      final previous = controller.knowledge;
      final record = await installed('CU.json').readAsString();
      final next = large ? largeCu() : cuFixture(view: CuView.labels);
      final payload = installedPayload(next);
      var interrupted = false;
      assets.onLoad = () {
        if (interrupted || !payload.existsSync()) return;
        if (large) {
          final damaged = Uint8List.fromList(next)..[next.length - 1] ^= 1;
          payload.writeAsBytesSync(damaged, flush: true);
        } else {
          payload.deleteSync();
        }
        interrupted = true;
      };
      await expectLater(
        installStations(controller, 'CU', 8, next),
        throwsFormatException,
      );
      expect(interrupted, isTrue);
      expect(controller.knowledge, same(previous));
      expect(await installed('CU.json').readAsString(), record);
      expect(await installed('CU.pending').exists(), isFalse);
      final restarted = testReferences(MissingTestAssets());
      expectCached(
        await restarted.cachedStationReference('CU'),
        7,
        fixtureHash(cu),
        available: true,
      );
      await installStations(controller, 'CU', 8, next);
      expectCached(
        await controller.cachedStationReference('CU'),
        8,
        fixtureHash(next),
        available: true,
      );
    });
  }

  test('大包热更新校验实际写入的临时文件，等长替换不进入安装目录', () async {
    final large = largeCu();
    final hash = fixtureHash(large);
    final other = largeCu(city: '替换城市');
    expect(other.length, large.length);
    final store = ReferenceUpdates(MissingTestAssets());
    await expectLater(
      IOOverrides.runWithIOOverrides(
        () => store.stageProtected('CU', hash, large),
        _PackageReads()..inspectionReplacement = other,
      ),
      throwsFormatException,
    );
    expect(await installed('$hash.sqlite').exists(), isFalse);
    expect(await installed('CU.json').exists(), isFalse);
    expect(await installed('CU.json').parent.list().isEmpty, isTrue);
    expect(await runtimeCopy('cu', hash).exists(), isFalse);
  });

  test('大包内存摘要处理让出事件循环，仍核验到最后一字节', () async {
    final large = largeCu();
    final hash = fixtureHash(large);
    large[large.length - 1] ^= 1;
    final bundle = StationPackageBundle(MissingTestAssets(), {
      'CU': (spec: {'sha256': hash, 'bytes': large.length}, bytes: large),
    });
    var processed = false;
    Timer.run(() => processed = true);
    await expectLater(
      ReferencePackage.open('CU', bundle: bundle),
      throwsFormatException,
    );
    expect(processed, isTrue);
    expect(await support.list().isEmpty, isTrue);
  });

  test('大包逐表核验期间可以处理事件，仍拒绝末表计数错误', () async {
    final large = largeCu(tables: 64);
    final spec = <String, dynamic>{
      'sha256': fixtureHash(large),
      'bytes': large.length,
      'content_version': 'fixture-v1',
      'tables': {for (var i = 0; i < 64; i++) 'sample_$i': 0, 'regions': 2},
    };
    final bundle = StationPackageBundle(MissingTestAssets(), {
      'CU': (spec: spec, bytes: large),
    });
    var processed = false;
    final access = _PackageReads()
      ..beforeAccess = (_, syncStat) {
        // Queue an event after the final digest and immediately before SQLite.
        if (syncStat) Timer.run(() => processed = true);
      };
    await expectLater(
      IOOverrides.runWithIOOverrides(
        () => ReferencePackage.open('CU', bundle: bundle),
        access,
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('table count mismatch: regions'),
        ),
      ),
    );
    expect(processed, isTrue);
  });

  test('大包后台核验结束到打开连接前等长替换副本，不发布错误资料并可重试', () async {
    final large = largeCu();
    final hash = fixtureHash(large);
    final store = ReferenceUpdates(MissingTestAssets());
    final staged = await store.stageProtected('CU', hash, large);
    await store.activateProtected('CU', staged.spec, 12);
    final copy = runtimeCopy('cu', hash);
    final replacement = await File('${support.path}/replacement.sqlite')
        .writeAsBytes(largeCu(city: '替换城市'));
    expect(await replacement.length(), large.length);
    await replacement.setLastModified(
      (await copy.lastModified()).subtract(const Duration(minutes: 1)),
    );
    var verifying = false;
    var replaced = false;
    final access = _PackageReads()
      ..beforeAccess = (name, _) {
        // The worker receives both paths synchronously. Replace the file at
        // the first owner-side check or SQLite open after its result arrives.
        if (name == '$hash.sqlite') {
          scheduleMicrotask(() => verifying = true);
        } else if (verifying && !replaced && name == 'cu-$hash.sqlite') {
          replacement.renameSync(copy.path);
          replaced = true;
        }
      };
    final controller = testReferences(MissingTestAssets());
    await IOOverrides.runWithIOOverrides(controller.initialize, access);
    expect(replaced, isTrue);
    expect(controller.cuCityNameOf('0009'), isNull);
    expect(controller.knowledge!.packagePaths, isEmpty);
    await controller.initialize();
    expect(controller.cuCityNameOf('0009'), '测试城市');
    expect(fixtureHash(await copy.readAsBytes()), hash);
  });

  test('大包在后台核验原件和副本，修复损坏副本但拒绝同长度损坏的原件', () async {
    final large = largeCu();
    final hash = fixtureHash(large);
    final store = ReferenceUpdates(MissingTestAssets());
    final staged = await store.stageProtected('CU', hash, large);
    await store.activateProtected('CU', staged.spec, 12);
    final payload = installed('$hash.sqlite');
    final copy = runtimeCopy('cu', hash);
    final reads = _PackageReads();
    final first = ReferenceDataController(MissingTestAssets());
    try {
      await IOOverrides.runWithIOOverrides(first.initialize, reads);
      expect(first.knowledge!.packageHashes, {'CU': hash});
      expect(first.cuCityNameOf('2000'), '测试城市');
      expect(reads.counts, isEmpty);
    } finally {
      first.dispose();
    }

    final corrupt = Uint8List.fromList(large)..[large.length - 1] ^= 1;
    await copy.writeAsBytes(corrupt, flush: true);
    final repaired = [
      for (var i = 0; i < 3; i++) ReferenceDataController(MissingTestAssets()),
    ];
    final other = await File('${support.path}/other.sqlite')
        .writeAsBytes(corrupt);
    try {
      await Future.wait([
        for (final controller in repaired) controller.initialize(),
        // A concurrent caller with the same declared digest must still verify
        // its own source, even while the valid callers are repairing the copy.
        expectLater(
          ReferencePackage.openDownloaded(
            'CU',
            staged.spec,
            other,
            large.length,
          ).then((package) => package.close()),
          throwsFormatException,
        ),
      ]);
      while (repaired.isNotEmpty) {
        final knowledge = repaired.last.knowledge!;
        expect(knowledge.packageHashes, {'CU': hash});
        expect(
          knowledge.cuRepository!.package.document('card_catalog'),
          isA<Map>(),
        );
        repaired.removeLast().dispose();
      }
      expect(fixtureHash(await copy.readAsBytes()), hash);
    } finally {
      for (final controller in repaired) {
        controller.dispose();
      }
    }

    await payload.writeAsBytes(corrupt, flush: true);
    final rejected = testReferences(MissingTestAssets());
    expectCached(
      await rejected.cachedStationReference('CU'),
      12,
      hash,
      available: false,
    );
    expect(rejected.knowledge!.packagePaths, isEmpty);
    expect(fixtureHash(await copy.readAsBytes()), hash);
  });

  test('恢复期间已验证的连接防止其他控制器误删，提前销毁后释放全部副本', () async {
    await installPair();
    final tuCopy = runtimeCopy('tu', fixtureHash(tu));
    final cuCopy = runtimeCopy('cu', fixtureHash(cu));
    final waiting = Completer<void>();
    final resume = Completer<void>();
    final reads = _PackageReads()
      ..beforeRead = (name) async {
        if (name == '${fixtureHash(cu)}.sqlite' && !waiting.isCompleted) {
          waiting.complete();
          await resume.future;
        }
      };
    final controller = ReferenceDataController(MissingTestAssets());
    final loading = IOOverrides.runWithIOOverrides(
      controller.initialize,
      reads,
    );
    try {
      await Future.any([waiting.future, loading]);
      expect(waiting.isCompleted, isTrue);
      await ReferenceCache.prune({'CU': fixtureHash(cu)});
      expect(await tuCopy.exists(), isTrue);
    } finally {
      controller.dispose();
      resume.complete();
      await loading;
    }
    expect(controller.knowledge, isNull);
    await ReferenceCache.prune(const {});
    expect(await tuCopy.exists(), isFalse);
    expect(await cuCopy.exists(), isFalse);
  });

  test('离线补载 TU 时 CU 原件已丢失，保留本次会话已验证的 CU', () async {
    await installPair();
    var calls = 0;
    setSupportPath((_) async {
      if (++calls == 2) throw PlatformException(code: 'TEMPORARY');
      return support.path;
    });
    final controller = testReferences(MissingTestAssets());
    await controller.initialize();
    final partial = controller.knowledge!;
    expect(partial.packagePaths.keys, ['CU']);
    await installedPayload(cu).delete();

    await controller.initialize();
    expect(controller.error, isNull);
    expect(controller.knowledge!.packageHashes, {
      'TU': fixtureHash(tu),
      'CU': fixtureHash(cu),
    });
    expect(
      controller.knowledge!.packagePaths['CU'],
      partial.packagePaths['CU'],
    );
    expect((await controller.cachedStationReference('CU')).available, isFalse);
    expect(
      (await controller.cachedStationReference(
        'CU',
        verifyFile: false,
      )).available,
      isTrue,
    );
  });

  for (final opening in [false, true]) {
    test(
      '离线补载 TU 已完成校验，${opening ? '打开库' : '组装资料'}时目录中断不撤下 CU，稍后仍可重试',
      () async {
        await installPair();
        var calls = 0;
        var blocked = false;
        var retrying = false;
        setSupportPath((_) async {
          ++calls;
          if ((!retrying && calls == 2) ||
              blocked ||
              (retrying && !opening && calls == 6)) {
            throw PlatformException(code: 'TEMPORARY');
          }
          return support.path;
        });
        final assets = _InterruptedAssets();
        final controller = testReferences(assets);
        await controller.initialize();
        final partial = controller.knowledge!;
        expect(partial.packagePaths.keys, ['CU']);

        // After the root and two calls per package, assembling the combined
        // bundle is call six. The app assets are requested at the next stage.
        calls = 0;
        retrying = true;
        if (opening) assets.onLoad = () => blocked = true;
        await controller.initialize();
        if (opening) expect(blocked, isTrue);
        expect(controller.knowledge!.packagePaths.keys, ['CU']);
        expect(controller.knowledge, same(partial));
        assets.onLoad = null;
        blocked = false;
        await controller.initialize();
        expect(
          controller.knowledge!.packagePaths.keys,
          unorderedEquals(['TU', 'CU']),
        );
        final recovered = controller.knowledge;
        await controller.initialize();
        expect(controller.knowledge, same(recovered));
      },
    );
  }

  test('启动时支持目录暂不可读，离线检查时复用本地 TU 和 CU', () async {
    await installPair(rootBundle);
    var blocked = true;
    setSupportPath((_) async {
      if (blocked) throw PlatformException(code: 'TEMPORARILY_UNAVAILABLE');
      return support.path;
    });
    final controller = testReferences();
    await controller.initialize();
    final fallback = controller.knowledge!;
    expect(fallback.packagePaths, isEmpty);
    await controller.initialize();
    expect(controller.knowledge, same(fallback));

    blocked = false;
    final report = await failedCheck(controller);
    final loaded = controller.knowledge!;
    expect(loaded.packagePaths.keys, unorderedEquals(['TU', 'CU']));
    for (final (index, protocol, version) in [(0, 'TU', 9), (1, 'CU', 7)]) {
      expect(report[index].available, isTrue);
      expect(
        (await controller.cachedStationReference(protocol)).revision,
        version,
      );
    }
    final index = await GalleryKnowledgeIndex.loadPaths(loaded.packagePaths);
    expect(index.search('测试站')[GalleryKnowledgeKind.station], hasLength(1));
    await controller.initialize();
    expect(controller.knowledge, same(loaded));
  });

  for (final restoreAt in [2, 3, 4]) {
    test('汇总失败项时第 $restoreAt 次读取恢复两个站点库，提示与实际查询结果一致', () async {
      await installPair(rootBundle);
      var blocked = true;
      setSupportPath((_) async {
        if (blocked) throw PlatformException(code: 'TEMPORARILY_UNAVAILABLE');
        return support.path;
      });
      final controller = testReferences();
      final production = ReferenceUpdateCoordinator.production(controller);
      addTearDown(production.dispose);
      final calls = <String>[];
      var probes = 0;
      final updates = ReferenceUpdateCoordinator.withDetails(
        (stream) async {
          calls.add(stream.wireName);
          if (stream == ReferenceUpdateStream.tu ||
              stream == ReferenceUpdateStream.cu) {
            throw const VisualUpdateException(VisualUpdateFailure.gateway);
          }
          return (
            result: VisualUpdateResult.upToDate,
            revision: 1,
            releaseNotes: null,
          );
        },
        prepare: production.prepare,
        loadedStationRevision: production.loadedStationRevision,
        readCache: (stream) {
          if (++probes == restoreAt) blocked = false;
          return production.readCache!(stream);
        },
      );
      addTearDown(updates.dispose);
      final report = await updates.checkManually();
      expect(
        controller.knowledge!.packagePaths.keys,
        unorderedEquals(['TU', 'CU']),
      );
      expect(report.take(2).map((entry) => entry.available), [true, true]);
      expect(
        report.take(2).every((entry) => entry.message.contains('保留现有资料')),
        isTrue,
      );
      expect(calls, ['tu', 'cu', 'visuals', 'bus-tu']);
      expect(probes, lessThanOrEqualTo(4));
    });
  }

  void expectCuStation(GalleryKnowledgeIndex index) {
    final station = index.search('测试站')[GalleryKnowledgeKind.station]!.single;
    expect(station.city.system, 'CU');
    expect(station.station!.name, '测试站');
  }

  for (final view in CuView.values) {
    test('CU 精简站点视图不挡住 TU 与 CU 的知识库检索 $view', () async {
      final controller = testReferences();
      await installStations(
        controller,
        'TU',
        1,
        stationScenario(intercityExample).tu,
      );
      await installStations(controller, 'CU', 3, cu);
      await installStations(controller, 'CU', 4, cuFixture(view: view));
      final active = controller.knowledge!.packagePaths;
      expect(active.keys, unorderedEquals(['CU', 'TU']));
      final index = await GalleryKnowledgeIndex.loadPaths(active);
      expectCuStation(index);
      final tuStation = index
          .search('终点站')[GalleryKnowledgeKind.station]!
          .single;
      expect(tuStation.city.system, 'TU');
    });
  }

  test('TU 缺少可选别名表时仍可浏览和搜索已安装的 CU 站点', () async {
    final controller = testReferences();
    await controller.initialize();
    await installStations(controller, 'CU', 3, cu);
    await installStations(controller, 'TU', 1, tu);
    final active = controller.knowledge!.packagePaths;
    expect(active.keys, unorderedEquals(['CU', 'TU']));
    final index = await GalleryKnowledgeIndex.loadPaths(active);
    expectCuStation(index);
  });

  test(
    'hot activation and cold restore track TU and CU independently',
    () async {
      final first = testReferences();
      final initial = await first.activeVisualReference('TU');
      expectActive(initial, 0, null);
      final original = first.knowledge;
      final candidateFile = await File('${support.path}/fixture.sqlite')
          .writeAsBytes(tu);
      editFixtureSql(
        candidateFile,
        "UPDATE reference_package SET value = 'updated-test-fixture' "
        "WHERE key = 'content_version'",
      );
      final candidate = await candidateFile.readAsBytes();
      final updatedHash = fixtureHash(candidate);
      expect(updatedHash, isNot(fixtureHash(tu)));
      await installStations(first, 'TU', 7, candidate);
      expect(first.knowledge, isNot(same(original)));
      expect(first.knowledge!.packageHashes['TU'], updatedHash);
      expectActive(await first.activeVisualReference('CU'), 0, null);
      await installStations(first, 'CU', 3, cu);
      expect(await installed('TU.json').exists(), isTrue);
      expect(await installed('CU.json').exists(), isTrue);
      expect(await installed('TU.pending').exists(), isFalse);
      expect(await installed('CU.pending').exists(), isFalse);

      final restart = testReferences();
      expectActive(await restart.activeVisualReference('TU'), 7, updatedHash);
      expectActive(
        await restart.activeVisualReference('CU'),
        3,
        fixtureHash(cu),
      );
      expect(restart.knowledge!.loadIssues, isEmpty);
      expect(restart.knowledge!.packageHashes, first.knowledge!.packageHashes);
    },
  );

  test(
    'bad bytes and stale revisions cannot change the active record',
    () async {
      final controller = testReferences();
      await installStations(controller, 'TU', 4, tu);
      final active = controller.knowledge;
      final record = await installed('TU.json').readAsString();
      await rejectTu(controller, 4, tu);
      await rejectTu(controller, 3, tu);
      await rejectTu(controller, 5, cu);
      await rejectTu(controller, 5, tu, digest: fixtureHash(cu));
      await rejectTu(controller, 5, Uint8List.fromList([1, 2, 3]));
      expect(controller.knowledge, same(active));
      expect(await installed('TU.json').readAsString(), record);
    },
  );

  test('同版修复失败时按当前会话已载入的 TU 与 CU 提示，冷启动时重新判断', () async {
    const invalid = VisualUpdateException(VisualUpdateFailure.invalidDownload);
    final first = testReferences();
    await installStations(first, 'TU', 9, tu);
    await installStations(first, 'CU', 7, cu);
    await installedPayload(tu).delete();
    await installedPayload(cu).writeAsBytes([1, 2, 3]);
    final active = await failedCheck(first, invalid);
    for (final (index, protocol) in ['TU', 'CU'].indexed) {
      expect(first.knowledge!.packagePaths, contains(protocol));
      expect((await first.cachedStationReference(protocol)).available, isFalse);
      expect(active[index].available, isTrue);
      expect(active[index].message, '$protocol：校验未通过，保留现有资料');
    }

    final restart = testReferences();
    final unavailable = await failedCheck(restart, invalid);
    for (final (index, protocol) in ['TU', 'CU'].indexed) {
      expect(unavailable[index].available, isFalse);
      expect(unavailable[index].message, '$protocol：校验未通过，暂无可用资料');
    }
  });

  for (final missing in [true, false]) {
    test('本次运行内下载原件丢失或同长度损坏时可以同版本修复 missing=$missing', () async {
      final controller = testReferences();
      await installStations(controller, 'TU', 9, tu);
      final payload = installedPayload(tu);
      final record = await installed('TU.json').readAsString();
      expect((await controller.cachedStationReference('TU')).available, isTrue);
      await damageTu(payload, missing: missing, offset: tu.length - 1);
      expectCached(
        await controller.cachedStationReference('TU'),
        9,
        fixtureHash(tu),
        available: false,
      );
      expect(controller.knowledge!.packageHashes['TU'], fixtureHash(tu));
      await rejectTu(controller, 8, tu);
      await rejectTu(controller, 9, cu);
      expect(await installed('TU.json').readAsString(), record);
      await installStations(controller, 'TU', 9, tu);
      expect(fixtureHash(await payload.readAsBytes()), fixtureHash(tu));
      expect((await controller.cachedStationReference('TU')).available, isTrue);
      await rejectTu(controller, 9, tu);
    });
  }

  for (final missing in [true, false]) {
    test('TU 原件异常时 CU 可独立更新，优先保留已核验的 TU 资料 missing=$missing', () async {
      final first = testReferences();
      await installStations(first, 'TU', 9, tu);
      final record = await installed('TU.json').readAsString();
      final original = installedPayload(tu);
      final retained = first.knowledge!.packagePaths['TU']!;
      await damageTu(original, missing: missing, offset: 0);
      await installStations(first, 'CU', 3, cu);
      expect(first.knowledge!.loadIssues, isEmpty);
      expect(first.knowledge!.packagePaths['TU'], retained);
      expect(first.knowledge!.packageHashes['TU'], fixtureHash(tu));
      expect(first.knowledge!.packageHashes['CU'], fixtureHash(cu));
      expect(await installed('TU.json').readAsString(), record);
      expect((await first.cachedStationReference('TU')).available, isFalse);
      await installStations(first, 'TU', 9, tu);
      final restart = testReferences();
      expectActive(
        await restart.activeVisualReference('TU'),
        9,
        fixtureHash(tu),
      );
      expectActive(
        await restart.activeVisualReference('CU'),
        3,
        fixtureHash(cu),
      );
    });
  }

  test('corrupt active bytes retain the revision high-water mark', () async {
    final first = testReferences();
    await installStations(first, 'TU', 9, tu);
    await installedPayload(tu).writeAsBytes([1, 2, 3]);

    final restart = testReferences();
    expectActive(await restart.activeVisualReference('TU'), 9, null);
    expect(restart.knowledge!.loadIssues, isEmpty);
    expectCached(
      await restart.cachedStationReference('TU'),
      9,
      fixtureHash(tu),
      available: false,
    );
    await rejectTu(restart, 8, tu);
    await rejectTu(restart, 9, cu);
    await installStations(restart, 'TU', 9, tu);
    expectCached(
      await restart.cachedStationReference('TU'),
      9,
      fixtureHash(tu),
      available: true,
    );
    await rejectTu(restart, 9, tu);
    await installStations(restart, 'TU', 10, tu);
    expectActive(
      await restart.activeVisualReference('TU'),
      10,
      fixtureHash(tu),
    );
  });

  test('离线恢复按协议和摘要查找旧下载包，不依赖文件名字段', () async {
    final store = ReferenceUpdates(rootBundle);
    final staged = await store.stageProtected('TU', fixtureHash(tu), tu);
    final metadata = Map.of(staged.spec)..remove('file');
    await store.activateProtected('TU', metadata, 10);

    final restart = testReferences();
    await restart.initialize();
    expect(restart.knowledge!.packageHashes['TU'], fixtureHash(tu));
    expectCached(
      await restart.cachedStationReference('TU'),
      10,
      fixtureHash(tu),
      available: true,
    );
  });

  test('commit rechecks revision across separate storage instances', () async {
    final first = ReferenceUpdates(rootBundle);
    final second = ReferenceUpdates(rootBundle);
    final spec = (await first.stageProtected('TU', fixtureHash(tu), tu)).spec;
    final older = (await second.stageProtected('TU', fixtureHash(tu), tu)).spec;
    await first.activateProtected('TU', spec, 12);
    await expectLater(
      second.activateProtected('TU', older, 11),
      throwsFormatException,
    );
    expectActive(await second.protectedState('TU', fixtureHash(tu)), 12, null);
  });
}
