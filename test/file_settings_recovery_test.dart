import 'dart:convert';
import 'dart:io';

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
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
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
