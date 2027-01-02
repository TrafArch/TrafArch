import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/legal_consent_gate.dart';
import 'package:transit_card_analyzer/features/settings/application/settings_controller.dart';
import 'package:transit_card_analyzer/features/settings/presentation/firebase_analytics_tile.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_fixture.dart';
import 'support/gallery_wallpaper.dart';

void main() {
  const channel = MethodChannel('transit_card_analyzer/analytics');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final changes = <bool>[];
  var available = true;
  var failQuery = false;
  var failEnabling = false;
  var failDisabling = false;
  final tile = find.widgetWithText(SwitchListTile, 'Firebase 分析');

  setUp(() {
    mockUnavailableGalleryWallpaper();
    changes.clear();
    available = true;
    failQuery = false;
    failEnabling = false;
    failDisabling = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'isAvailable') {
        if (failQuery) throw PlatformException(code: 'UNAVAILABLE');
        return available;
      }
      expect(call.method, 'setCollectionEnabled');
      final enabled = call.arguments as bool;
      if (enabled && failEnabling) throw PlatformException(code: 'UNAVAILABLE');
      if (!enabled && failDisabling) {
        throw PlatformException(code: 'UNAVAILABLE');
      }
      changes.add(enabled);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('预选开启不等于采集；拒绝、取消选择或保存失败都不会启用 SDK', (tester) async {
    final store = _WriteFailingStore();
    await tester.pumpWidget(
      LegalConsentGate(settingsStore: store, child: const SizedBox()),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    expect(changes, [false]);
    await tester.tapAndSettle(find.text('不同意并退出'));
    expect(changes, [false]);
    expect(store.values, isEmpty);
    await tester.tapAndSettle(find.text('同意并继续'));
    expect(changes, [false]);
    expect(find.text('未能保存同意记录，请重试。'), findsOneWidget);
    store.fail = false;
    await tester.tapAndSettle(tile);
    expect(store.values, isEmpty);
    await tester.tapAndSettle(find.text('同意并继续'));
    expect(changes, [false, false]);
  });

  testWidgets('旧同意记录不自动授权分析，设置页可切换且重启保留', (tester) async {
    final store = MemorySettingsStore({SettingsKeys.legalConsent: 'true'});
    final gallery = sampleGalleryController();
    addTearDown(gallery.dispose);
    gallery.navigate(GalleryPage.settings);
    Future<void> start() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        LegalConsentGate(
          settingsStore: store,
          child: GalleryApp(controller: gallery),
        ),
      );
      await tester.pumpAndSettle();
    }

    await start();
    expect(changes, [false]);
    final analyticsIcon = find.descendant(
      of: tile,
      matching: find.byIcon(Icons.analytics_outlined),
    );
    expect(analyticsIcon, findsNothing);
    Future<void> revealPreference(double distance) async {
      await tester.scrollGalleryTo(tile, distance);
      await tester.pumpAndSettle();
      expect(analyticsIcon, findsOneWidget);
    }

    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await tester.tapAndSettle(find.text('同意并继续'));
    expect(changes, [false, true]);
    await revealPreference(180);
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await tester.tapAndSettle(tile);
    expect(changes.last, isFalse);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    await start();
    expect(find.text(LegalConsentPrompt.title), findsNothing);
    expect(changes.last, isFalse);
    await revealPreference(160);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    failEnabling = true;
    await tester.tapAndSettle(tile);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    expect(find.text('未能更新 Firebase 分析，请重试。'), findsOneWidget);
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
    failEnabling = false;
    await tester.tapAndSettle(tile);
    expect(changes.last, isTrue);
    await start();
    expect(changes.last, isTrue);
    expect(find.text(LegalConsentPrompt.title), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  Widget withPreference(SettingsStore store) => LegalConsentGate(
    settingsStore: store,
    child: const MaterialApp(
      home: Scaffold(key: Key('home'), body: FirebaseAnalyticsTile()),
    ),
  );

  for (final enabled in [true, false]) {
    testWidgets('已同意时首页首帧不等分析查询或应用回执，保留本机选择 enabled=$enabled', (tester) async {
      final query = Completer<bool>();
      final applied = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'isAvailable') return query.future;
        changes.add(call.arguments as bool);
        await applied.future;
        return null;
      });
      final receipt = enabled ? 'v3:analytics-on' : 'v3:analytics-off';
      final store = MemorySettingsStore({SettingsKeys.legalConsent: receipt});
      tester.binding.resetFirstFrameSent();
      await tester.pumpWidget(withPreference(store));
      await tester.pump();
      expect(tester.binding.sendFramesToEngine, isTrue);
      final home = tester.element(find.byKey(const Key('home')));
      expect(tester.widget<SwitchListTile>(tile).value, enabled);
      expect(tester.widget<SwitchListTile>(tile).onChanged != null, enabled);
      expect(find.textContaining('此版本未启用'), findsNothing);
      expect(changes, isEmpty);
      query.complete(true);
      await tester.pump();
      expect(changes, [enabled]);
      expect(tester.element(find.byKey(const Key('home'))), same(home));
      expect(tester.widget<SwitchListTile>(tile).value, enabled);
      expect(tester.widget<SwitchListTile>(tile).onChanged != null, enabled);
      applied.complete();
      await tester.pumpAndSettle();
      expect(tester.element(find.byKey(const Key('home'))), same(home));
      expect(tester.widget<SwitchListTile>(tile).onChanged, isNotNull);
      expect(store.values[SettingsKeys.legalConsent], receipt);
    });
  }

  Completer<bool> delayQuery() {
    final query = Completer<bool>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'isAvailable') return query.future;
      changes.add(call.arguments as bool);
      return null;
    });
    return query;
  }

  MemorySettingsStore optedInStore() {
    final store = MemorySettingsStore({
      SettingsKeys.legalConsent: 'v3:analytics-on',
    });
    return store;
  }

  AnalyticsPreferenceScope preferenceOf(WidgetTester tester) {
    final preference = AnalyticsPreferenceScope.maybeOf(tester.element(tile))!;
    return preference;
  }

  for (final enable in [false, true]) {
    testWidgets('设置页写入本机后立即显示新授权，平台确认前保持禁用 enable=$enable', (tester) async {
      final store = _DelayedConsentStore()
        ..values[SettingsKeys.legalConsent] = enable
            ? 'v3:analytics-off'
            : 'v3:analytics-on';
      await tester.mountAndSettle(withPreference(store));
      final applied = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'setCollectionEnabled');
        expect(call.arguments, enable);
        await applied.future;
        return null;
      });

      await tester.tap(tile);
      await tester.pump();
      expect(tester.widget<SwitchListTile>(tile).value, !enable);
      final write = preferenceOf(tester).pendingWrite!()!;
      store.release.complete();
      await tester.pumpAndSettle();
      expect(
        store.values[SettingsKeys.legalConsent],
        enable ? 'v3:analytics-on' : 'v3:analytics-off',
      );
      final pending = tester.widget<SwitchListTile>(tile);
      expect(preferenceOf(tester).pendingWrite!(), same(write));
      expect(pending.onChanged, isNull);
      applied.complete();
      await tester.pumpAndSettle();
      expect(await write, isTrue);
      expect(tester.widget<SwitchListTile>(tile).onChanged, isNotNull);
      expect(pending.value, enable);
    });
  }

  testWidgets('开启分析失败并回写关闭后，等待停用回执时已显示关闭', (tester) async {
    final store = MemorySettingsStore({
      SettingsKeys.legalConsent: 'v3:analytics-off',
    });
    await tester.mountAndSettle(withPreference(store));
    final enabling = Completer<void>();
    final disabling = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.arguments == true) {
        await enabling.future;
        throw PlatformException(code: 'FAIL');
      }
      await disabling.future;
      return null;
    });

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    enabling.complete();
    await tester.pumpAndSettle();
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
    final pending = tester.widget<SwitchListTile>(tile);
    expect(pending.onChanged, isNull);
    disabling.complete();
    await tester.pumpAndSettle();
    expect(pending.value, isFalse);
    expect(tester.widget<SwitchListTile>(tile).onChanged, isNotNull);
    expect(find.textContaining('请重试'), findsOneWidget);
  });

  for (final hasSdk in [true, false]) {
    testWidgets('查询期间撤回先保存关闭选择，迟到查询不会启动采集 hasSdk=$hasSdk', (tester) async {
      final query = delayQuery();
      final store = optedInStore();
      await tester.pumpWidget(withPreference(store));
      await tester.pump();
      final preference = preferenceOf(tester);
      await tester.tap(tile);
      await tester.pump();
      final write = preference.pendingWrite!();
      expect(write, isNotNull);
      expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
      expect(changes, isEmpty);
      query.complete(hasSdk);
      await tester.pumpAndSettle();
      expect(await write, isTrue);
      expect(changes, hasSdk ? [false] : isEmpty);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(tester.widget<SwitchListTile>(tile).onChanged != null, hasSdk);
      expect(preference.pendingWrite!(), isNull);
    });
  }

  testWidgets('查询期间撤回写入失败，迟到查询不执行旧授权并保留重试', (tester) async {
    final query = delayQuery();
    final store = _RollbackFailingStore()
      ..values[SettingsKeys.legalConsent] = 'v3:analytics-on';
    await tester.pumpWidget(withPreference(store));
    await tester.pump();
    await tester.tap(tile);
    await tester.pump();
    query.complete(true);
    await tester.pumpAndSettle();
    expect(changes, isNot(contains(true)));
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-on');
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    expect(find.textContaining('请重试'), findsOneWidget);
    store.canDisable = true;
    await tester.tapAndSettle(tile);
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
    expect(changes.last, isFalse);
    expect(find.textContaining('请重试'), findsNothing);
  });

  for (final fail in [false, true]) {
    testWidgets('恢复开启和新撤回串行，回收与更新等待最终停用回执 fail=$fail', (tester) async {
      final enabling = Completer<void>();
      final disabling = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'isAvailable') return true;
        final enabled = call.arguments as bool;
        changes.add(enabled);
        if (enabled) {
          await enabling.future;
        } else {
          await disabling.future;
          if (fail) throw PlatformException(code: 'FAIL');
        }
        return null;
      });
      final store = optedInStore();
      await tester.pumpWidget(withPreference(store));
      await tester.pump();
      expect(changes, [true]);
      final preference = preferenceOf(tester);
      final logger = AppLogger(store: MemoryLogStore());
      final settings = SettingsController(store, logger)
        ..pendingConsentWrite = preference.pendingWrite
        ..consentFailureRevision = preference.failureRevision;
      addTearDown(settings.dispose);
      await tester.tap(tile);
      bool? finished;
      unawaited(settings.finishWrites().then((ok) => finished = ok));
      await tester.pump();
      expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
      expect(changes, [true]);
      expect(finished, isNull);
      enabling.complete();
      await tester.pump();
      expect(changes, [true, false]);
      expect(finished, isNull);
      disabling.complete();
      await tester.pumpAndSettle();
      expect(finished, !fail);
      expect(preference.failureRevision!(), fail ? 1 : 0);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(
        find.textContaining('未能确认 Firebase 分析已停止'),
        fail ? findsOneWidget : findsNothing,
      );
      expect(await settings.finishWrites(), isTrue);
      await logger.close();
    });
  }

  for (final enable in [true, false]) {
    testWidgets('已保存首次同意时应用分析选择异常，不再要求重复同意 enable=$enable', (tester) async {
      final store = MemorySettingsStore();
      await tester.mountAndSettle(withPreference(store));
      if (!enable) {
        await tester.tapAndSettle(tile);
      }
      failEnabling = enable;
      failDisabling = !enable;
      await tester.tapAndSettle(find.text('同意并继续'));
      expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
      expect(find.byKey(const Key('home')), findsOneWidget);
      expect(find.text('不同意并退出'), findsNothing);
      expect(find.text('未能保存同意记录，请重试。'), findsNothing);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(
        find.textContaining(enable ? '未能更新 Firebase 分析' : '未能确认'),
        findsOneWidget,
      );
      expect(changes, isNot(contains(true)));
      failEnabling = failDisabling = false;
      await tester.pumpWidget(const SizedBox());
      await tester.mountAndSettle(withPreference(store));
      expect(find.byKey(const Key('home')), findsOneWidget);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(changes, isNot(contains(true)));
    });
  }

  testWidgets('已同意后开启分析失败且回写关闭选择失败，展示真实偏好并允许撤回', (tester) async {
    final store = _RollbackFailingStore();
    failEnabling = true;
    await tester.mountAndSettle(withPreference(store));
    await tester.tapAndSettle(find.text('同意并继续'));
    expect(find.byKey(const Key('home')), findsOneWidget);
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-on');
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    expect(find.textContaining('未能保存关闭选择'), findsOneWidget);
    expect(changes.last, isFalse);
    store.canDisable = true;
    await tester.tapAndSettle(tile);
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    expect(find.textContaining('未能保存关闭选择'), findsNothing);
  });

  for (final queryError in [false, true]) {
    testWidgets('分析不可用时可撤回原有授权，恢复通道后仍为关闭 queryError=$queryError', (
      tester,
    ) async {
      available = false;
      failQuery = queryError;
      final store = _RollbackFailingStore();
      store.values[SettingsKeys.legalConsent] = 'v3:analytics-on';
      await tester.mountAndSettle(withPreference(store));
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      expect(tester.widget<SwitchListTile>(tile).onChanged, isNotNull);
      expect(find.textContaining('撤回'), findsOneWidget);
      await tester.tapAndSettle(tile);
      expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-on');
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      expect(find.textContaining('请重试'), findsOneWidget);
      store.canDisable = true;
      await tester.tapAndSettle(tile);
      expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(tester.widget<SwitchListTile>(tile).onChanged, isNull);
      expect(changes, isNot(contains(true)));
      await tester.pumpWidget(const SizedBox());
      available = true;
      failQuery = false;
      await tester.mountAndSettle(withPreference(store));
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(changes.last, isFalse);
      expect(changes, isNot(contains(true)));
    });
  }

  for (final recovered in [false, true]) {
    testWidgets('查询和停用都失败后撤回授权仍会确认停用状态，通道恢复=$recovered', (tester) async {
      final store = optedInStore();
      failQuery = true;
      failDisabling = true;
      await tester.mountAndSettle(withPreference(store));
      final preference = preferenceOf(tester);
      final before = preference.failureRevision!();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      failQuery = false;
      failDisabling = !recovered;
      await tester.tapAndSettle(tile);
      expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(changes, recovered ? [false] : isEmpty);
      expect(preference.failureRevision!(), recovered ? before : before + 1);
      expect(
        find.textContaining('未能确认 Firebase 分析已停止'),
        recovered ? findsNothing : findsOneWidget,
      );
    });
  }

  testWidgets('分析查询没有回执也按本机协议启动，迟到查询不能开启已撤回的分析', (tester) async {
    final query = delayQuery();
    final store = optedInStore();
    await tester.pumpWidget(withPreference(store));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home')), findsOneWidget);
    expect(changes, [false]);
    await tester.tapAndSettle(tile);
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
    query.complete(true);
    await tester.pumpAndSettle();
    expect(changes, [false]);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
  });

  testWidgets('撤回分析授权时重试停用没有回执，保留关闭选择并结束等待', (tester) async {
    final retry = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'isAvailable') throw PlatformException(code: 'FAIL');
      changes.add(call.arguments as bool);
      if (changes.length == 1) throw PlatformException(code: 'FAIL');
      await retry.future;
      return null;
    });
    final store = optedInStore();
    await tester.mountAndSettle(withPreference(store));
    final preference = preferenceOf(tester);
    final before = preference.failureRevision!();
    await tester.tap(tile);
    await tester.pump();
    expect(changes, [false, false]);
    final write = preference.pendingWrite!();
    expect(write, isNotNull);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(preference.pendingWrite!(), isNull);
    expect(await write, isFalse);
    expect(preference.failureRevision!(), before + 1);
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    expect(find.textContaining('未能确认 Firebase 分析已停止'), findsOneWidget);
    retry.complete();
    await tester.pumpAndSettle();
    expect(changes, [false, false]);
  });

  testWidgets('未配置 Firebase 的构建显示不可用，不尝试采集也不阻塞使用', (tester) async {
    available = false;
    final store = MemorySettingsStore();
    const home = Key('home');
    await tester.pumpWidget(
      LegalConsentGate(
        settingsStore: store,
        child: const SizedBox(key: home),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).onChanged, isNull);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    await tester.tapAndSettle(find.text('同意并继续'));
    expect(changes, isEmpty);
    expect(find.byKey(home), findsOneWidget);
  });
}

class _DelayedConsentStore extends MemorySettingsStore {
  final release = Completer<void>();

  @override
  Future<void> write(String key, String value) async {
    await release.future;
    await super.write(key, value);
  }
}

class _RollbackFailingStore extends MemorySettingsStore {
  bool canDisable = false;

  @override
  Future<void> write(String key, String value) async {
    if (!canDisable && value == 'v3:analytics-off') {
      throw StateError('rollback');
    }
    await super.write(key, value);
  }
}

class _WriteFailingStore extends MemorySettingsStore {
  bool fail = true;
  @override
  Future<void> write(String key, String value) async {
    if (fail) throw StateError('write failed');
    await super.write(key, value);
  }
}
