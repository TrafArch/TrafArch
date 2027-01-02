import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/archive/data/app_database.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/platform/nfc/felica_channel.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/protocols/felica/felica.dart';

import 'support/amusement_ic_samples.dart';
import 'support/archive_felica_app.dart';
import 'support/felica_frames.dart';
import 'support/gallery_actions.dart';
import 'support/gallery_async.dart';
import 'support/gallery_capture.dart';
import 'support/gallery_fixture.dart' show EmptyGalleryFaceStore;
import 'support/gallery_view.dart';
import 'support/test_database.dart';

// Replay only synthetic responses through the real scan and per-system reader.
class _Reader implements NfcChannel, FelicaChannel {
  _Reader(this.dfc, this.block);

  DateTime readAt = DateTime(2026, 12, 31, 12);
  final int dfc;
  String? block;
  final commands = <List<int>>[];
  String get system => '88B4';

  @override
  Future<NfcScanResult> scanOnce() async => NfcScanResult(
    uid: '012E3A4B5C6D7E8F',
    technologies: const ['NfcF'],
    isoDepConnected: false,
    felicaConnected: true,
    nfcFSystemCode: system,
    timestamp: readAt,
  );

  @override
  Future<List<int>> transceive(List<int> command) async {
    commands.add(command);
    return switch (command) {
      [6, 0, 0x88, 0xB4, 0, 0] => pollReply(sampleIdm, ic: 0xF1),
      [16, 6, ..., 1, 0x0B, 0, 1, 0x80, 0x82] => blocksReply(sampleIdm, [
        [...sampleIdm, dfc >> 8, dfc & 255, ...List.filled(6, 0)],
      ]),
      [16, 6, ..., 1, 0x0B, 0, 1, 0x80, 0] =>
        block == null
            ? felicaFrame([7, ...sampleIdm, 1, 0xA1])
            : blocksReply(sampleIdm, [FelicaHex.hexToBytes(block!)]),
      _ => fail('意外命令 $command'),
    };
  }

  @override
  Future<void> stopScan() async {}
}

enum _Probe { mismatched8008, missing090f, denied0117 }

class _ProbeReader extends _Reader {
  _ProbeReader(this.probe) : super(0, null);
  final _Probe probe;

  @override
  String get system => probe == _Probe.missing090f ? '0003' : 'FFFF';

  @override
  Future<List<int>> transceive(List<int> command) async {
    const octopus = [1, 1, 3, 4, 5, 6, 7, 8];
    return switch (command) {
      [6, 0, 0xFF, 0xFF, 0, 0] || [6, 0, 0, 3, 0, 0] => pollReply(sampleIdm),
      [10, 12, ...] => systemsReply(sampleIdm, [
        probe == _Probe.missing090f ? 3 : 0x8008,
      ]),
      [6, 0, 0x80, 8, 1, 0] => pollReply(
        octopus,
        ic: 0x043B,
        system: probe == _Probe.mismatched8008 ? 3 : 0x8008,
      ),
      [13, 2, ..., 1, 0x0F, 9] => felicaFrame([3, ...sampleIdm, 1, 255, 255]),
      [16, 6, ..., 1, 0x17, 1, 1, 0x80, 0] => felicaFrame([
        7,
        ...octopus,
        1,
        0xA1,
      ]),
      _ => fail('意外命令 $command'),
    };
  }
}

class _SuicaReader extends _Reader {
  _SuicaReader({
    bool withAic = false,
    this.octopusIc,
    this.octopusBytes,
    this.denyPurse = false,
    this.denyHistory = false,
  }) : super(0x78, withAic ? amusementIcSamples.first.encrypted : null);

  final int? octopusIc;
  final List<int>? octopusBytes;
  final bool denyPurse;
  final bool denyHistory;
  int scans = 0;
  int exchanges = 0;

  @override
  Future<NfcScanResult> scanOnce() {
    scans++;
    return super.scanOnce();
  }

  @override
  String get system => '0003';

  @override
  Future<List<int>> transceive(List<int> command) async {
    exchanges++;
    const idm = [1, 2, 3, 4, 5, 6, 7, 8];
    const octopus = [1, 1, 3, 4, 5, 6, 7, 8];
    return switch (command[1]) {
      0 when command[2] == 0 => pollReply(idm),
      0 when command[2] == 0x80 => pollReply(
        octopus,
        ic: octopusIc!,
        system: 0x8008,
      ),
      12 => systemsReply(idm, [
        3,
        if (octopusIc != null) 0x8008,
        if (block != null) 0x88B4,
      ]),
      2 => serviceReply(idm),
      6 when command[11] == 0x17 =>
        denyPurse
            ? felicaFrame([7, ...octopus, 1, 0xA1])
            : blocksReply(octopus, [octopusBytes ?? octopusBlock(350)]),
      6 when command[11] == 0x0F && denyHistory && command[15] > 0 =>
        felicaFrame([7, ...idm, 1, 0xA1]),
      6 when command[11] == 0x0F => blocksReply(idm, [
        for (var i = 0; i < command[13]; i++)
          command[15 + 2 * i] == 0
              ? FelicaHex.hexToBytes('12070000351600000000F40100000100')
              : List.filled(16, 0),
      ], count: command[13]),
      _ => await super.transceive(command),
    };
  }
}

Future<AppDependencies> _launch(
  WidgetTester tester,
  AppDatabase db, {
  _Reader? reader,
  ArchiveRecovery? memory,
  GlobalKey? captureBoundary,
  GalleryPreferences? preferences,
}) async {
  final app = AppDependencies(
    database: db,
    bundle: MissingTestAssets(),
    channel: reader,
    felicaChannel: reader,
    memoryPlatform: memory ?? ArchiveRecovery(),
    settingsStore: MemorySettingsStore(),
    logger: AppLogger(store: MemoryLogStore()),
  );
  addTearDown(() {
    if (!app.disposed) app.dispose();
  });
  await tester.runAsync(app.init);
  final gallery = GalleryApp(liveApp: app, preferences: preferences);
  await tester.mountAndSettle(
    captureBoundary == null
        ? gallery
        : RepaintBoundary(key: captureBoundary, child: gallery),
  );
  return app;
}

Future<void> _read(WidgetTester tester) async {
  await tester.tap(find.text('开始读取'));
  await tester.waitForText('再次读取', '应完成本次读取');
  await tester.pumpAndSettle();
}

Future<void> _close(WidgetTester tester, AppDependencies app) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  app.dispose();
}

Future<void> _checkProbeDisplay(WidgetTester tester, _Probe probe) async {
  final confirmed = probe == _Probe.denied0117;
  void checkCurrency(String label) {
    final row = find
        .ancestor(of: find.text(label), matching: find.byType(Row))
        .first;
    expect(
      find.descendant(of: row, matching: find.text(confirmed ? 'HKD' : '未知')),
      findsOneWidget,
    );
  }

  final status = confirmed ? '港币余额未读取' : '余额未知';
  expect(find.text(status), findsWidgets);
  expect(
    find.bySemanticsLabel('八达通 Octopus'),
    confirmed ? findsWidgets : findsNothing,
  );
  if (!confirmed) expect(find.textContaining('港币'), findsNothing);
  await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
  if (probe != _Probe.missing090f) {
    expect(
      find.textContaining(confirmed ? '余额块拒绝读取' : '应答未确认八达通系统'),
      findsWidgets,
    );
  }
  checkCurrency('货币');
  await tester.tapAndSettle(find.text('交通数据解析'));
  checkCurrency('币种');
  expect(find.text(status), findsWidgets);
}

Future<void> _openOctopusSystem(WidgetTester tester) async {
  await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
  final header = find.textContaining('FeliCa 8008');
  await tester.ensureVisibleAndSettle(header);
  await tester.tapAndSettle(header);
  expect(find.text('八达通钱包 · HKD'), findsOneWidget);
}

void main() {
  const grouped = '5000 1234 5678 9012 3400';
  const copy = '复制 Access Code';
  for (final sample in amusementIcSamples) {
    testWidgets('逐系统读取 ${sample.issuer} ${sample.dfc} 后显示分组码，不显示交通余额', (
      tester,
    ) async {
      tester.useGallerySize(const Size(412, 892));
      final reader = _Reader(sample.dfc, sample.encrypted);
      final captureDir = Platform.environment['GALLERY_LIVE_READ_CAPTURE_DIR'];
      final boundary = captureDir != null && sample.issuer == 'Aime'
          ? GlobalKey()
          : null;
      if (boundary != null) {
        await prepareGalleryCapture(tester, outputDirectory: captureDir);
      }
      final app = await _launch(
        tester,
        testDatabase(),
        reader: reader,
        captureBoundary: boundary,
      );
      await _read(tester);
      final code = RegExp(r'....')
          .allMatches(sample.code)
          .map((m) => m[0])
          .join(' ');
      expect(reader.commands.map((frame) => frame.last), [0, 0x82, 0]);
      expect(app.pendingCardSave?.cardNumber, isNull);
      expect(app.pendingCardSave?.balanceFen, isNull);
      expect(app.pendingCardSave?.identity.issuerName, sample.issuer);
      expect(find.textContaining(sample.issuer), findsWidgets);
      expect(find.text(code), findsOneWidget);
      expect(find.text('Access Code'), findsOneWidget);
      expect(find.text(copy), findsOneWidget);
      expect(find.textContaining('余额'), findsNothing);
      expect(find.text('暂无行程记录'), findsNothing);
      if (boundary != null) {
        await captureGalleryFrame(
          tester,
          boundary: boundary,
          name: 'aic-synthetic',
          outputDirectory: captureDir,
        );
      }
      await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
      expect(find.text(sample.issuer), findsOneWidget);
      expect(find.text(code), findsOneWidget);
      expect(find.text('0x88B4'), findsOneWidget);
      expect(find.text('交通数据解析'), findsNothing);
      await _close(tester, app);
    });
  }

  testWidgets('四社通重启后沿用品牌卡面，列表不重复品牌或显示号码', (tester) async {
    tester.useGallerySize(const Size(412, 892));
    final dir = Platform.environment['GALLERY_LIVE_READ_CAPTURE_DIR'];
    final boundary = dir == null ? null : GlobalKey();
    if (boundary != null) {
      await prepareGalleryCapture(tester, outputDirectory: dir);
    }
    final db = testDatabase();
    final cards = <String, String>{};
    final examples = {
      for (final sample in amusementIcSamples) sample.issuer: sample,
    };
    for (final sample in examples.values) {
      final reader = _Reader(sample.dfc, sample.encrypted)
        ..readAt = DateTime(2026, 12, 31, 12, -cards.length * 5);
      final app = await _launch(tester, db, reader: reader);
      await _read(tester);
      await tester.tap(find.text('保存到卡包'));
      await tester.waitForText('已保存', '保存品牌卡');
      await tester.pumpAndSettle();
      final saved = (await tester.runAsync(app.cardRepository.getAllCards))!;
      cards[sample.issuer] = saved
          .singleWhere((c) => c.issuerName == sample.issuer)
          .id;
      expect(reader.commands, hasLength(3));
      await _close(tester, app);
    }
    final app = await _launch(tester, db, captureBoundary: boundary);
    await tester.tapAndSettle(find.byKey(const ValueKey('nav-cards')));
    await tester.waitUntil(
      () => cards.keys.every((s) => find.text(s).evaluate().isNotEmpty),
      '四张卡都应直接显示品牌名',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('发行品牌'), findsNothing);
    expect(find.textContaining('Access Code'), findsNothing);
    expect(find.textContaining('余额'), findsNothing);
    if (boundary != null) {
      await captureGalleryFrame(
        tester,
        boundary: boundary,
        name: 'aic-wallet',
        outputDirectory: dir,
      );
    }
    for (final entry in cards.entries) {
      final brand = entry.key;
      final row = find.byKey(ValueKey('wallet-card-${entry.value}'));
      expect(find.byKey(ValueKey('aic-wallet-$brand')), findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.text(brand)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row,
          matching: find.byKey(ValueKey('aic-logo-$brand')),
        ),
        findsOneWidget,
      );
      final number = RegExp(r'....')
          .allMatches(examples[brand]!.code)
          .map((m) => m[0])
          .join(' ');
      expect(find.text(number), findsNothing);
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.waitForText(copy, '恢复 $brand 的完整身份');
      await tester.pumpAndSettle();
      expect(find.text(number), findsOneWidget);
      expect(find.byKey(ValueKey('aic-face-$brand')), findsOneWidget);
      if (boundary != null) {
        await captureGalleryFrame(
          tester,
          boundary: boundary,
          name: 'aic-${brand.toLowerCase()}',
          outputDirectory: dir,
        );
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await _close(tester, app);
  });

  testWidgets('更换预设后能切回四社通品牌卡面，长昵称与放大字号不遮挡号码', (tester) async {
    tester.useGallerySize(const Size(360, 820));
    final db = testDatabase();
    final sample = amusementIcSamples.first;
    final preferences = GalleryPreferences(faceStore: EmptyGalleryFaceStore());
    addTearDown(preferences.dispose);
    final app = await _launch(
      tester,
      db,
      reader: _Reader(sample.dfc, sample.encrypted),
      preferences: preferences,
    );
    await _read(tester);
    await tester.tap(find.text('保存到卡包'));
    await tester.waitForText('已保存', '保存卡片');
    final saved = (await tester.runAsync(app.cardRepository.getAllCards))!
        .single;
    const nickname = '我在游戏中心的红色纪念卡';
    await tester.runAsync(
      () => app.cardRepository.renameCard(saved.id, nickname),
    );
    await tester.tapAndSettle(find.byKey(const ValueKey('nav-cards')));
    await tester.waitForText(nickname, '保留自定义名称');
    final row = find.byKey(ValueKey('wallet-card-${saved.id}'));
    final rect = tester.getRect(row);
    await tester.dragFrom(
      Offset(rect.center.dx, rect.top + 24),
      const Offset(-280, 0),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('wallet-face-${saved.id}')));
    await tester.waitForText('品牌', '四社通可切回品牌预设');
    await tester.pumpAndSettle();
    final design = find.byKey(const ValueKey('aic-face-Aime'));
    expect(design, findsOneWidget);
    await tester.ensureVisibleAndSettle(find.text('暖铜'));
    await tester.tapAndSettle(find.text('暖铜'));
    expect(design, findsNothing);
    await tester.tapAndSettle(find.text('品牌'));
    expect(design, findsOneWidget);
    await tester.ensureVisibleAndSettle(find.text('完成'));
    await tester.tapAndSettle(find.text('完成'));
    await tester.tap(row);
    await tester.waitForText(copy, '详情可复制');
    tester.useGalleryTextScale(1.8);
    await tester.pumpAndSettle();
    expect(find.text(nickname), findsWidgets);
    expect(find.text(grouped), findsOneWidget);
    expect(
      tester.getBottomLeft(find.byKey(ValueKey('face-title-${saved.id}'))).dy,
      lessThan(tester.getTopLeft(find.text(grouped)).dy),
    );
    expect(tester.takeException(), isNull);
    await _close(tester, app);
  });

  testWidgets('AIC 恢复本次读数、专家复制、保存改名和冷启动详情沿用完整冻结身份', (tester) async {
    tester.useGallerySize(const Size(412, 892));
    final db = testDatabase();
    final memory = ArchiveRecovery();
    final sample = amusementIcSamples.first;
    final reader = _Reader(sample.dfc, sample.encrypted);
    final copied = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final first = await _launch(tester, db, reader: reader, memory: memory);
    await _read(tester);
    expect(copied, isEmpty);
    await tester.tapAndSettle(find.text(copy));
    expect(copied, [sample.code]);
    expect(
      await tester.runAsync(() => first.handleMemoryPressure(true)),
      isTrue,
    );
    await _close(tester, first);

    final restored = await _launch(tester, db, reader: reader, memory: memory);
    expect(restored.recoveredCapture?.canSave, isTrue);
    expect(find.text(grouped), findsOneWidget);
    await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
    expect(find.text('发行品牌'), findsOneWidget);
    expect(find.text('Aime'), findsOneWidget);
    expect(find.text(grouped), findsOneWidget);
    expect(find.text('交通数据解析'), findsNothing);
    await tester.tapAndSettle(find.text(copy));
    expect(copied, [sample.code, sample.code]);
    await tester.tapAndSettle(find.byKey(const ValueKey('nav-home')));
    await tester.tap(find.text('保存卡片'));
    await tester.waitForText('确认', '新卡应先确认名称');
    await tester.pumpAndSettle();
    expect(find.text('Access Code\n$grouped'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '音游卡');
    await tester.tap(find.widgetWithText(FilledButton, '确认'));
    await tester.waitUntil(
      () => restored.recoveredCapture?.canSave == false,
      '确认后保存恢复卡',
    );
    final saved = (await tester.runAsync(restored.cardRepository.getAllCards))!
        .single;
    expect(saved.cardNumber, isNull);
    expect(saved.balanceFen, isNull);
    expect(saved.currencyCode, isNull);
    expect(saved.transactionCount, isNull);
    expect(saved.customName, '音游卡');
    await tester.waitForText('已保存', '已保存状态应发布到首页');
    await tester.pumpAndSettle();
    expect(find.text(grouped), findsOneWidget);
    expect(find.textContaining('Aime'), findsWidgets);
    await _close(tester, restored);

    final reopened = await _launch(tester, db, reader: reader);
    await tester.tapAndSettle(find.byKey(const ValueKey('nav-cards')));
    await tester.waitForText('音游卡', '改名应保留');
    expect(find.textContaining('发行品牌'), findsNothing);
    await tester.waitUntil(
      () => find.textContaining('Aime').evaluate().isNotEmpty,
      '列表恢复发行品牌',
    );
    expect(find.text(grouped), findsNothing);
    expect(find.textContaining('余额'), findsNothing);
    await tester.tap(find.byKey(ValueKey('wallet-card-${saved.id}')));
    await tester.waitForText(copy, '详情应核对冻结身份');
    await tester.pumpAndSettle();
    expect(find.text('音游卡'), findsWidgets);
    expect(find.text('Aime'), findsOneWidget);
    expect(find.text(grouped), findsOneWidget);
    expect(find.text('最近交易'), findsNothing);
    expect(find.text('消费统计'), findsNothing);
    expect(find.textContaining('余额'), findsNothing);
    await tester.tapAndSettle(find.text(copy));
    expect(copied, [sample.code, sample.code, sample.code]);
    expect(reader.commands, hasLength(3));
    await _close(tester, reopened);
  });

  testWidgets('保存后同卡本次未读到代码，不复用之前的代码或覆盖已保存的档案', (tester) async {
    tester.useGallerySize(const Size(412, 892));
    final sample = amusementIcSamples.first;
    final reader = _Reader(sample.dfc, sample.encrypted);
    final app = await _launch(tester, testDatabase(), reader: reader);
    await _read(tester);
    await tester.tap(find.text('保存到卡包'));
    await tester.waitForText('已保存', '首页保存后应订阅到自己的档案');
    await tester.pumpAndSettle();
    expect(find.text(grouped), findsOneWidget);
    reader.block = null;
    await tester.tap(find.text('再次读取'));
    await tester.waitForText('未读取', '读取失败不能沿用已保存的码');
    await tester.pumpAndSettle();
    expect(find.text(grouped), findsNothing);
    expect(find.text(copy), findsNothing);
    expect(app.pendingCardSave, isNull);
    final cards = await tester.runAsync(app.cardRepository.getAllCards);
    expect(cards!.single.sessionDataJson, contains(sample.code));
    await _close(tester, app);
  });

  testWidgets('恢复快照的代码与卡片指纹冲突时不借用完整摘要，不开放复制或保存', (tester) async {
    tester.useGallerySize(const Size(412, 892));
    final db = testDatabase();
    final memory = ArchiveRecovery();
    final sample = amusementIcSamples.first;
    final reader = _Reader(sample.dfc, sample.encrypted);
    final first = await _launch(tester, db, reader: reader, memory: memory);
    await _read(tester);
    expect(
      await tester.runAsync(() => first.handleMemoryPressure(true)),
      isTrue,
    );
    await _close(tester, first);
    final stored = jsonDecode((await memory.readRecovery())!) as Map;
    final capture = stored['capture'] as Map;
    final snapshot = jsonDecode(capture['snapshotJson'] as String) as Map;
    snapshot['amusementIc']['data']['accessCode'] = '50001234567890123401';
    capture['snapshotJson'] = jsonEncode(snapshot);
    await memory.writeRecovery(jsonEncode(stored));
    final restored = await _launch(tester, db, reader: reader, memory: memory);
    expect(find.text('未读取'), findsOneWidget);
    expect(find.textContaining('Aime'), findsNothing);
    expect(find.text(grouped), findsNothing);
    expect(find.text(copy), findsNothing);
    expect(find.text('保存卡片'), findsNothing);
    expect(reader.commands, hasLength(3));
    await _close(tester, restored);
  });

  for (final probe in _Probe.values) {
    testWidgets('FeliCa 恢复后保留确认状态和探测结果 ${probe.name}', (tester) async {
      tester.useGallerySize(const Size(412, 892));
      final db = testDatabase();
      final memory = ArchiveRecovery();
      final first = await _launch(
        tester,
        db,
        reader: _ProbeReader(probe),
        memory: memory,
      );
      await _read(tester);
      final confirmed = probe == _Probe.denied0117;
      final application = first.applications.single;
      expect(application.probed, probe != _Probe.missing090f);
      expect(application.confirmed, confirmed);
      expect(first.currentOctopusResult, isNull);
      if (probe == _Probe.missing090f) {
        expect(first.felicaResult!.frames.last.response!.sublist(10), [
          1,
          255,
          255,
        ]);
      } else {
        expect(application.readError, isNotNull);
      }
      expect(
        await tester.runAsync(() => first.handleMemoryPressure(true)),
        isTrue,
      );
      await _close(tester, first);
      final restored = await _launch(tester, db, memory: memory);
      final capture = restored.recoveredCapture!;
      expect(capture.frames, isNotEmpty);
      expect(capture.summary['balanceText'], confirmed ? '港币余额未读取' : null);
      await _checkProbeDisplay(tester, probe);
      await _close(tester, restored);
    });

    testWidgets('FeliCa 首页和专家按确认结果显示品牌和币种 ${probe.name}', (tester) async {
      tester.useGallerySize(const Size(412, 892));
      final app = await _launch(
        tester,
        testDatabase(),
        reader: _ProbeReader(probe),
      );
      await _read(tester);
      await _checkProbeDisplay(tester, probe);
      await _close(tester, app);
    });
  }

  testWidgets('FeliCa 未确认卡种时旧现场遗留的港币提示不能成为钱包依据', (tester) async {
    tester.useGallerySize(const Size(412, 892));
    final db = testDatabase();
    final memory = ArchiveRecovery();
    final app = await _launch(
      tester,
      db,
      reader: _ProbeReader(_Probe.mismatched8008),
      memory: memory,
    );
    await _read(tester);
    expect(await tester.runAsync(() => app.handleMemoryPressure(true)), isTrue);
    await _close(tester, app);
    final stored = jsonDecode((await memory.readRecovery())!) as Map;
    stored['capture']['summary']['balanceText'] = '港币余额未读取';
    await memory.writeRecovery(jsonEncode(stored));
    final restored = await _launch(tester, db, memory: memory);
    await _checkProbeDisplay(tester, _Probe.mismatched8008);
    await _close(tester, restored);
  });

  for (final partial in [false, true]) {
    testWidgets('单系统 Suica 恢复后专家信息保持当次 IDm、系统码和状态，部分读取=$partial', (
      tester,
    ) async {
      tester.useGallerySize(const Size(412, 892));
      final db = testDatabase();
      final memory = ArchiveRecovery();
      final reader = _SuicaReader(denyHistory: partial);
      final app = await _launch(tester, db, reader: reader, memory: memory);
      await _read(tester);
      expect(app.felicaResult!.systemResults, isEmpty);
      final before = (reader.scans, reader.exchanges);
      Future<void> checkExpert() async {
        await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
        expect(find.text('FeliCa'), findsOneWidget);
        expect(find.text('0102030405060708'), findsOneWidget);
        expect(find.text('0x0003'), findsOneWidget);
        expect(find.text(partial ? '部分成功' : '成功'), findsOneWidget);
        expect(find.textContaining('FeliCa 88B4'), findsNothing);
      }

      await checkExpert();
      await tester.tapAndSettle(find.byKey(const ValueKey('nav-home')));
      expect(
        await tester.runAsync(() => app.handleMemoryPressure(true)),
        isTrue,
      );
      await _close(tester, app);
      final stored = jsonDecode((await memory.readRecovery())!) as Map;
      final capture = stored['capture'] as Map;
      if (partial) {
        // A later complete read of the same Suica includes a second system.
        final later = _SuicaReader(withAic: true)
          ..readAt = reader.readAt.add(const Duration(days: 1));
        final next = await _launch(tester, db, reader: later);
        await _read(tester);
        await tester.tap(find.text('保存到卡包'));
        await tester.waitForText('已保存', '保存同卡较新批次');
        await _close(tester, next);
      }
      final restored = await _launch(
        tester,
        db,
        reader: reader,
        memory: memory,
      );
      expect(restored.felicaResult, isNull);
      await checkExpert();
      expect((reader.scans, reader.exchanges), before);
      expect(restored.recoveredCapture!.frames, capture['frames']);
      expect(restored.recoveredCapture!.snapshotJson, capture['snapshotJson']);
      await _close(tester, restored);
    });
  }

  testWidgets('单系统 Suica 恢复时校对摘要身份，保留快照原文和缺失状态', (tester) async {
    tester.useGallerySize(const Size(412, 892));
    final db = testDatabase();
    final memory = ArchiveRecovery();
    final reader = _SuicaReader();
    final first = await _launch(tester, db, reader: reader, memory: memory);
    await _read(tester);
    expect(
      await tester.runAsync(() => first.handleMemoryPressure(true)),
      isTrue,
    );
    await _close(tester, first);
    final original = (await memory.readRecovery())!;
    final before = (reader.scans, reader.exchanges);
    for (final decodedOnly in [false, true]) {
      final state = jsonDecode(original) as Map;
      final capture = state['capture'] as Map;
      if (decodedOnly) {
        capture.remove('pending');
        capture.remove('snapshotJson');
        capture['canSave'] = false;
      } else {
        final decoded = capture['summary']['decoded'] as Map;
        decoded['idm'] = '0909090909090909';
        decoded['stateText'] = '读取失败';
      }
      await memory.writeRecovery(jsonEncode(state));
      final app = await _launch(tester, db, reader: reader, memory: memory);
      await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
      expect(find.text('0102030405060708'), findsOneWidget);
      expect(find.text('0x0003'), findsOneWidget);
      expect(find.text('0909090909090909'), findsNothing);
      expect(find.text('读取失败'), findsNothing);
      expect(find.text('成功'), decodedOnly ? findsOneWidget : findsNothing);
      expect((reader.scans, reader.exchanges), before);
      await _close(tester, app);
    }
  });

  for (final restored in [false, true]) {
    testWidgets('Suica 主卡和 8008 钱包独立显示，透支设置仅切换港币，恢复=$restored', (tester) async {
      tester.useGallerySize(const Size(412, 892));
      final db = testDatabase();
      final memory = ArchiveRecovery();
      var app = await _launch(
        tester,
        db,
        reader: _SuicaReader(octopusIc: 0x043B),
        memory: memory,
      );
      await _read(tester);
      expect(app.pendingCardSave?.balanceFen, 500);
      expect(app.currentOctopusResult?.balanceMinor, 0);
      if (restored) {
        expect(
          await tester.runAsync(() => app.handleMemoryPressure(true)),
          isTrue,
        );
        await _close(tester, app);
        app = await _launch(tester, db, memory: memory);
        expect(app.recoveredCapture, isNotNull);
      }
      await _openOctopusSystem(tester);
      expect(find.text('0101030405060708'), findsWidgets);
      expect(find.text('JP￥500'), findsNothing);
      expect(find.text(r'HK$0.00'), findsOneWidget);
      await app.setIncludeOctopusOverdraft(true);
      await tester.pumpAndSettle();
      expect(find.text(r'HK$35.00'), findsOneWidget);
      expect(find.text(r'HK$0.00'), findsNothing);
      final suica = find.textContaining('FeliCa 0003');
      await tester.ensureVisibleAndSettle(suica);
      await tester.tapAndSettle(suica);
      expect(find.text('JP￥500'), findsOneWidget);
      expect(find.text('Suica 电子货币 · JPY'), findsOneWidget);
      expect(find.text(r'HK$35.00'), findsOneWidget);
      await _close(tester, app);
    });
  }

  for (final (name, fill, missing) in [
    ('全 00', 0, false),
    ('全 FF', 0xFF, false),
    ('前四字节为零但有计数', null, false),
    ('仅另一系统存有填充块', null, true),
  ]) {
    testWidgets('Suica 附属 8008 旧现场核对完整余额块，$name', (tester) async {
      tester.useGallerySize(const Size(412, 892));
      final db = testDatabase();
      final memory = ArchiveRecovery();
      final raw = fill == 0xFF ? 0xFFFFFFFF : 0;
      final reader = _SuicaReader(
        octopusIc: 0x043B,
        octopusBytes: octopusBlock(raw, counter: 1),
      );
      final first = await _launch(tester, db, reader: reader, memory: memory);
      await _read(tester);
      expect(first.currentOctopusResult?.purseValue.raw, raw);
      expect(
        await tester.runAsync(() => first.handleMemoryPressure(true)),
        isTrue,
      );
      await _close(tester, first);
      final stored = jsonDecode((await memory.readRecovery())!) as Map;
      final capture = stored['capture'] as Map;
      final snapshot = jsonDecode(capture['snapshotJson'] as String) as Map;
      expect(snapshot, isNot(contains('octopusPurse')));
      // Old readers marked a complete fill pattern as a successful amount.
      // Preserve that frozen interpretation, varying only the block evidence.
      for (final systems in [
        snapshot['felicaSystems'],
        capture['summary']['decoded']['systemResults'],
      ]) {
        final system = systems['8008'] as Map;
        final block = (system['rawBlocks'] as List).single;
        expect(block['label'], '0117 / 0');
        if (missing) {
          system.remove('rawBlocks');
          systems['0003']['rawBlocks'] = [
            {'label': '0117 / 0', 'bytes': List.filled(16, 0)},
          ];
        } else if (fill != null) {
          block['bytes'] = List.filled(16, fill);
        }
      }
      capture['snapshotJson'] = jsonEncode(snapshot);
      await memory.writeRecovery(jsonEncode(stored));
      final before = (reader.scans, reader.exchanges);
      final restored = await _launch(
        tester,
        db,
        reader: reader,
        memory: memory,
      );
      await _openOctopusSystem(tester);
      for (final include in [false, true]) {
        await restored.setIncludeOctopusOverdraft(include);
        await tester.pumpAndSettle();
        if (fill == null) {
          expect(
            find.text(include ? r'HK$0.00' : r'HK$-35.00'),
            findsOneWidget,
          );
        } else {
          expect(find.text('港币余额未读取'), findsOneWidget);
          expect(find.textContaining(r'HK$'), findsNothing);
        }
      }
      expect((reader.scans, reader.exchanges), before);
      expect(restored.recoveredCapture!.snapshotJson, capture['snapshotJson']);
      await _close(tester, restored);
    });
  }

  for (final denied in [false, true]) {
    testWidgets('Suica 附属 8008 卡类未知或钱包拒读仍保留港币状态，拒读=$denied', (tester) async {
      tester.useGallerySize(const Size(412, 892));
      final app = await _launch(
        tester,
        testDatabase(),
        reader: _SuicaReader(octopusIc: 0, denyPurse: denied),
      );
      await _read(tester);
      await _openOctopusSystem(tester);
      final status = denied ? '余额块拒绝读取' : '卡类未确认';
      expect(find.textContaining(status), findsWidgets);
      expect(find.text('JP￥500'), findsNothing);
      await app.setIncludeOctopusOverdraft(true);
      await tester.pumpAndSettle();
      expect(find.text(r'HK$35.00'), denied ? findsNothing : findsOneWidget);
      if (denied) expect(find.textContaining(status), findsWidgets);
      await _close(tester, app);
    });
  }

  testWidgets('Suica 恢复时附属 8008 的 IDm 冲突或缺少钱包时不借用金额', (tester) async {
    tester.useGallerySize(const Size(412, 892));
    final db = testDatabase();
    final memory = ArchiveRecovery();
    final first = await _launch(
      tester,
      db,
      reader: _SuicaReader(octopusIc: 0x043B),
      memory: memory,
    );
    await _read(tester);
    expect(
      await tester.runAsync(() => first.handleMemoryPressure(true)),
      isTrue,
    );
    await _close(tester, first);
    final original = (await memory.readRecovery())!;
    for (final missing in [false, true]) {
      final stored = jsonDecode(original) as Map;
      final capture = stored['capture'] as Map;
      final snapshot = jsonDecode(capture['snapshotJson'] as String) as Map;
      final system = snapshot['felicaSystems']['8008'] as Map;
      if (missing) {
        system.remove('wallets');
      } else {
        system['idm'] = '0101090909090909';
      }
      capture['snapshotJson'] = jsonEncode(snapshot);
      await memory.writeRecovery(jsonEncode(stored));
      final app = await _launch(tester, db, memory: memory);
      await app.setIncludeOctopusOverdraft(true);
      await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
      final header = find.textContaining('FeliCa 8008');
      await tester.ensureVisibleAndSettle(header);
      await tester.tapAndSettle(header);
      expect(find.text('八达通钱包 · HKD'), missing ? findsNothing : findsOneWidget);
      if (!missing) expect(find.text('港币余额未读取'), findsOneWidget);
      expect(find.text('JP￥500'), findsNothing);
      expect(find.textContaining(r'HK$'), findsNothing);
      await _close(tester, app);
    }
  });

  for (final withAic in [false, true]) {
    testWidgets('Suica 主系统保留钱包，仅在 88B4 专家分组展示附属码，含 AIC=$withAic', (
      tester,
    ) async {
      tester.useGallerySize(const Size(412, 892));
      final reader = _SuicaReader(withAic: withAic);
      final app = await _launch(tester, testDatabase(), reader: reader);
      await _read(tester);
      expect(app.felicaResult?.cardProductType, FelicaCardType.suica);
      expect(app.pendingCardSave?.balanceFen, 500);
      expect(find.text(grouped), findsNothing);
      expect(find.text(copy), findsNothing);
      expect(reader.commands, hasLength(withAic ? 3 : 0));
      await tester.tapAndSettle(find.byKey(const ValueKey('nav-expert')));
      expect(find.text('交通数据解析'), findsOneWidget);
      final header = find.textContaining('FeliCa 88B4');
      if (withAic) {
        await tester.ensureVisibleAndSettle(header);
        await tester.tapAndSettle(header);
        expect(find.text('Aime'), findsOneWidget);
        expect(find.text(grouped), findsOneWidget);
        expect(find.text(copy), findsOneWidget);
      } else {
        expect(header, findsNothing);
        expect(find.text(copy), findsNothing);
      }
      await _close(tester, app);
    });
  }

  for (final (dfc, block) in [
    (0x78, null),
    (0x79, amusementIcSamples.first.encrypted),
    (0xFFFF, null),
  ]) {
    testWidgets('未知或读不完整的 88B4 不显示或复制未经确认的号码 $dfc', (tester) async {
      tester.useGallerySize(const Size(412, 892));
      final reader = _Reader(dfc, block);
      final app = await _launch(tester, testDatabase(), reader: reader);
      await _read(tester);
      expect(app.pendingCardSave, isNull);
      expect(find.text(copy), findsNothing);
      expect(find.text(grouped), findsNothing);
      expect(find.text('012E3A4B5C6D7E8F'), findsNothing);
      expect(find.text('保存到卡包'), findsNothing);
      if (dfc == 0xFFFF) {
        expect(reader.commands, hasLength(2));
        expect(find.textContaining('Amusement IC'), findsNothing);
        expect(find.textContaining('Aime'), findsNothing);
      } else {
        expect(
          find.textContaining(dfc == 0x78 ? 'Aime' : 'NESiCA'),
          findsWidgets,
        );
        expect(find.text('未读取'), findsOneWidget);
        expect(find.textContaining('部分读取'), findsOneWidget);
      }
      await _close(tester, app);
    });
  }
}
