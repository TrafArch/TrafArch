import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/settings/application/settings_controller.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/shared/domain/archive_conflict_policy.dart';
import 'package:transit_card_analyzer/shared/domain/tft_balance_source.dart';

class _BlockingSettingsStore implements SettingsStore {
  final values = <String, String>{};
  final writes = <(String, String)>[];
  final firstWriteStarted = Completer<void>();
  final releaseFirstWrite = Completer<void>();

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    writes.add((key, value));
    if (writes.length == 1) {
      firstWriteStarted.complete();
      await releaseFirstWrite.future;
    }
    values[key] = value;
  }
}

class _DelayedPolicyRead extends MemorySettingsStore {
  _DelayedPolicyRead(String policy)
    : super({SettingsKeys.archiveConflictPolicy: policy});

  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String?> read(String key) async {
    final value = await super.read(key);
    if (key == SettingsKeys.archiveConflictPolicy) {
      entered.complete();
      await release.future;
    }
    return value;
  }
}

class _DelayedLogRead extends MemorySettingsStore {
  _DelayedLogRead()
    : super({
        SettingsKeys.autoSaveEnabled: 'true',
        SettingsKeys.archiveConflictPolicy: 'skip',
        SettingsKeys.hapticEnabled: 'false',
      });

  final logValue = Completer<String?>();

  @override
  Future<String?> read(String key) =>
      key == SettingsKeys.loggingEnabled ? logValue.future : super.read(key);
}

SettingsController _settings(SettingsStore store) {
  final controller = SettingsController(
    store,
    AppLogger(store: MemoryLogStore()),
  );
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  test('日志偏好阻塞时独立设置可恢复，迟到的日志偏好不覆盖最新选择', () async {
    final store = _DelayedLogRead();
    final logger = AppLogger(store: MemoryLogStore());
    addTearDown(logger.close);
    final controller = SettingsController(store, logger);
    addTearDown(controller.dispose);
    final init = controller.initialize();
    // Drain the independent memory reads without releasing the logging read.
    await Future<void>.delayed(Duration.zero);
    expect(controller.initialized, isFalse);
    expect(controller.autoSaveEnabled, isTrue);
    expect(controller.hapticEnabled, isFalse);
    expect(controller.archiveConflictPolicy, ArchiveConflictPolicy.skip);
    expect(logger.enabled, isFalse);
    await controller.setLoggingEnabled(true);
    await controller.setLoggingEnabled(false);
    store.logValue.complete('true');
    await init;
    expect(controller.initialized, isTrue);
    expect(controller.loggingEnabled, isFalse);
    expect(logger.enabled, isFalse);
  });

  test('自动保存沿用旧偏好并持久化，已移除的随时读取偏好不再生效', () async {
    for (final legacy in [null, 'true', 'false', 'invalid']) {
      final store = MemorySettingsStore({
        SettingsKeys.autoSaveEnabled: ?legacy,
        SettingsKeys.readAnytimeEnabled: 'true',
      });
      final logger = AppLogger(store: MemoryLogStore());
      final first = SettingsController(store, logger);
      await first.initialize();
      expect(first.readAnytimeEnabled, isFalse);
      expect(first.autoSaveEnabled, legacy == 'true');
      await first.setAutoSaveEnabled(legacy != 'true');
      first.dispose();
      final reloaded = SettingsController(store, logger);
      await reloaded.initialize();
      expect(reloaded.autoSaveEnabled, legacy != 'true');
      expect(reloaded.readAnytimeEnabled, isFalse);
      expect(store.values[SettingsKeys.readAnytimeEnabled], 'true');
      reloaded.dispose();
      await logger.close();
    }
  });

  group('SettingsController 已存在记录策略', () {
    test('默认覆盖，并持久化跳过与每次询问', () async {
      final store = MemorySettingsStore();
      final controller = _settings(store);
      await controller.initialize();
      expect(controller.archiveConflictPolicy, ArchiveConflictPolicy.overwrite);

      await controller.setArchiveConflictPolicy(ArchiveConflictPolicy.skip);
      expect(store.values[SettingsKeys.archiveConflictPolicy], 'skip');

      await controller.setArchiveConflictPolicy(ArchiveConflictPolicy.ask);
      expect(store.values[SettingsKeys.archiveConflictPolicy], 'ask');

      final reloaded = _settings(store);
      await reloaded.initialize();
      expect(reloaded.archiveConflictPolicy, ArchiveConflictPolicy.ask);
    });

    for (final selected in [
      ArchiveConflictPolicy.skip,
      ArchiveConflictPolicy.overwrite,
    ]) {
      test('初始化时选择的策略优先于先前的磁盘读取 ${selected.name}', () async {
        final store = _DelayedPolicyRead('ask');
        final controller = _settings(store);
        final init = controller.initialize();
        await store.entered.future;
        await controller.setArchiveConflictPolicy(selected);
        store.release.complete();
        await init;
        expect(controller.archiveConflictPolicy, selected);
        expect(store.values[SettingsKeys.archiveConflictPolicy], selected.name);
      });
    }

    test('策略读取迟到并失败时仍保留初始化期间的明确选择', () async {
      final store = _DelayedPolicyRead('skip');
      final controller = _settings(store);
      final init = controller.initialize();
      await store.entered.future;
      await controller.setArchiveConflictPolicy(
        ArchiveConflictPolicy.overwrite,
      );
      store.release.completeError(StateError('read failed'));
      await init;
      expect(controller.archiveConflictPolicy, ArchiveConflictPolicy.overwrite);
      expect(store.values[SettingsKeys.archiveConflictPolicy], 'overwrite');
    });

    test('未知持久化值回退覆盖', () async {
      final controller = _settings(
        MemorySettingsStore({
          SettingsKeys.archiveConflictPolicy: 'not-a-policy',
        }),
      );
      await controller.initialize();
      expect(controller.archiveConflictPolicy, ArchiveConflictPolicy.overwrite);
    });
  });

  group('天府通余额来源', () {
    const tu = TftCardKind.tunion;
    const single = TftCardKind.standalone;

    test('缺失、未知或当前卡种不支持的选项沿用各自默认值', () async {
      final store = MemorySettingsStore({
        SettingsKeys.tftTunionBalance: 'unknown',
        SettingsKeys.tftStandaloneBalance: 'tu',
      });
      final controller = _settings(store);
      expect(controller.tftBalanceSource(tu), TftBalanceSource.tu);
      expect(controller.tftBalanceSource(single), TftBalanceSource.local);
      await controller.initialize();
      expect(controller.tftBalanceSource(tu), TftBalanceSource.tu);
      expect(controller.tftBalanceSource(single), TftBalanceSource.local);
      await controller.setTftBalanceSource(single, TftBalanceSource.tu);
      expect(controller.tftBalanceSource(single), TftBalanceSource.local);
    });

    test('快速切换按卡种分别记住最后一次选择', () async {
      final store = _BlockingSettingsStore();
      final controller = _settings(store);
      await controller.initialize();
      final first = controller.setTftBalanceSource(
        tu,
        TftBalanceSource.busPass,
      );
      await store.firstWriteStarted.future;
      final second = controller.setTftBalanceSource(
        single,
        TftBalanceSource.busPass,
      );
      final last = controller.setTftBalanceSource(tu, TftBalanceSource.local);
      expect(controller.tftBalanceSource(tu), TftBalanceSource.local);
      expect(controller.tftBalanceSource(single), TftBalanceSource.busPass);
      store.releaseFirstWrite.complete();
      await Future.wait([first, second, last]);
      final restored = _settings(store);
      await restored.initialize();
      expect(restored.tftBalanceSource(tu), TftBalanceSource.local);
      expect(restored.tftBalanceSource(single), TftBalanceSource.busPass);
    });
  });

  group('SettingsController 上海交通卡可透支余额', () {
    test('旧设置沿用上海的值，八达通独立持久化', () async {
      final store = MemorySettingsStore({
        SettingsKeys.includeShanghaiOverdraft: 'true',
      });
      final controller = _settings(store);
      await controller.initialize();
      expect(controller.includeShanghaiOverdraft, isTrue);
      expect(controller.includeOctopusOverdraft, isFalse);
      await controller.setIncludeOctopusOverdraft(true);
      await controller.setIncludeShanghaiOverdraft(false);

      final reloaded = _settings(store);
      await reloaded.initialize();
      expect(reloaded.includeShanghaiOverdraft, isFalse);
      expect(reloaded.includeOctopusOverdraft, isTrue);
    });

    test('未保存过设置时默认关闭，初始化不会开启', () async {
      final controller = _settings(MemorySettingsStore());

      expect(controller.includeShanghaiOverdraft, isFalse);
      await controller.initialize();
      expect(controller.includeShanghaiOverdraft, isFalse);
    });

    test('开启后持久化，重新初始化仍包含可透支余额', () async {
      final store = MemorySettingsStore();
      final controller = _settings(store);
      await controller.initialize();

      await controller.setIncludeShanghaiOverdraft(true);
      expect(controller.includeShanghaiOverdraft, isTrue);
      expect(store.values[SettingsKeys.includeShanghaiOverdraft], 'true');

      final reloaded = _settings(store);
      await reloaded.initialize();
      expect(reloaded.includeShanghaiOverdraft, isTrue);
    });

    test('关闭后持久化，再次打开应用保持扣除可透支额度', () async {
      final store = MemorySettingsStore({
        SettingsKeys.includeShanghaiOverdraft: 'true',
      });
      final controller = _settings(store);
      await controller.initialize();
      expect(controller.includeShanghaiOverdraft, isTrue);

      await controller.setIncludeShanghaiOverdraft(false);
      expect(controller.includeShanghaiOverdraft, isFalse);
      expect(store.values[SettingsKeys.includeShanghaiOverdraft], 'false');

      final reloaded = _settings(store);
      await reloaded.initialize();
      expect(reloaded.includeShanghaiOverdraft, isFalse);
    });
  });

  test('关闭应用时完成已经接受的设置，迟到调用不修改用户最后选项', () async {
    final store = _BlockingSettingsStore();
    store.values[SettingsKeys.loggingEnabled] = 'true';
    final logger = AppLogger(store: MemoryLogStore());
    addTearDown(logger.close);
    final controller = SettingsController(store, logger);
    await controller.initialize();
    final first = controller.setAutoSaveEnabled(true);
    await store.firstWriteStarted.future;
    final disable = controller.setLoggingEnabled(false);
    final undo = controller.setAutoSaveEnabled(false);
    expect(logger.enabled, isFalse);
    controller.dispose();
    await controller.setLoggingEnabled(true);
    store.releaseFirstWrite.complete();
    await Future.wait([first, disable, undo]);
    final restored = SettingsController(store, logger);
    addTearDown(restored.dispose);
    await restored.initialize();
    expect(restored.loggingEnabled, isFalse);
    expect(restored.autoSaveEnabled, isFalse);
    expect(logger.enabled, isFalse);
  });

  test('快速反向立即更新并跳过队列中已过期的写入', () async {
    final store = _BlockingSettingsStore();
    final controller = _settings(store);
    await controller.initialize();

    final blockingWrite = controller.setAutoSaveEnabled(true);
    await store.firstWriteStarted.future;
    final notificationsBeforeToggle = () {
      var notifications = 0;
      void listener() => notifications++;
      controller.addListener(listener);
      return (
        read: () => notifications,
        dispose: () => controller.removeListener(listener),
      );
    }();
    final oldIntent = controller.setMonetEnabled(false);
    final latestIntent = controller.setMonetEnabled(true);

    expect(controller.monetEnabled, isTrue);
    expect(notificationsBeforeToggle.read(), 2);
    expect(store.writes, [(SettingsKeys.autoSaveEnabled, 'true')]);

    store.releaseFirstWrite.complete();
    await Future.wait([blockingWrite, oldIntent, latestIntent]);
    expect(store.values[SettingsKeys.monetEnabled], 'true');
    expect(
      store.writes.where((write) => write.$1 == SettingsKeys.monetEnabled),
      [(SettingsKeys.monetEnabled, 'true')],
    );
    expect(notificationsBeforeToggle.read(), 2);
    notificationsBeforeToggle.dispose();
  });

  group('SettingsController 莫奈取色', () {
    test('未保存过设置时默认开启', () async {
      final controller = _settings(MemorySettingsStore());

      expect(controller.monetEnabled, isTrue);
      await controller.initialize();
      expect(controller.monetEnabled, isTrue);
    });

    test('显式关闭后持久化，重新初始化仍保持关闭', () async {
      final store = MemorySettingsStore();
      final controller = _settings(store);
      await controller.initialize();

      await controller.setMonetEnabled(false);
      expect(controller.monetEnabled, isFalse);
      expect(store.values[SettingsKeys.monetEnabled], 'false');

      final reloaded = _settings(store);
      await reloaded.initialize();
      expect(reloaded.monetEnabled, isFalse);
    });
  });
}
