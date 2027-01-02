import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/reference_data/data/tunion_knowledge_base.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/qr/qr_image_picker.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/log_exporter.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/shared/app_support.dart';
import 'package:transit_card_analyzer/shared/diagnostics/diagnostic_event.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/online_reference_fixture.dart';
import 'support/tu_scenario.dart';
import 'support/test_database.dart';

void main() {
  test(
    'turning NFC off ends discovery and a quick retry waits for close',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final states = StreamController<NfcAdapterState>.broadcast(sync: true);
      addTearDown(states.close);
      final native = _Nfc();
      final app = _App(channel: native, nfcAdapterStates: states.stream);
      addTearDown(app.dispose);
      await app.init();

      states.add(NfcAdapterState.enabled);
      final first = app.scanOnceForGallery();
      expect(app.scanning, isTrue);
      final closing = native.close = Completer<void>();
      addTearDown(() {
        if (!closing.isCompleted) closing.complete();
        if (!native.discovery.isCompleted) native.discovery.complete(null);
      });
      states.add(NfcAdapterState.disabled);
      expect(app.scanning, isFalse);
      expect(app.nfcUnavailableMessage, '请先打开系统 NFC');
      await app.scanOnce();
      expect(native.scans, 1);

      states.add(NfcAdapterState.enabled);
      final second = app.scanOnce();
      expect(app.nfcUnavailableMessage, isNull);
      expect(native.scans, 1, reason: '上次读取尚未释放');
      native.discovery.complete(null);
      closing.complete();
      await Future.wait([first, second]);
      expect(native.scans, 2);
      expect(app.nfcReleaseFailed, isFalse);
    },
  );

  test(
    'an unavailable adapter blocks NFC and leaves QR acquisition usable',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final states = StreamController<NfcAdapterState>.broadcast(sync: true);
      addTearDown(states.close);
      final native = _Nfc()..discovery.complete(null);
      final app = _App(channel: native, nfcAdapterStates: states.stream);
      addTearDown(app.dispose);
      await app.init();

      states.add(NfcAdapterState.unavailable);
      await app.scanOnceForGallery();
      expect(native.scans, 0);
      expect(app.nfcUnavailableMessage, '当前设备没有 NFC');
      expect(await app.runQrAcquisition((_) async {}), isTrue);
    },
  );

  testWidgets('解析失败的乘车码支持清除原始字节与错误', (tester) async {
    final native = _Nfc()..discovery.complete(null);
    final app = _App(channel: native);
    await _show(tester, app);
    await tester.tapAndSettle(find.byTooltip('扫码'));
    expect(app.parseQrBytes([0x91, 0xfe]), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('原始数据（2 字节）'), findsOneWidget);
    expect(find.textContaining('二维码数据不完整'), findsOneWidget);
    expect(find.textContaining('FormatException'), findsNothing);
    final clear = find.text('清除解析结果');
    await tester.ensureVisible(clear);
    await tester.tapAndSettle(clear);
    expect(find.text('尚未获取二维码'), findsOneWidget);
    expect(app.qrRaw, isNull);
    expect(app.qrError, isNull);
    await _unmount(tester);
  });

  for (final failClose in [false, true]) {
    testWidgets('等待 NFC 关闭时切页再回首页，放弃旧扫码请求 failClose=$failClose', (
      tester,
    ) async {
      final native = _Nfc()..failClose = failClose;
      final app = _App(channel: native);
      await _show(tester, app);
      await tester.tapAndPump(find.text('开始读取'));
      final closing = native.close = Completer<void>();
      await tester.tapAndPump(find.byTooltip('扫码'));
      expect(native.closes, 1);
      if (failClose) {
        await tester.tapAndSettle(find.byValueKey('nav-cards'));
        await tester.tap(find.byValueKey('nav-home'));
      } else {
        await tester.tapAndSettle(find.byTooltip('设置'));
        expect(app.recoveryRoute, '/settings');
        await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
      expect(find.byTooltip('扫码'), findsOneWidget);
      closing.complete();
      await tester.pumpAndSettle();
      expect(find.text('乘车码解析'), findsNothing);
      expect(find.text('NFC 尚未关闭，无法进入扫码。请重试。'), findsNothing);
      expect(app.recoveryRoute, isNull);
      native.failClose = false;
      await tester.tapAndSettle(find.byTooltip('扫码'));
      expect(find.text('乘车码解析'), findsOneWidget);
      native.discovery.complete(null);
      await _unmount(tester);
    });
  }

  testWidgets('选图时扫码、导入和清除均显示禁用态，取消后恢复原操作', (tester) async {
    final app = _App(channel: _Nfc());
    final picker = Completer<String?>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      qrImagePickerChannel,
      (_) => picker.future,
    );
    addTearDown(() {
      if (!picker.isCompleted) picker.complete(null);
      messenger.setMockMethodCallHandler(qrImagePickerChannel, null);
    });
    await _show(tester, app);
    app.parseQrBytes([0x91, 0xfe]);
    await tester.tapAndSettle(find.byTooltip('扫码'));
    const actions = ['扫描二维码', '从相册导入', '清除解析结果'];
    Color? labelColor(String label) =>
        DefaultTextStyle.of(tester.element(find.text(label))).style.color;
    final enabled = {for (final label in actions) label: labelColor(label)};
    await tester.tapAndPump(find.text('从相册导入'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(app.qrAcquiring, isTrue);
    for (final label in actions) {
      final button = find.widgetWithText(TextButton, label);
      expect(tester.widget<TextButton>(button).enabled, isFalse);
      expect(labelColor(label), isNot(enabled[label]), reason: label);
    }
    picker.complete(null);
    await tester.pumpAndSettle();
    for (final label in actions) {
      final button = find.widgetWithText(TextButton, label);
      expect(tester.widget<TextButton>(button).enabled, isTrue);
      expect(labelColor(label), enabled[label], reason: label);
    }
    expect(app.qrRaw, [0x91, 0xfe]);
    await _unmount(tester);
  });

  testWidgets('2.x blocks QR on NFC failure and keeps one local picker owner', (
    tester,
  ) async {
    final native = _Nfc();
    final app = _App(channel: native);
    final picker = Completer<String?>();
    var pickCalls = 0;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(qrImagePickerChannel, (call) {
      expect(call.method, 'pickImage');
      pickCalls++;
      return picker.future;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(qrImagePickerChannel, null),
    );
    await _show(tester, app);
    app.parseQrBytes([0x91, 0xfe]);
    await tester.tapAndPump(find.text('开始读取'));
    final closing = native.close = Completer<void>();
    native.failClose = true;
    await tester.tapAndPump(find.byTooltip('扫码'));
    expect(native.closes, 1);
    expect(find.text('乘车码解析'), findsNothing);
    closing.complete();
    await tester.pumpFromStart(400);
    expect(find.text('NFC 尚未关闭，无法进入扫码。请重试。'), findsOneWidget);
    expect(pickCalls, 0);

    native.failClose = false;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.byTooltip('扫码'));
    expect(find.text('乘车码解析'), findsOneWidget);
    expect(app.recoveryRoute, '/qr');
    expect(pickCalls, 0);
    await tester.tapAndPump(find.text('从相册导入'));
    expect(pickCalls, 1);
    expect(app.qrAcquiring, isTrue);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '扫描二维码'))
          .onPressed,
      isNull,
    );
    await tester.tapAndSettle(find.byTooltip('返回'));
    expect(app.recoveryRoute, isNull);
    await app.scanOnceForGallery();
    expect(native.scans, 1);

    picker.complete(null);
    native.discovery.complete(null);
    await tester.pumpAndSettle();
    expect(app.qrAcquiring, isFalse);
    expect(app.qrRaw, [0x91, 0xfe]);
    expect(native.scans, 1);
    await _unmount(tester);
  });

  testWidgets('TU 知识库提示用户站点修正未完整加载，不显示路径，切换体系或恢复后消失', (tester) async {
    final temp = Directory.systemTemp.createTempSync('trafarch-user-stations-');
    addTearDown(() => temp.delete(recursive: true));
    final path = File(
      '${temp.path}/tu-test.sqlite',
    )..writeAsBytesSync(stationScenario((data) => data.city('1000', '测试市')).tu);
    final empty = KnowledgeBase.empty();
    KnowledgeBase active({required bool failed}) => KnowledgeBase(
      cities: empty.cities,
      issuers: empty.issuers,
      terminalRules: empty.terminalRules,
      packagePaths: {'TU': path.path},
      loadIssues: {
        if (failed)
          'user_data': '用户站点数据库不可用：${temp.path}/reference_user.sqlite',
      },
    );
    final app = _App(channel: _Nfc(), active: active(failed: true));
    await _show(tester, app);
    await tester.tapAndSettle(find.byTooltip('设置'));
    await tester.tapAndPump(find.text('知识库'));
    await _waitFor(tester, find.text('测试市'));
    final notice = find.textContaining('站点修正');
    expect(notice.hitTestable(), findsOneWidget);
    expect(find.textContaining(temp.path), findsNothing);
    expect(find.textContaining('reference_user.sqlite'), findsNothing);
    await tester.tapAndSettle(find.text('城市一卡通 CU'));
    expect(notice, findsNothing);
    await tester.tapAndSettle(find.text('交通联合 TU'));
    expect(notice.hitTestable(), findsOneWidget);
    app.useKnowledge(active(failed: false));
    await tester.pump();
    await _waitFor(tester, find.text('测试市'));
    expect(notice, findsNothing);
    await _unmount(tester);
  });

  testWidgets('知识库仅安装 CU 时，城市码表和卡片目录均来自 CU，TU 页不借用数量', (tester) async {
    final temp = Directory.systemTemp.createTempSync('trafarch-cu-metadata-');
    addTearDown(() => temp.delete(recursive: true));
    final path = File('${temp.path}/cu-test.sqlite')
      ..writeAsBytesSync(cuFixture());
    final empty = KnowledgeBase.empty();
    final cu = KnowledgeBase.fromJsonStrings(
      cardPrefixes: '[{"issuer":"86002000","city":"测试城市"}]',
      cityUnionCatalog: '[{"city":"甲"},{"city":"乙"}]',
    );
    final app = _App(
      channel: _Nfc(),
      active: KnowledgeBase(
        cities: empty.cities,
        issuers: empty.issuers,
        terminalRules: empty.terminalRules,
        cuCities: cu.cities,
        cityUnionCards: cu.cityUnionCards,
        packagePaths: {'CU': path.path},
        packageVersions: const {'CU': 'cu-fixture'},
      ),
    );
    await _show(tester, app);
    await tester.tapAndSettle(find.byTooltip('设置'));
    await tester.tapAndPump(find.text('知识库'));
    await _waitFor(tester, find.text('暂无可用资料'));
    await tester.tapAndSettle(find.text('数据来源与版本'));
    expect(_metadataValue('资料来源', '未启用'), findsOneWidget);
    expect(find.text('机构指纹'), findsNothing);
    expect(find.text('终端规则'), findsNothing);
    await tester.tapAndSettle(find.text('城市一卡通 CU'));
    if (find.text('cu-fixture').evaluate().isEmpty) {
      await tester.tapAndSettle(find.text('数据来源与版本'));
    }
    expect(find.text('cu-fixture'), findsOneWidget);
    expect(_metadataValue('资料来源', 'CU 在线更新'), findsOneWidget);
    expect(_metadataValue('城市码表', '1'), findsOneWidget);
    expect(_metadataValue('卡片目录', '2'), findsOneWidget);
    expect(find.text('机构指纹'), findsNothing);
    await _unmount(tester);
  });

  testWidgets(
    '2.x browse and search use the active package, not the Gallery loader',
    (tester) async {
      final temp = Directory.systemTemp.createTempSync(
        'trafarch-live-knowledge-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final path = '${temp.path}/tu-test.sqlite';
      final database = sqlite3.open(path);
      try {
        database.execute(
          'CREATE TABLE regions (region_id INTEGER, region_code TEXT, region_name TEXT, province TEXT)',
        );
        database.execute(
          "INSERT INTO regions VALUES (1, '0900', '生效包测试市', '测试地区')",
        );
        database.execute(
          'CREATE TABLE region_aliases (region_id INTEGER, source_region_name TEXT)',
        );
        database.execute(
          'CREATE TABLE all_records (region_id INTEGER, station_id INTEGER, line_name TEXT, station_name TEXT, source_key TEXT, source_field TEXT)',
        );
        database.execute(
          "INSERT INTO all_records VALUES (1, 1, '测试线路', '离线试验站', '090000001234', 'original-field')",
        );
      } finally {
        database.close();
      }
      final empty = KnowledgeBase.empty();
      final catalog = KnowledgeBase.fromJsonStrings(
        issuerFingerprints: '[{"issuerId":"0011"},{"issuerId":"0022"}]',
        terminalRules: '[{"id":"A"},{"id":"B"},{"id":"C"}]',
      );
      final active = KnowledgeBase(
        cities: empty.cities,
        issuers: catalog.issuers,
        terminalRules: catalog.terminalRules,
        packagePaths: {'TU': path},
        packageVersions: const {'TU': 'active-test-v3'},
      );
      final app = _App(channel: _Nfc(), active: active);
      var previewCalls = 0;
      await _show(
        tester,
        app,
        widget: GalleryApp(
          liveApp: app,
          loadKnowledgeIndex: () async {
            previewCalls++;
            throw StateError('preview loader must not be called');
          },
        ),
      );
      await tester.tapAndSettle(find.byTooltip('设置'));
      await tester.tapAndPump(find.text('知识库'));
      await _waitFor(tester, find.text('生效包测试市'));
      // 概况三指标来自已校验发布包里的真实结构：1 城市 / 1 线路 / 1 站点。
      for (final (id, value) in [
        ('cities', '1'),
        ('lines', '1'),
        ('stations', '1'),
      ]) {
        expect(
          find.byValueKey('knowledge-metric-$id').descendant(find.text(value)),
          findsOneWidget,
        );
      }
      final city = find.byValueKey('knowledge-city-tu:0');
      await tester.tapAndSettle(city);
      expect(find.text('城市编码'), findsOneWidget);
      expect(find.text('测试线路'), findsOneWidget);
      await tester.popAndSettle();
      await tester.tapAndSettle(find.text('数据来源与版本'));
      expect(find.text('active-test-v3'), findsOneWidget);
      expect(_metadataValue('机构指纹', '2'), findsOneWidget);
      expect(_metadataValue('终端规则', '3'), findsOneWidget);
      expect(find.textContaining('数据快照'), findsNothing);
      await tester.tapAndSettle(find.text('数据来源与版本'));
      expect(find.text('生效包测试市'), findsOneWidget);
      // The new package metadata must never be paired with the old city index,
      // including the first frame while the background index is still loading.
      app.useKnowledge(empty);
      await tester.pump();
      expect(find.text('生效包测试市'), findsNothing);
      await _waitFor(tester, find.text('暂无可用资料'));
      app.useKnowledge(active);
      await tester.pump();
      expect(find.text('暂无可用资料'), findsNothing);
      await _waitFor(tester, find.text('生效包测试市'));
      final entry = find.byValueKey('knowledge-search-entry');
      await tester.tapAndSettle(entry);
      expect(find.textContaining('当前仅可检索交通联合'), findsOneWidget);
      app.useKnowledge(empty);
      await tester.pumpAndSettle();
      expect(find.text('暂无可用资料'), findsOneWidget);
      await tester.enterText(
        find.byValueKey('knowledge-search-input'),
        '090000001234',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('暂无可用资料'), findsOneWidget);
      expect(find.textContaining('检查交通资料更新'), findsOneWidget);
      expect(find.text('没有找到相关内容'), findsNothing);
      // The package becomes available while the search field retains its query.
      app.useKnowledge(active);
      await tester.pump();
      final result = find.widgetWithText(ListTile, '090000001234');
      await _waitFor(tester, result);
      await tester.tapAndSettle(result);
      // US-008：编码结果定位到二级城市页，原始匹配值在线路卡／站点行可见，
      // 不再进入站点详情页（spec §2.1/§12）。
      expect(find.text('离线试验站'), findsOneWidget);
      expect(find.text('匹配编码 090000001234'), findsOneWidget);
      final replacement = File('${temp.path}/tu-next.sqlite')
        ..writeAsBytesSync(
          stationScenario((data) {
            data.city('0900', '已更新测试市');
            data.add('0900', '090000009876', 'M0.n0.a', '测试线路', '新站');
          }).tu,
        );
      final next = KnowledgeBase(
        cities: empty.cities,
        issuers: catalog.issuers,
        terminalRules: catalog.terminalRules,
        packagePaths: {'TU': replacement.path},
        packageVersions: const {'TU': 'active-test-v4'},
      );
      app.useKnowledge(next);
      await tester.pump();
      expect(find.text('离线试验站'), findsNothing);
      expect(find.text('匹配编码 090000001234'), findsNothing);
      await _waitFor(tester, find.text('新站'));
      expect(find.textContaining('090000001234'), findsNothing);
      expect(find.textContaining('original-field'), findsNothing);
      app.useKnowledge(empty);
      await tester.pumpAndSettle();
      expect(find.text('新站'), findsNothing);
      expect(find.text('暂无可用资料'), findsOneWidget);
      expect(find.textContaining('检查交通资料更新'), findsOneWidget);
      expect(find.byValueKey('knowledge-search-entry'), findsOneWidget);
      app.useKnowledge(next);
      await _waitFor(tester, find.text('新站'));
      final missing = File('${temp.path}/tu-retry.sqlite');
      app.useKnowledge(
        KnowledgeBase(
          cities: empty.cities,
          issuers: catalog.issuers,
          terminalRules: catalog.terminalRules,
          packagePaths: {'TU': missing.path},
        ),
      );
      await tester.pump();
      await _waitFor(tester, find.text('本地参考数据暂不可用'));
      expect(find.text('新站'), findsNothing);
      missing.writeAsBytesSync(StationFixtureBundle().tu);
      await tester.tapAndPump(find.text('重试'));
      await _waitFor(tester, find.text('当前资料未收录该城市'));
      await tester.binding.handlePopRoute();
      await _waitFor(tester, find.text('没有找到相关内容'));
      expect(find.text('090000001234'), findsOneWidget);
      app.useKnowledge(active);
      await tester.pump();
      await _waitFor(tester, result);
      expect(previewCalls, 0);
      await _unmount(tester);
    },
  );

  testWidgets('日志加载期间打开卡片导出，迟到的日志窗口不覆盖导出选项', (tester) async {
    final store = await _startSlowLogOpen(tester);
    final export = find.text('导出卡片记录');
    await tester.scrollGalleryTo(export, -280);
    await tester.ensureVisibleAndSettle(export);
    await tester.tapAndSettle(export);
    expect(find.text('导出卡片 JSON'), findsOneWidget);
    store.release.complete();
    await _waitUntil(tester, () => store.released);
    expect(find.text('日志管理器'), findsNothing);
    expect(find.byType(Dialog, skipOffstage: false), findsOneWidget);
    await _unmount(tester);
  });

  for (final reopen in [false, true]) {
    testWidgets('日志加载期间往返反馈页只呈现返回后重新请求的日志 reopen=$reopen', (tester) async {
      final store = await _startSlowLogOpen(tester);
      final feedback = find.text('问题反馈');
      await tester.scrollGalleryTo(feedback, 200);
      await tester.ensureVisibleAndSettle(feedback);
      final feedbackY = tester.getCenter(feedback).dy;
      await tester.tapAndSettle(feedback);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(tester.getCenter(feedback).dy, closeTo(feedbackY, 1));
      if (reopen) {
        final logs = find.text('诊断日志');
        await tester.scrollGalleryTo(logs, -200);
        await tester.pumpAndSettle();
        await tester.tapAndPump(logs);
      }
      store.release.complete();
      await _waitUntil(tester, () => store.released);
      if (reopen) {
        await _waitFor(tester, find.text('日志管理器'));
      } else {
        expect(find.text('日志管理器'), findsNothing);
      }
      await _unmount(tester);
    });
  }

  testWidgets('重进设置后可在上次日志读取结束前重新打开管理器', (tester) async {
    final store = await _startSlowLogOpen(tester);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    await _openSettingsLogs(tester);
    store.release.complete();
    await _waitFor(tester, find.text('日志管理器'));
    expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
    await _unmount(tester);
  });

  for (final fails in [false, true]) {
    testWidgets('进入反馈页后原设置页不再提示日志读取结果 fails=$fails', (tester) async {
      final store = await _startSlowLogOpen(tester);
      final feedback = find.text('问题反馈');
      await tester.scrollGalleryTo(feedback, 200);
      await tester.ensureVisibleAndSettle(feedback);
      await tester.tapAndSettle(feedback);
      expect(find.text('一起改进 TrafArch'), findsOneWidget);
      if (fails) {
        store.release.completeError(StateError('read failed'));
      } else {
        store.release.complete();
      }
      await _waitUntil(tester, () => store.released);
      expect(find.text('日志管理器'), findsNothing);
      expect(find.text('日志读取失败，请稍后重试。'), findsNothing);
      await _unmount(tester);
    });
  }

  testWidgets(
    '2.x diagnostics exports only after selection, feedback sends no archive',
    (tester) async {
      final logger = AppLogger(store: MemoryLogStore());
      final exporter = _Exports();
      final app = _App(channel: _Nfc(), logger: logger, exporter: exporter);
      final links = <Uri>[];
      await _show(
        tester,
        app,
        widget: GalleryApp(
          liveApp: app,
          openWebLink: (url) async {
            links.add(url);
          },
        ),
      );
      logger.enabled = true;
      logger.startSession('local-test').end(DiagnosticOutcome.success);
      await tester.tapAndSettle(find.byTooltip('设置'));
      final logs = find.text('诊断日志');
      await tester.scrollGalleryTo(logs, 200);
      await tester.ensureVisibleAndSettle(logs);
      await tester.tap(logs);
      await _waitFor(tester, find.text('日志管理器'));
      expect(exporter.content, isNull);
      expect(links, isEmpty);
      await tester.tapAndPump(
        find.widgetWithText(FilledButton, '导出'),
        advanceMs: 400,
      );
      expect(
        (jsonDecode(exporter.content!)['sessions'] as List).single['sessionId'],
        'local-test',
      );
      expect(find.text('已导出到下载目录：Download/log (1).json'), findsOneWidget);
      expect(links, isEmpty);
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.byValueKey('gallery-feedback-dismiss'));
      final feedback = find.text('问题反馈');
      await tester.scrollGalleryTo(feedback, 220);
      await tester.ensureVisibleAndSettle(feedback);
      await tester.tapAndSettle(feedback);
      expect(links, isEmpty);
      await tester.tapAndSettle(find.text('填写反馈问卷'));
      expect(links, [Uri.parse(AppSupport.survey)]);
      expect(exporter.writes, 1);
      await _unmount(tester);
    },
  );
}

class _DelayedLogListing extends MemoryLogStore {
  bool started = false;
  final release = Completer<void>();
  bool delayReads = false;
  bool released = false;

  @override
  Future<List<LogStoreEntry>> entries() async {
    if (delayReads) {
      started = true;
      try {
        await release.future;
      } finally {
        released = true;
      }
    }
    return super.entries();
  }
}

Future<void> _openSettingsLogs(WidgetTester tester) async {
  await tester.tapAndSettle(find.byTooltip('设置'));
  final logs = find.text('诊断日志');
  await tester.scrollGalleryTo(logs, 200);
  await tester.ensureVisibleAndSettle(logs);
  await tester.tapAndPump(logs);
}

Future<_DelayedLogListing> _startSlowLogOpen(WidgetTester tester) async {
  final store = _DelayedLogListing();
  await _show(
    tester,
    _App(
      channel: _Nfc(),
      logger: AppLogger(store: store),
    ),
  );
  store.delayReads = true;
  await _openSettingsLogs(tester);
  await _waitUntil(tester, () => store.started);
  expect(find.text('日志管理器'), findsNothing);
  return store;
}

Finder _metadataValue(String label, String value) =>
    find.widgetWithText(Row, label).first.descendant(find.text(value));

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  await _waitUntil(tester, () => finder.evaluate().isNotEmpty);
  expect(finder, findsOneWidget);
}

Future<void> _waitUntil(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 50 && !ready(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
  await tester.pumpAndSettle();
}

Future<void> _show(WidgetTester tester, _App app, {GalleryApp? widget}) async {
  tester.useGallerySize(const Size(412, 892));
  addTearDown(app.dispose);
  await tester.runAsync(app.init);
  await tester.mountAndSettle(widget ?? GalleryApp(liveApp: app));
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

class _App extends AppDependencies {
  _App({
    required super.channel,
    super.nfcAdapterStates,
    AppLogger? logger,
    LogExporter? exporter,
    this.active,
  }) : super(
         bundle: MissingTestAssets(),
         database: testDatabase(),
         settingsStore: MemorySettingsStore(),
         logger: logger ?? AppLogger(store: MemoryLogStore()),
         logExporter: exporter,
       );
  KnowledgeBase? active;

  void useKnowledge(KnowledgeBase knowledge) {
    active = knowledge;
    notifyListeners();
  }

  @override
  KnowledgeBase? get knowledgeBase => active ?? super.knowledgeBase;
}

class _Nfc implements NfcChannel {
  int scans = 0;
  int closes = 0;
  bool failClose = false;
  Completer<void>? close;
  final discovery = Completer<NfcScanResult?>();

  @override
  Future<NfcScanResult?> scanOnce() {
    scans++;
    return discovery.future;
  }

  @override
  Future<void> stopScan() async {
    closes++;
    await close?.future;
    if (failClose) throw StateError('close failed');
  }

  @override
  Future<List<int>> transceive(List<int> apdu) async => const [0x6a, 0x82];
}

class _Exports implements LogExporter {
  String? content;
  int writes = 0;

  @override
  Future<String> saveToDownloads(String fileName, String content) async {
    writes++;
    this.content = content;
    return 'Download/log (1).json';
  }
}
