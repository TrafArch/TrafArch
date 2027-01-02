import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:transit_card_analyzer/features/reference_data/application/reference_data_controller.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';
import 'package:transit_card_analyzer/features/reference_data/data/reference_updates.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tu_database.dart';

import 'support/online_reference_fixture.dart';
import 'support/reference_storage.dart';
import 'support/test_database.dart' show MissingTestAssets;
import 'support/tu_scenario.dart';

final class _DirectoryAccess extends IOOverrides {
  final created = Completer<void>();
  final resume = Completer<void>();
  bool synchronous = false;

  @override
  Directory createDirectory(String path) {
    final directory = super.createDirectory(path);
    return path.endsWith('/trafarch_reference_updates')
        ? _ObservedDirectory(directory, this)
        : directory;
  }
}

class _ObservedDirectory extends Fake implements Directory {
  _ObservedDirectory(this.directory, this.access);
  final Directory directory;
  final _DirectoryAccess access;

  @override
  String get path => directory.path;

  @override
  void createSync({bool recursive = false}) {
    access.synchronous = true;
    access.created.complete();
    directory.createSync(recursive: recursive);
  }

  @override
  Future<Directory> create({bool recursive = false}) async {
    access.created.complete();
    await access.resume.future;
    return directory.create(recursive: recursive);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory support;
  late StationFixtureBundle fixture;

  setUpAll(() => fixture = StationFixtureBundle());
  setUp(() async {
    support = await Directory.systemTemp.createTemp('reference-startup-');
    messenger.setMockMethodCallHandler(paths, (_) async => support.path);
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    await support.delete(recursive: true);
  });

  test('新装和仅有 CU 的重启不创建用户站点库，首次启用 TU 时照常打开', () async {
    final users = File('${support.path}/reference_user.sqlite');
    final first = ReferenceDataController(rootBundle);
    try {
      await first.initialize();
      expect(first.knowledge!.packagePaths, isEmpty);
      expect(await users.exists(), isFalse);
      await first.activateVisualReference(
        'CU',
        revision: 1,
        sha256: sha256.convert(fixture.cu).toString(),
        sqliteBytes: fixture.cu,
      );
      expect(first.cuCityNameOf('0009'), '测试城市');
      expect(await users.exists(), isFalse);
    } finally {
      first.dispose();
    }
    final restart = ReferenceDataController(rootBundle);
    try {
      await restart.initialize();
      expect(restart.cuCityNameOf('0009'), '测试城市');
      expect(await users.exists(), isFalse);
      await restart.activateVisualReference(
        'TU',
        revision: 1,
        sha256: sha256.convert(fixture.tu).toString(),
        sqliteBytes: fixture.tu,
      );
      expect(restart.knowledge!.tuStations, isNotNull);
      expect(restart.knowledge!.loadIssues, isEmpty);
      expect(await users.exists(), isTrue);
    } finally {
      restart.dispose();
    }
  });

  Future<void> withUserStoreLocked(Future<void> Function() check) async {
    final db = sqlite3.open('${support.path}/reference_user.sqlite');
    try {
      db.execute('BEGIN EXCLUSIVE');
      await check();
    } finally {
      db.close();
    }
  }

  Uint8List stationPackage(String name) => stationScenario((data) {
    data.add('1000', '1000010001', 'M0.i0.a', '1号线', name);
  }).tu;

  String? stationName(ReferenceDataController controller) => controller
      .knowledge!
      .tuLookup!
      .resolveRailKey(city: '1000', key: '1000010001')
      .stationName;

  Future<void> installCorrection(ReferenceDataController controller) async {
    await installStations(controller, 'TU', 1, stationPackage('原站名'));
    controller.knowledge!.tuStations!.upsertOverride(
      regionCode: '1000',
      sourceKey: '1000010001',
      sourceField: 'M0.i0.a',
      stationName: '修正站名',
      transportType: 'metro',
    );
    expect(stationName(controller), '修正站名');
  }

  for (final protocol in ['TU', 'CU']) {
    test('更新 $protocol 时无法重开用户站点库，保留原资料和纠错，解锁后可重试', () async {
      final controller = testReferences(MissingTestAssets());
      await installCorrection(controller);
      final previous = controller.knowledge;
      final bytes = protocol == 'TU' ? stationPackage('资料新站名') : fixture.cu;
      await withUserStoreLocked(() async {
        await expectLater(
          installStations(controller, protocol, 2, bytes),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              isNot(contains(support.path)),
            ),
          ),
        );
      });
      expect(controller.knowledge, same(previous));
      expect(stationName(controller), '修正站名');
      await installStations(controller, protocol, 2, bytes);
      expect(controller.loadedStationRevision(protocol), 2);
      expect(stationName(controller), '修正站名');
    });
  }

  test('冷启动无法打开用户站点库时可查基础站名，解锁后在当前会话恢复用户修正', () async {
    final first = ReferenceDataController(MissingTestAssets());
    try {
      await installCorrection(first);
    } finally {
      first.dispose();
    }
    final controller = testReferences(MissingTestAssets());
    await withUserStoreLocked(() async {
      await controller.initialize();
      final partial = controller.knowledge!;
      expect(partial.loadIssues, contains('user_data'));
      expect(stationName(controller), '原站名');
      await controller.initialize();
      expect(controller.knowledge, same(partial));
    });
    await controller.initialize();
    expect(stationName(controller), '修正站名');
    expect(controller.knowledge!.loadIssues, isNot(contains('user_data')));
  });

  test('首次启用 TU 时用户站点库暂不可用，保留基础资料并在解锁后重试', () async {
    final controller = testReferences(MissingTestAssets());
    await installStations(controller, 'CU', 1, fixture.cu);
    await withUserStoreLocked(() async {
      await installStations(controller, 'TU', 1, stationPackage('原站名'));
      expect(controller.knowledge!.loadIssues, contains('user_data'));
      expect(stationName(controller), '原站名');
      expect(controller.cuCityNameOf('0009'), '测试城市');
    });
    await controller.initialize();
    expect(controller.knowledge!.loadIssues, isNot(contains('user_data')));
    expect(stationName(controller), '原站名');
  });

  test('旧用户站点库迁移失败时新库仍可加载修正，正常更新不受阻', () async {
    final controller = testReferences(MissingTestAssets());
    await installCorrection(controller);
    final legacy = File(
      '${support.path}/trafarch_db/trafarch_database_tu.sqlite',
    );
    await legacy.parent.create(recursive: true);
    await legacy.writeAsString('invalid legacy fixture');
    await installStations(controller, 'CU', 1, fixture.cu);
    expect(controller.knowledge!.loadIssues, contains('user_data'));
    expect(controller.cuCityNameOf('0009'), '测试城市');
    expect(stationName(controller), '修正站名');
  });

  test('未提供 TU 时不访问用户目录，仍返回原有的未安装状态', () async {
    var lookups = 0;
    messenger.setMockMethodCallHandler(paths, (_) async {
      lookups++;
      throw PlatformException(code: 'TEMPORARY');
    });
    final cu = StationPackageBundle(rootBundle, {
      'CU': fixture.packages['CU']!,
    });
    final restored = RestoredStationBundle(rootBundle)..includePeers(cu);
    for (final bundle in [rootBundle, cu, restored]) {
      await expectLater(
        TuDatabase.open(bundle: bundle),
        throwsA(isA<ReferencePackageMissing>()),
      );
    }
    expect(lookups, 0);
  });

  test('冷启动移交和更新保留的 TU 都能打开用户站点库，连接互相独立', () async {
    final package = await ReferencePackage.open('TU', bundle: fixture);
    final cold = RestoredStationBundle(rootBundle)..retain(package);
    final update = RestoredStationBundle(rootBundle)..includePeers(fixture);
    try {
      final db = await TuDatabase.open(bundle: cold);
      try {
        expect(db.package, same(package));
        expect(db.users, isNotNull);
        final peer = await TuDatabase.open(bundle: update);
        try {
          expect(peer.users, isNotNull);
          expect(peer.package, isNot(same(package)));
          expect(peer.package.hash, package.hash);
        } finally {
          peer.close();
        }
        expect(db.package.document('cities'), isA<Map>());
      } finally {
        db.close();
      }
    } finally {
      update.closeUnclaimed();
      cold.closeUnclaimed();
    }
  });

  test('恢复异步等待更新目录创建完毕再读取激活记录', () async {
    final directory = _DirectoryAccess();
    var finished = false;
    final loading = IOOverrides.runWithIOOverrides(
      ReferenceUpdates(rootBundle).restore,
      directory,
    ).whenComplete(() => finished = true);
    try {
      await Future.any<void>([directory.created.future, loading.then((_) {})]);
      expect(directory.synchronous, isFalse);
      expect(finished, isFalse);
    } finally {
      directory.resume.complete();
      final state = await loading;
      expect(state.complete, isTrue);
      expect(state.retryStorage, isFalse);
    }
  });
}
