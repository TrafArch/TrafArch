import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:transit_card_analyzer/features/settings/application/settings_controller.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/shared/domain/archive_conflict_policy.dart';

class _Documents extends PathProviderPlatform {
  _Documents(this.path);
  final String path;
  int lookups = 0;
  @override
  Future<String?> getApplicationDocumentsPath() async {
    lookups++;
    return path;
  }
}

// Keep real filesystem reads, but count them and optionally pause delivery
// after the first read has captured the bytes on disk.
class _ObservedFile extends Fake implements File {
  _ObservedFile(this.file);
  final File file;
  int reads = 0;
  final captured = Completer<void>();
  Completer<void>? release;

  Future<T> observe<T>(Future<T> Function() action) => IOOverrides.runZoned(
    action,
    createFile: (path) {
      expect(path, file.path);
      return this;
    },
  );

  @override
  String get path => file.path;

  @override
  Future<bool> exists() => file.exists();

  @override
  Future<Uint8List> readAsBytes() async {
    reads++;
    final bytes = await file.readAsBytes();
    if (!captured.isCompleted) {
      captured.complete();
      await release?.future;
    }
    return bytes;
  }
}

// Leave an unrelated entry in the staging directory so deleting it fails.
// Optionally obstruct the actual write too, before its atomic rename.
final class _BusySettingsDirectory extends IOOverrides {
  _BusySettingsDirectory(this.root);

  final Directory root;
  var blockWrite = false;
  var blocked = 0;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    final staging = file.parent.path;
    if (staging.startsWith('${root.path}${Platform.pathSeparator}settings-') &&
        path.endsWith(FileSettingsStore.fileName)) {
      Directory(blockWrite ? path : '$staging/busy').createSync();
      blocked++;
    }
    return file;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('启动设置读取', () {
    late _Documents documents;
    late _ObservedFile observed;
    late FileSettingsStore store;

    setUp(() async {
      final dir = await Directory.systemTemp.createTemp('trafarch-settings-');
      final previous = PathProviderPlatform.instance;
      addTearDown(() async {
        PathProviderPlatform.instance = previous;
        await dir.delete(recursive: true);
      });
      documents = _Documents(dir.path);
      PathProviderPlatform.instance = documents;
      observed = _ObservedFile(
        File(
          '${dir.path}${Platform.pathSeparator}${FileSettingsStore.fileName}',
        ),
      );
      store = FileSettingsStore();
    });

    test('协议到主界面共用同一份文件，损坏策略仍询问，交接结束后重新读取', () async {
      await observed.file.writeAsBytes([
        ...utf8.encode(
          'accepted_eula_and_privacy=v3:analytics-off\ntheme_mode=dark\n'
          'gallery_monet_palette=seed\ngallery_sidebar_glance=order\n'
          'gallery_predictive_back_enabled=false\narchive_conflict_policy=',
        ),
        0xff,
      ]);
      final logger = AppLogger(store: MemoryLogStore());
      addTearDown(logger.close);
      final settings = SettingsController(store, logger);
      addTearDown(settings.dispose);
      await observed.observe(() async {
        expect(await store.readStartupConsent(), 'v3:analytics-off');
        await Future<void>.delayed(Duration.zero);
        final reads = Future.wait<void>([
          expectLater(
            store.read(SettingsKeys.gallerySidebarGlance),
            completion('order'),
          ),
          expectLater(
            store.read(SettingsKeys.galleryPredictiveBackEnabled),
            completion('false'),
          ),
          settings.initialize(),
          settings.initializeAppearance(),
          expectLater(
            store.read(SettingsKeys.galleryMonetPalette),
            completion('seed'),
          ),
        ]);
        store.finishStartupRead();
        await reads;
        expect((documents.lookups, observed.reads), (1, 1));
        expect(settings.themeMode.name, 'dark');
        expect(settings.configuredArchiveConflictPolicy, isNull);
        expect(settings.archiveConflictPolicy, ArchiveConflictPolicy.ask);
        await observed.file.writeAsString('theme_mode=light\n');
        expect(await store.read(SettingsKeys.themeMode), 'light');
        expect((documents.lookups, observed.reads), (2, 2));
      });
    });

    test('另一实例在协议读取过程中撤回分析，启动核对新回执及最新偏好', () async {
      await observed.file.writeAsString(
        'accepted_eula_and_privacy=v3:analytics-on\ntheme_mode=dark\n',
      );
      final release = observed.release = Completer<void>();
      final receipt = observed.observe(store.readStartupConsent);
      await observed.captured.future;
      await FileSettingsStore().write(
        SettingsKeys.legalConsent,
        'v3:analytics-off',
      );
      release.complete();
      expect(await receipt, 'v3:analytics-off');
      expect(observed.reads, 2);
      final write = FileSettingsStore().write(SettingsKeys.themeMode, 'light');
      final beforeFinish = store.read(SettingsKeys.themeMode);
      await write;
      expect(await beforeFinish, 'light');
      store.finishStartupRead();
    });

    test('提前结束启动，迟到的读取不留下旧偏好或可用回执', () async {
      await observed.file.writeAsString(
        'accepted_eula_and_privacy=v3:analytics-on\ntheme_mode=dark\n',
      );
      final release = observed.release = Completer<void>();
      final first = observed.observe(store.readStartupConsent);
      await observed.captured.future;
      store.finishStartupRead();
      await observed.file.writeAsString('theme_mode=light\n');
      release.complete();
      expect(await first, isNull);
      expect(await store.read(SettingsKeys.themeMode), 'light');
    });

    test('损坏的协议不会保留本轮启动快照，下一次可以读到修复结果', () async {
      await observed.file.writeAsBytes([
        ...utf8.encode('theme_mode=dark\naccepted_eula_and_privacy='),
        0xff,
      ]);
      await expectLater(
        store.readStartupConsent(),
        throwsA(isA<FileSystemException>()),
      );
      await observed.file.writeAsString('theme_mode=light\n');
      expect(await store.read(SettingsKeys.themeMode), 'light');
    });

    test('控制器与界面偏好共用一次路径查询和磁盘读取，完成后重新读取', () async {
      await observed.file.writeAsString(
        'theme_mode=dark\nlogging_enabled=true\narchive_conflict_policy=skip\n'
        'gallery_predictive_back_enabled=false\ngallery_sidebar_glance=order\n',
      );
      final logger = AppLogger(store: MemoryLogStore());
      addTearDown(logger.close);
      final settings = SettingsController(store, logger);
      addTearDown(settings.dispose);

      await observed.observe(
        () => Future.wait<void>([
          expectLater(
            store.read(SettingsKeys.galleryPredictiveBackEnabled),
            completion('false'),
          ),
          expectLater(
            store.read(SettingsKeys.gallerySidebarGlance),
            completion('order'),
          ),
          settings.initialize(),
          settings.initializeAppearance(),
        ]),
      );
      expect(settings.themeMode.name, 'dark');
      expect(logger.enabled, isTrue);
      expect(settings.archiveConflictPolicy, ArchiveConflictPolicy.skip);
      expect((documents.lookups, observed.reads), (1, 1));

      await observed.file.writeAsString('theme_mode=light\n');
      expect(await store.read(SettingsKeys.themeMode), 'light');
    });

    test('同批读取时损坏的同意记录与旧卡策略不影响有效项，读取失败后可重试', () async {
      await observed.file.writeAsBytes([
        ...utf8.encode('theme_mode=dark\narchive_conflict_policy='),
        0xff,
        ...utf8.encode('\naccepted_eula_and_privacy='),
        0xff,
      ]);
      await observed.observe(
        () => Future.wait<void>([
          for (final key in [
            SettingsKeys.legalConsent,
            SettingsKeys.archiveConflictPolicy,
          ])
            expectLater(store.read(key), throwsA(isA<FileSystemException>())),
          expectLater(store.read(SettingsKeys.themeMode), completion('dark')),
        ]),
      );
      expect(observed.reads, 1);

      await observed.file.writeAsBytes([0xff]);
      await observed.observe(
        () => Future.wait<void>([
          for (final key in [SettingsKeys.themeMode, SettingsKeys.legalConsent])
            expectLater(store.read(key), throwsA(isA<FileSystemException>())),
        ]),
      );
      expect(observed.reads, 2);
      await observed.file.writeAsString(
        'accepted_eula_and_privacy=v3:analytics-off\n',
      );
      expect(await store.read(SettingsKeys.legalConsent), 'v3:analytics-off');
    });

    test('跨实例排队写入后的读取不会复用写入前尚未返回的内容', () async {
      await observed.file.writeAsString('theme_mode=dark\n');
      final release = observed.release = Completer<void>();
      final first = observed.observe(() => store.read(SettingsKeys.themeMode));
      await observed.captured.future;
      final write = FileSettingsStore().write(SettingsKeys.themeMode, 'light');
      final next = store.read(SettingsKeys.themeMode);
      await write;
      release.complete();
      expect(await first, 'dark');
      expect(await next, 'light');
    });
  });

  test('关闭分析后临时目录清理受阻仍报告成功，写入失败则保留旧偏好', () async {
    final dir = await Directory.systemTemp.createTemp('trafarch-settings-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(dir.path);
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await dir.delete(recursive: true);
    });
    final store = FileSettingsStore();
    const key = SettingsKeys.legalConsent;
    await store.write(key, 'v3:analytics-on');
    final busy = _BusySettingsDirectory(dir);
    await IOOverrides.runWithIOOverrides(
      () => store.write(key, 'v3:analytics-off'),
      busy,
    );
    expect(busy.blocked, 1);
    expect(await FileSettingsStore().read(key), 'v3:analytics-off');
    busy.blockWrite = true;
    await expectLater(
      IOOverrides.runWithIOOverrides(
        () => store.write(key, 'v3:analytics-on'),
        busy,
      ),
      throwsA(
        isA<FileSystemException>().having(
          (e) => e.path,
          'failed file',
          endsWith(FileSettingsStore.fileName),
        ),
      ),
    );
    expect(busy.blocked, 2);
    expect(await FileSettingsStore().read(key), 'v3:analytics-off');
    await store.write(SettingsKeys.themeMode, 'dark');
    expect(await FileSettingsStore().read(SettingsKeys.themeMode), 'dark');
  });

  test('旧卡策略所在行无法解码时先询问，保留其他偏好，明确选择后恢复', () async {
    final dir = await Directory.systemTemp.createTemp('trafarch-settings-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(dir.path);
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/${FileSettingsStore.fileName}');
    const key = SettingsKeys.archiveConflictPolicy;
    final original = [
      ...utf8.encode('theme_mode=dark\n$key=sk'),
      0xe4,
      0xb8,
      10,
      ...utf8.encode('haptic_enabled=false\n'),
    ];
    await file.writeAsBytes(original);
    final logger = AppLogger(store: MemoryLogStore());
    addTearDown(logger.close);
    final controller = SettingsController(FileSettingsStore(), logger);
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.archiveConflictPolicy, ArchiveConflictPolicy.ask);
    expect(controller.configuredArchiveConflictPolicy, isNull);
    expect(controller.hapticEnabled, isFalse);
    expect(await file.readAsBytes(), original);
    await controller.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
    final restarted = FileSettingsStore();
    expect(await restarted.read(key), 'skip');
    expect(await restarted.read(SettingsKeys.themeMode), 'dark');
    expect(await restarted.read(SettingsKeys.hapticEnabled), 'false');

    // Only the policy line is unreadable. A new explicit choice can still
    // repair a file that never contained any other settings.
    await file.writeAsBytes([...utf8.encode('$key='), 0xff]);
    await restarted.write(key, 'ask');
    expect(await FileSettingsStore().read(key), 'ask');

    // A damaged, unrelated setting is not evidence of a previous policy.
    await file.writeAsBytes([...utf8.encode('theme_mode=dark\nother='), 0xff]);
    expect(await restarted.read(key), isNull);
  });

  test('旧卡策略分隔符损坏时不默认覆盖，其他设置写入后仍可重新选择', () async {
    final dir = await Directory.systemTemp.createTemp('trafarch-settings-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(dir.path);
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/${FileSettingsStore.fileName}');
    const key = SettingsKeys.archiveConflictPolicy;
    final damaged = [...utf8.encode(key), 0xff, ...utf8.encode('skip\n')];
    await file.writeAsBytes([...damaged, ...utf8.encode('theme_mode=dark\n')]);
    final store = FileSettingsStore();
    final logger = AppLogger(store: MemoryLogStore());
    addTearDown(logger.close);
    final controller = SettingsController(store, logger);
    addTearDown(controller.dispose);
    await controller.initialize();
    expect(controller.archiveConflictPolicy, ArchiveConflictPolicy.ask);
    expect(controller.configuredArchiveConflictPolicy, isNull);
    await controller.setHapticEnabled(false);
    await expectLater(store.read(key), throwsA(isA<FileSystemException>()));
    await controller.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
    expect(await store.read(key), 'skip');
    expect(await store.read(SettingsKeys.hapticEnabled), 'false');
    expect(await store.read(SettingsKeys.themeMode), 'dark');
    expect((await file.readAsBytes()).take(damaged.length), damaged);

    await file.writeAsBytes(damaged);
    await store.write(key, 'ask');
    expect(await store.read(key), 'ask');
    await file.writeAsBytes([
      ...utf8.encode('theme_mode=dark\n${key}_other='),
      0xff,
    ]);
    expect(await store.read(key), isNull);
  });

  test('损坏的设置行不阻断同意记录读取、重写及后续启动', () async {
    final dir = await Directory.systemTemp.createTemp('trafarch-settings-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(dir.path);
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/${FileSettingsStore.fileName}');
    await file.writeAsBytes([
      ...utf8.encode('theme_mode=dark\n'),
      ...utf8.encode('accepted_eula_and_privacy='),
      0xe4,
      0xb8,
      10,
      ...utf8.encode('haptic_enabled=false\n'),
    ]);
    final store = FileSettingsStore();
    await expectLater(store.read(SettingsKeys.legalConsent), throwsA(isA<FileSystemException>()));
    await store.write(SettingsKeys.legalConsent, 'v2:analytics-off');
    final restarted = FileSettingsStore();
    expect(await restarted.read(SettingsKeys.legalConsent), 'v2:analytics-off');
    expect(await restarted.read(SettingsKeys.themeMode), 'dark');
    expect(await restarted.read(SettingsKeys.hapticEnabled), 'false');
    // Even a wholly unreadable legacy file can acquire a fresh consent receipt.
    await file.writeAsBytes([0xff, 0xfe]);
    await expectLater(
      store.read(SettingsKeys.legalConsent),
      throwsA(isA<FileSystemException>()),
    );
    await store.write(SettingsKeys.legalConsent, 'v2:analytics-off');
    expect(await restarted.read(SettingsKeys.legalConsent), 'v2:analytics-off');
    expect((await file.readAsBytes()).take(2), [0xff, 0xfe]);
  });
}
