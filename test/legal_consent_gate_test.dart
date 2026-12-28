import 'dart:async';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/legal_consent_gate.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/shared/app_support.dart';

import 'support/gallery_wallpaper.dart';

void main() {
  const browser = MethodChannel('transit_card_analyzer/browser');
  const home = Key('protected-app');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const analytics = MethodChannel('transit_card_analyzer/analytics');
  setUp(() {
    mockUnavailableGalleryWallpaper();
    messenger.setMockMethodCallHandler(
      analytics,
      (call) async => call.method == 'isAvailable' ? true : null,
    );
  });

  Widget gate(SettingsStore store) => LegalConsentGate(
    settingsStore: store,
    child: const SizedBox(key: home),
  );

  tearDown(() {
    messenger.setMockMethodCallHandler(analytics, null);
    messenger.setMockMethodCallHandler(browser, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('分析服务慢时可先阅读协议或拒绝，选项就绪前不能确认', (tester) async {
    final query = Completer<bool>();
    final stopped = Completer<void>();
    final changes = <bool>[];
    var exits = 0;
    var opened = 0;
    messenger.setMockMethodCallHandler(analytics, (call) async {
      if (call.method == 'isAvailable') return query.future;
      changes.add(call.arguments as bool);
      await stopped.future;
      return null;
    });
    messenger.setMockMethodCallHandler(browser, (call) async {
      opened++;
      return 'default_browser';
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits++;
      return null;
    });
    final store = MemorySettingsStore();
    await tester.pumpWidget(gate(store));
    await tester.pumpAndSettle();
    final accept = find.widgetWithText(FilledButton, '同意并继续');
    final title = find.text(LegalConsentPrompt.title);
    final element = tester.element(title);
    expect(find.text('正在确认 Firebase 分析状态。'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(tester.widget<FilledButton>(accept).onPressed, isNull);
    await tester.tap(find.text('隐私政策'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    await tester.tap(find.text('不同意并退出'));
    await tester.pump();
    expect(exits, 1);
    expect(changes, isEmpty);
    query.complete(true);
    await tester.pump();
    expect(changes, [false]);
    expect(tester.widget<FilledButton>(accept).onPressed, isNull);
    expect(find.byKey(home), findsNothing);
    stopped.complete();
    await tester.pumpAndSettle();
    expect(tester.element(title), same(element));
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
    expect(tester.widget<FilledButton>(accept).onPressed, isNotNull);
    expect(changes, [false]);
    expect(store.values, isEmpty);
    expect(find.byKey(home), findsNothing);
  });

  testWidgets('首次确认并行准备莫奈和分析状态，未同意仍不进入主界面或开启分析', (tester) async {
    final query = Completer<bool>();
    final colors = Completer<Object?>();
    final changes = <bool>[];
    var queryRequested = false;
    var colorsRequested = false;
    messenger.setMockMethodCallHandler(DynamicColorPlugin.channel, (_) async {
      colorsRequested = true;
      return colors.future;
    });
    messenger.setMockMethodCallHandler(analytics, (call) async {
      if (call.method == 'isAvailable') {
        queryRequested = true;
        return query.future;
      }
      changes.add(call.arguments as bool);
      return null;
    });
    final store = MemorySettingsStore({
      SettingsKeys.legalConsent: 'v2:analytics-off',
    });
    await tester.pumpWidget(gate(store));
    await tester.pump();
    expect(queryRequested, isTrue);
    expect(colorsRequested, isTrue);
    expect(changes, isEmpty);
    expect(find.byKey(home), findsNothing);
    colors.complete(null);
    query.complete(true);
    await tester.pumpAndSettle();
    expect(find.text(LegalConsentPrompt.title), findsOneWidget);
    expect(find.byKey(home), findsNothing);
    expect(changes, [false]);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    expect(store.values[SettingsKeys.legalConsent], 'v2:analytics-off');
  });

  testWidgets('首次使用可以阅读两份全文；关闭网页、点按遮罩、返回和拒绝都不视为同意', (tester) async {
    final store = MemorySettingsStore();
    final opened = <String>[];
    final copied = <String>[];
    var exits = 0;
    messenger.setMockMethodCallHandler(browser, (call) async {
      expect(call.method, 'openCustomTab');
      opened.add((call.arguments as Map)['url'] as String);
      return opened.length == 1 ? 'default_browser' : null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits++;
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    await tester.pumpWidget(gate(store));
    await tester.pumpAndSettle();
    expect(find.text(LegalConsentPrompt.title), findsOneWidget);
    await tester.tap(find.text(AppSupport.eulaLabel));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐私政策'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(opened, [
      'https://www.trafarch.top/eula.html',
      'https://www.trafarch.top/privacy.html',
    ]);
    expect(copied, [AppSupport.privacy]);
    expect(find.text('链接已复制到剪贴板，请前往浏览器打开'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final exitsBeforeDecline = exits;
    await tester.tap(find.text('不同意并退出'));
    await tester.pumpAndSettle();
    expect(exits, exitsBeforeDecline + 1);
    expect(find.byKey(home), findsNothing);
    expect(store.values, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(gate(store));
    await tester.pumpAndSettle();
    expect(find.text(LegalConsentPrompt.title), findsOneWidget);
  });

  testWidgets('同意记录写入成功才启动，重新启动后不再询问', (tester) async {
    final store = _DelayedStore();
    await tester.pumpWidget(gate(store));
    expect(find.byKey(home), findsNothing);
    await tester.pumpAndSettle();
    await tester.tap(find.text('同意并继续'));
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(find.byKey(home), findsNothing);
    store.allowWrite.complete();
    await tester.pumpAndSettle();
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-on');
    expect(find.byKey(home), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(gate(store));
    await tester.pumpAndSettle();
    expect(find.byKey(home), findsOneWidget);
    expect(find.text(LegalConsentPrompt.title), findsNothing);
  });

  for (final (oldReceipt, analyticsAvailable, choice) in [
    ('true', false, false),
    ('v2:analytics-off', true, false),
    ('v2:analytics-on', true, true),
  ]) {
    testWidgets('旧协议 $oldReceipt 必须重新同意', (tester) async {
      final collection = <bool>[];
      messenger.setMockMethodCallHandler(analytics, (call) async {
        if (call.method == 'isAvailable') return analyticsAvailable;
        collection.add(call.arguments as bool);
        return null;
      });
      final store = MemorySettingsStore({
        SettingsKeys.legalConsent: oldReceipt,
        SettingsKeys.monetEnabled: 'false',
      });
      await tester.pumpWidget(gate(store));
      await tester.pumpAndSettle();
      expect(find.byKey(home), findsNothing);
      expect(find.text(LegalConsentPrompt.title), findsOneWidget);
      expect(collection.contains(true), isFalse);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        choice,
      );
      expect(store.values[SettingsKeys.legalConsent], oldReceipt);
      await tester.tap(find.text('同意并继续'));
      await tester.pumpAndSettle();
      expect(
        store.values[SettingsKeys.legalConsent],
        'v3:analytics-${choice ? 'on' : 'off'}',
      );
      expect(store.values[SettingsKeys.monetEnabled], 'false');
      expect(find.byKey(home), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(gate(store));
      await tester.pumpAndSettle();
      expect(find.byKey(home), findsOneWidget);
    });
  }

  for (final failure in ['isAvailable', 'disable', 'enable']) {
    testWidgets('分析通道 $failure 出错不撤销已保存的协议选择', (tester) async {
      final changes = <bool>[];
      messenger.setMockMethodCallHandler(analytics, (call) async {
        if (call.method == 'isAvailable') {
          if (failure == 'isAvailable') {
            throw PlatformException(code: 'ANALYTICS_UNAVAILABLE');
          }
          return true;
        }
        final enabled = call.arguments as bool;
        changes.add(enabled);
        if (failure == (enabled ? 'enable' : 'disable')) {
          throw PlatformException(code: 'ANALYTICS_UNAVAILABLE');
        }
        return null;
      });
      final receipt = failure == 'enable'
          ? 'v3:analytics-on'
          : 'v3:analytics-off';
      final store = MemorySettingsStore({SettingsKeys.legalConsent: receipt});
      await tester.pumpWidget(gate(store));
      await tester.pumpAndSettle();
      expect(find.byKey(home), findsOneWidget);
      expect(find.text(LegalConsentPrompt.title), findsNothing);
      expect(store.values[SettingsKeys.legalConsent], receipt);
      if (failure != 'enable') expect(changes, isNot(contains(true)));
      expect(changes.last, isFalse);
    });
  }

  testWidgets('启动时无法关闭可选分析仍需本人确认，确认后可正常进入', (tester) async {
    final changes = <bool>[];
    messenger.setMockMethodCallHandler(analytics, (call) async {
      if (call.method == 'isAvailable') return true;
      changes.add(call.arguments as bool);
      throw PlatformException(code: 'ANALYTICS_UNAVAILABLE');
    });
    final store = MemorySettingsStore({
      SettingsKeys.legalConsent: 'v2:analytics-off',
    });
    await tester.pumpWidget(gate(store));
    await tester.pumpAndSettle();
    expect(find.byKey(home), findsNothing);
    expect(find.text('无法读取同意记录，请重新确认。'), findsNothing);
    final tile = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
    expect(tile.value, isFalse);
    expect(tile.onChanged, isNull);
    expect(store.values[SettingsKeys.legalConsent], 'v2:analytics-off');
    await tester.tap(find.text('同意并继续'));
    await tester.pumpAndSettle();
    expect(find.byKey(home), findsOneWidget);
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
    expect(changes, isNot(contains(true)));
  });

  testWidgets('无法读取或保存时不会放行，保存失败后可以重试', (tester) async {
    final store = _FailingStore()
      ..values[SettingsKeys.legalConsent] = 'v2:analytics-off';
    await tester.pumpWidget(gate(store));
    await tester.pumpAndSettle();
    expect(find.text('无法读取同意记录，请重新确认。'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    await tester.tap(find.text('同意并继续'));
    await tester.pumpAndSettle();
    expect(find.text('未能保存同意记录，请重试。'), findsOneWidget);
    expect(find.byKey(home), findsNothing);
    store.failWrites = false;
    await tester.tap(find.text('同意并继续'));
    await tester.pumpAndSettle();
    expect(find.byKey(home), findsOneWidget);
    expect(store.values[SettingsKeys.legalConsent], 'v3:analytics-off');
  });
}

class _DelayedStore extends MemorySettingsStore {
  final allowWrite = Completer<void>();

  @override
  Future<void> write(String key, String value) async {
    await allowWrite.future;
    await super.write(key, value);
  }
}

class _FailingStore extends MemorySettingsStore {
  bool failWrites = true;

  @override
  Future<String?> read(String key) async => throw StateError('read failed');

  @override
  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('write failed');
    await super.write(key, value);
  }
}
