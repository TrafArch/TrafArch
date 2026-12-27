import 'dart:async';

import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:transit_card_analyzer/features/qr/domain/qr_barcode_payload.dart';

import 'dart:convert';

import 'dart:io';

import 'package:transit_card_analyzer/features/reference_data/data/reference_package.dart';

import 'support/published_reference_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/platform/storage/settings_store.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';
import 'package:transit_card_analyzer/features/qr/application/qr_acquisition.dart';
import 'package:transit_card_analyzer/features/qr/presentation/jt_t1179_qr_display.dart';
import 'package:transit_card_analyzer/protocols/transit/qr/jt_t1179_qr_parser.dart';
import 'package:transit_card_analyzer/app/app_dependencies.dart';
import 'package:transit_card_analyzer/features/settings/application/diagnostic_export.dart';
import 'package:transit_card_analyzer/platform/storage/app_logger.dart';

import 'package:transit_card_analyzer/features/recovery/recovery_state.dart';
import 'package:transit_card_analyzer/platform/memory/memory_platform.dart';

import 'support/test_database.dart';
import 'support/jt_t1179_sample.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory referenceDirectory;
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  setUpAll(() {
    referenceDirectory = Directory.systemTemp.createTempSync(
      'trafarch-qr-reference-',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
          if (call.method == 'getApplicationSupportDirectory') {
            return referenceDirectory.path;
          }
          throw MissingPluginException(call.method);
        });
  });
  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    referenceDirectory.deleteSync(recursive: true);
  });
  test('同一帧优先选可解析的乘车码，全部无效时保留首个原始结果', () {
    final sample = sampleQr();
    final transit = Barcode(rawValue: latin1.decode(sample));
    const link = Barcode(rawValue: 'https://example.org/');
    const broken = Barcode(rawValue: 'invalid');
    expect(qrPayloadOfBarcodes([link, transit]), sample);
    expect(qrPayloadOfBarcodes([transit, link]), sample);
    expect(qrPayloadOfBarcodes([link, broken]), latin1.encode(link.rawValue!));
  });

  group('JT/T 1179 二维码解析与展示扩展', () {
    test('非 BCD 发卡机构不遮蔽其原码、其他证书字段和乘车码金额', () async {
      final logger = AppLogger(store: MemoryLogStore())..enabled = true;
      final app = AppDependencies(
        database: testDatabase(),
        settingsStore: MemorySettingsStore(),
        logger: logger,
      );
      addTearDown(app.dispose);
      expect(app.parseQrBytes(sampleQr()..[10] = 0xfa), isTrue);
      final events = (await app.diagnostics.sessions()).single.events;
      final records = {
        for (final e in events.where((e) => e.type == 'parser_record'))
          e.data['parserId']: e.data['fields'] as Map,
      };
      expect(records['jt_t1179_qr']?['singleConsumptionLimitFen'], 2000);
      final cert = records['jt_t1179_certificate']!;
      expect(cert['issuerId'], isNull);
      expect(cert['issuerIdHex'], 'FA283910');
      expect(cert['serialNumberHex'], '010203');
    });

    test('成功二维码及证书按两个解析器保存全部字段', () async {
      final logger = AppLogger(store: MemoryLogStore())..enabled = true;
      final app = AppDependencies(
        database: testDatabase(),
        settingsStore: MemorySettingsStore(),
        logger: logger,
      );
      addTearDown(app.dispose);
      expect(app.parseQrBytes(sampleQr()), isTrue);
      final session = (await app.diagnostics.sessions()).single;
      expect(session.isQr, isTrue);
      final exported = jsonDecode(
        buildFullDiagnostics([session], DateTime.utc(2026)),
      )['sessions'][0];
      final groups = (exported['parserGroups'] as List).cast<Map>();
      expect(groups.map((g) => g['parserId']), [
        'jt_t1179_qr',
        'jt_t1179_certificate',
      ]);
      final qrFields = (groups.first['fieldGroups'] as List)
          .cast<Map>()
          .singleWhere(
            (g) => g['category'] == 'qrFields',
          )['records'][0]['fields'];
      expect(qrFields['singleConsumptionLimitFen'], 2000);
      expect(qrFields, isNot(contains('issuerCertificate')));
      final certificate = groups.last['fieldGroups'][0]['records'][0]['fields'];
      expect(certificate['issuerId'], '01283910');
      expect(exported['rawJsonl'], session.raw);
    });

    test('样例二维码：表 2 全字段解析正确', () {
      final sample = sampleQr();
      final data = JtT1179QrParser.parse(sample);

      expect(data.raw.length, 335);
      expect(data.versionHex, '0x80');
      expect(data.declaredLength, sample.length - 3);
      expect(data.issuerCertificate.issuerId, '01283910');
      expect(data.issuerCertificate.expiryYear, 2030);
      expect(data.issuerCertificate.expiryMonth, 12);
      expect(data.userAccountNumberText, '1380013800');
      expect(data.issuerCodeText, 'SHML');
      expect(data.platformCodeText, 'UNIO');
      expect(data.userAccountType, 0x01);
      expect(data.singleConsumptionLimitFen, 2000);
      expect(data.qrValiditySeconds, 300);
      expect(
        data.generationTimeUtc,
        DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000, isUtc: true),
      );
      expect(
        data.qrValidUntilUtc,
        data.generationTimeUtc.add(const Duration(seconds: 300)),
      );
    });

    test('签名数据不解析：格式字节取任意值仍可解析', () {
      final sample = sampleQr();
      sample[201] = 0x00; // 第 15 项签名格式字节（原 0x15）
      sample[270] = 0x00; // 第 17 项签名格式字节（原 0x15）
      final data = JtT1179QrParser.parse(sample);
      expect(data.declaredLength, sample.length - 3);
      expect(
        data.generationTimeUtc,
        DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000, isUtc: true),
      );
    });

    test('展示扩展：BCD 发卡机构与 Cn 支付账户号安全解码', () {
      final data = JtT1179QrParser.parse(sampleQr());
      expect(data.issuerIdText, '01283910');
      expect(data.paymentAccountDigits, '6225880123456789');
    });
  });

  group('AppDependencies 二维码状态', () {
    test('parseQrBytes 成功：保存结果并清空错误', () {
      final app = _newApp();
      expect(app.hasQrData, isFalse);

      expect(app.parseQrBytes(sampleQr()), isTrue);
      expect(app.hasQrData, isTrue);
      expect(app.qrError, isNull);
      expect(app.qrRaw!.length, 335);
    });

    test('parseQrText：HEX 与 Base64 均可解析', () {
      final hexApp = _newApp();
      expect(hexApp.parseQrText(_hexOf(sampleQr())), isTrue);
      expect(hexApp.qrData!.issuerIdText, '01283910');

      final base64App = _newApp();
      expect(base64App.parseQrText(base64.encode(sampleQr())), isTrue);
      expect(base64App.qrData!.paymentAccountDigits, '6225880123456789');
    });

    test('parseQrText：无法识别的文本返回 false 并记录错误', () {
      final app = _newApp();
      expect(app.parseQrText('你好，世界'), isFalse);
      expect(app.qrData, isNull);
      expect(app.qrRaw, isNull);
      expect(app.qrError, contains('无法识别'));
    });

    test('parseQrBytes 失败：保留原始字节并记录错误', () {
      final app = _newApp();
      final broken = sampleQr().sublist(0, 100);
      expect(app.parseQrBytes(broken), isFalse);
      expect(app.hasQrData, isFalse);
      expect(app.qrRaw!.length, 100);
      expect(app.qrError, contains('二维码'));
    });

    for (final fail in [false, true]) {
      test('冷启动清理旧现场失败时，换码仍会更新残留现场 写入失败=$fail', () async {
        final memory = _DelayedQrRestore()
          ..failedClears = 2
          ..failReplacement = fail
          ..release.complete();
        final original = RecoveryState(
          savedAt: DateTime.now(),
          tab: 0,
          route: '/qr',
          qrBytes: sampleQr(),
        );
        final saved = jsonDecode(original.encode()) as Map;
        saved['futureField'] = '保留';
        memory.text = jsonEncode(saved);
        final app = _newApp(memory: memory);
        final restore = app.init();
        await memory.readStarted.future;
        final replacement = sampleQr()..[131] = 0x42;
        await app.runQrAcquisition((_) async {
          expect(app.parseQrBytes(replacement), isTrue);
        });
        expect(app.qrRaw, replacement);
        memory.continueRead.complete();
        await restore;
        expect(await app.qrCheckpointSaved, !fail);
        expect(app.qrRaw, replacement);
        if (fail) {
          expect(jsonDecode(memory.text!), saved);
          return;
        }
        expect(jsonDecode(memory.text!), {
          ...saved,
          'qrBytes': replacement,
          'qrCapturedAt': app.qr.capturedAt!.toUtc().toIso8601String(),
        });
        final reopened = _newApp(memory: memory);
        await reopened.init();
        expect(reopened.qrRaw, replacement);
        expect(reopened.recoveryRoute, '/qr');
      });
    }

    for (final action in ['cancel', 'replace', 'clear']) {
      test('冷启动期间二维码操作保留最终选择 $action', () async {
        final memory = _DelayedQrRestore()
          ..text = RecoveryState(
            savedAt: DateTime.now(),
            tab: 0,
            route: '/qr',
            qrBytes: sampleQr(),
          ).encode();
        final app = _newApp(memory: memory);
        final restore = app.init();
        await memory.readStarted.future;
        final replacement = sampleQr()..[131] = 0x42;
        Future<bool>? clearing;
        if (action == 'clear') {
          clearing = app.clearQr();
        } else {
          await app.runQrAcquisition((isCurrent) async {
            final result = await const QrAcquisition().scan(
              openCamera: () async => action == 'cancel' ? null : replacement,
            );
            if (isCurrent() && result is AcquiredQrPayload) {
              app.parseQrBytes(result.bytes);
            }
          });
        }
        memory.continueRead.complete();
        await restore;
        if (clearing != null) expect(await clearing, isTrue);
        expect(app.recoveryRoute, '/qr');
        expect(app.qrRaw, switch (action) {
          'cancel' => sampleQr(),
          'replace' => replacement,
          _ => null,
        });
      });
    }

    for (final cancel in [false, true]) {
      test('保存现场时点击获取乘车码，等待写入后仅执行仍有效的那次请求 cancel=$cancel', () async {
        final memory = _QrMemory();
        final app = _newApp(memory: memory);
        await app.init();
        app.recoveryRoute = '/qr';
        expect(app.parseQrBytes(sampleQr()), isTrue);
        final saving = app.handleMemoryPressure(true);
        await memory.entered.future;
        var calls = 0;
        final next = sampleQr()..[120] = 0x42;
        final acquisition = app.runQrAcquisition((active) async {
          expect(active(), isTrue);
          calls++;
          app.parseQrBytes(next);
        });
        await Future<void>.delayed(Duration.zero);
        expect(calls, 0);
        expect(app.qrAcquiring, isTrue);
        expect(await app.runQrAcquisition((_) async => fail('重复启动')), isFalse);
        final clear = cancel ? app.clearQr() : null;
        memory.release.complete();
        expect(await saving, isTrue);
        if (clear != null) expect(await clear, isTrue);
        expect(await acquisition, !cancel);
        expect(calls, cancel ? 0 : 1);
        expect(app.qrAcquiring, isFalse);
        expect(app.qrRaw, cancel ? null : next);
        expect(
          RecoveryState.decode(memory.text!).qrBytes,
          cancel ? null : next,
        );
      });
    }

    for (final action in ['during', 'after', 'clear']) {
      test('保存现场后应用继续运行，正在采集的乘车码尊重最终选择 $action', () async {
        final memory = _QrMemory();
        final app = _newApp(memory: memory);
        await app.init();
        app.recoveryRoute = '/qr';
        expect(app.parseQrBytes(sampleQr()), isTrue);
        final opened = Completer<void>();
        final camera = Completer<List<int>>();
        final handled = Completer<void>();
        final next = sampleQr()..[120] = 0x42;
        final acquisition = app.runQrAcquisition((isCurrent) async {
          final result = await const QrAcquisition().scan(
            openCamera: () {
              opened.complete();
              return camera.future;
            },
          );
          if (isCurrent() && result is AcquiredQrPayload) {
            app.parseQrBytes(result.bytes);
          }
          handled.complete();
        });
        await opened.future;
        final checkpoint = app.handleMemoryPressure(true);
        await memory.entered.future;
        if (action != 'during') {
          memory.release.complete();
          expect(await checkpoint, isTrue);
        }
        if (action == 'clear') expect(await app.clearQr(), isTrue);
        camera.complete(next);
        await handled.future;
        if (action == 'during') memory.release.complete();
        expect(await checkpoint, isTrue);
        await acquisition;
        final expected = action == 'clear' ? null : next;
        expect(app.qrRaw, expected);
        expect(app.qrAcquiring, isFalse);
        final restored = _newApp(memory: memory);
        await restored.init();
        expect(restored.qrRaw, expected);
        expect(restored.recoveryRoute, '/qr');
      });
    }

    test('保存现场期间新码写入失败，保留当前结果且不确认旧现场已同步', () async {
      final memory = _QrMemory()..failReplacement = true;
      final app = _newApp(memory: memory);
      await app.init();
      final old = sampleQr();
      final next = sampleQr()..[120] = 0x42;
      expect(app.parseQrBytes(old), isTrue);
      final checkpoint = app.handleMemoryPressure(true);
      await memory.entered.future;
      expect(app.parseQrBytes(next), isTrue);
      memory.release.complete();
      expect(await checkpoint, isFalse);
      expect(await app.qrCheckpointSaved, isFalse);
      expect(app.qrRaw, next);
      expect(RecoveryState.decode(memory.text!).qrBytes, old);
    });

    for (final asText in [false, true]) {
      test('更换乘车码后冷启动恢复新码并保留其他现场字段 asText=$asText', () async {
        final memory = _QrMemory()..release.complete();
        final app = _newApp(memory: memory);
        await app.init();
        app.recoveryRoute = '/qr';
        final old = sampleQr();
        expect(app.parseQrBytes(old), isTrue);
        expect(await app.handleMemoryPressure(true), isTrue);
        final saved = jsonDecode(memory.text!) as Map<String, dynamic>;
        saved['futureField'] = '保留';
        memory.text = jsonEncode(saved);
        final replacement = sampleQr()..[120] = 0x42;
        await app.runQrAcquisition((_) async {
          expect(
            asText
                ? app.parseQrText(_hexOf(replacement))
                : app.parseQrBytes(replacement),
            isTrue,
          );
        });
        final capturedAt = app.qr.capturedAt!;
        expect(jsonDecode(memory.text!), {
          ...saved,
          'qrBytes': replacement,
          'qrCapturedAt': capturedAt.toIso8601String(),
        });
        final restarted = _newApp(memory: memory);
        await restarted.init();
        expect(restarted.qrRaw, replacement);
        expect(restarted.qr.capturedAt, capturedAt);
        expect(restarted.recoveryRoute, '/qr');
      });
    }

    test('更新恢复现场失败仍可查看新码，重新采集可重试写入', () async {
      final memory = _QrMemory()..release.complete();
      final app = _newApp(memory: memory);
      await app.init();
      final original = sampleQr();
      expect(app.parseQrBytes(original), isTrue);
      expect(await app.handleMemoryPressure(true), isTrue);
      final replacement = sampleQr()..[120] = 0x42;
      memory.failWrite = true;
      expect(app.parseQrBytes(replacement), isTrue);
      expect(await app.qrCheckpointSaved, isFalse);
      expect(app.qrRaw, replacement);
      expect(RecoveryState.decode(memory.text!).qrBytes, original);
      memory.failWrite = false;
      expect(app.parseQrBytes(replacement), isTrue);
      expect(await app.qrCheckpointSaved, isTrue);
      expect(RecoveryState.decode(memory.text!).qrBytes, replacement);
    });

    for (final duringWrite in [false, true]) {
      test('清除乘车码后冷启动保留现场页面但不会恢复二维码 duringWrite=$duringWrite', () async {
        final memory = _QrMemory();
        final app = _newApp(memory: memory);
        await app.init();
        app.recoveryTab = 3;
        app.recoveryRoute = '/qr';
        expect(app.parseQrBytes(sampleQr()), isTrue);
        final checkpoint = app.handleMemoryPressure(true);
        await memory.entered.future;
        if (!duringWrite) {
          memory.release.complete();
          expect(await checkpoint, isTrue);
        }
        final clear = Future.sync(app.clearQr);
        expect(app.qrRaw, isNull);
        if (duringWrite) memory.release.complete();
        await clear;
        expect(await checkpoint, isTrue);

        final state = RecoveryState.decode(memory.text!);
        expect(state.qrBytes, isNull);
        expect(state.tab, 3);
        expect(state.route, '/qr');
        final restarted = _newApp(memory: memory);
        await restarted.init();
        expect(restarted.hasQrData, isFalse);
        expect(restarted.qrRaw, isNull);
        expect(restarted.recoveryTab, 3);
      });
    }

    for (final fail in [true, false]) {
      test('清除乘车码时保存现场必须等待清除或回滚完成 fail=$fail', () async {
        final memory = _QrMemory()..release.complete();
        final app = _newApp(memory: memory);
        await app.init();
        app.recoveryRoute = '/qr';
        final time = DateTime.utc(2026, 12, 11, 12, 34, 56);
        expect(app.parseQrBytes(sampleQr(), capturedAt: time), isTrue);
        expect(await app.handleMemoryPressure(true), isTrue);
        memory.failNextRead = fail;

        final clear = app.clearQr();
        final checkpoint = app.handleMemoryPressure(true);
        expect(await clear, !fail);
        expect(await checkpoint, isTrue);
        final expected = fail ? sampleQr() : null;
        expect(app.qrRaw, expected);
        expect(RecoveryState.decode(memory.text!).qrBytes, expected);
        final restarted = _newApp(memory: memory);
        await restarted.init();
        expect(restarted.qrRaw, expected);
        expect(restarted.qr.capturedAt, fail ? time : null);
        expect(restarted.recoveryRoute, '/qr');
      });
    }

    test('连续清除同一乘车码失败时只提示一次，原码和获取时间仍可重试', () async {
      final memory = _QrMemory()..release.complete();
      final app = _newApp(memory: memory);
      await app.init();
      final time = DateTime.utc(2026, 12, 12, 8, 30);
      expect(app.parseQrBytes(sampleQr(), capturedAt: time), isTrue);
      expect(await app.handleMemoryPressure(true), isTrue);
      memory.failWrite = true;
      var failures = 0;
      final first = app.clearQr(onFailure: () => failures++);
      final second = app.clearQr(onFailure: () => failures++);
      expect(await Future.wait([first, second]), [false, false]);
      expect(failures, 1);
      expect(app.qrRaw, sampleQr());
      expect(app.qr.capturedAt, time);
      memory.failWrite = false;
      expect(await app.clearQr(), isTrue);
      expect(app.qrRaw, isNull);
      expect(RecoveryState.decode(memory.text!).qrBytes, isNull);
    });

    test('清除期间收到新码后再次清除，失败只恢复新码', () async {
      final memory = _QrMemory()..release.complete();
      final app = _newApp(memory: memory);
      await app.init();
      expect(app.parseQrBytes(sampleQr()), isTrue);
      expect(await app.handleMemoryPressure(true), isTrue);
      memory.failWrite = true;
      var oldFailures = 0;
      var newFailures = 0;
      final first = app.clearQr(onFailure: () => oldFailures++);
      final newer = sampleQr()..[131] = 0x42;
      final time = DateTime.utc(2026, 12, 12, 8, 45);
      expect(app.parseQrBytes(newer, capturedAt: time), isTrue);
      final second = app.clearQr(onFailure: () => newFailures++);
      expect(app.qrRaw, isNull);
      expect(await Future.wait([first, second]), [false, false]);
      expect((oldFailures, newFailures), (0, 1));
      expect(app.qrRaw, newer);
      expect(app.qr.capturedAt, time);
    });

    test('现场写入失败时保留乘车码以便重试，重试只清除二维码', () async {
      final memory = _QrMemory()..release.complete();
      final app = _newApp(memory: memory);
      await app.init();
      expect(app.parseQrBytes(sampleQr()), isTrue);
      expect(await app.handleMemoryPressure(true), isTrue);
      final saved = jsonDecode(memory.text!) as Map<String, dynamic>;
      saved['futureField'] = {'keep': true};
      memory.text = jsonEncode(saved);
      memory.failWrite = true;
      expect(await app.clearQr(), isFalse);
      expect(app.qrRaw, sampleQr());
      memory.failWrite = false;
      expect(await app.clearQr(), isTrue);
      expect(
        jsonDecode(memory.text!),
        {...saved, 'qrBytes': null}..remove('qrCapturedAt'),
      );
    });

    test('clearQr：清空全部二维码状态', () {
      final app = _newApp();
      expect(app.parseQrBytes(sampleQr()), isTrue);
      app.clearQr();
      expect(app.hasQrData, isFalse);
      expect(app.qrRaw, isNull);
      expect(app.qrError, isNull);
    });
  });
}

class _DelayedQrRestore extends _QrMemory {
  final readStarted = Completer<void>();
  final continueRead = Completer<void>();
  int failedClears = 0;

  @override
  Future<void> clearRecovery() async {
    if (failedClears > 0) {
      failedClears--;
      throw PlatformException(code: 'RECOVERY_IO_FAILED');
    }
    await super.clearRecovery();
  }

  @override
  Future<String?> readRecovery() async {
    if (!readStarted.isCompleted) readStarted.complete();
    await continueRead.future;
    return super.readRecovery();
  }
}

class _QrMemory extends NoopMemoryPlatform {
  final entered = Completer<void>();
  final release = Completer<void>();
  String? text;
  bool failWrite = false;
  bool failReplacement = false;
  bool failNextRead = false;

  @override
  Future<String?> readRecovery() async {
    if (failNextRead) {
      failNextRead = false;
      throw StateError('recovery read failed');
    }
    return text;
  }

  @override
  Future<void> clearRecovery() async => text = null;

  @override
  Future<void> writeRecovery(String content) async {
    if (!entered.isCompleted) entered.complete();
    await release.future;
    if (failWrite) throw StateError('recovery write failed');
    if (failReplacement && text != null) throw StateError('replace failed');
    text = content;
  }
}

AppDependencies _newApp({NfcChannel? channel, MemoryPlatform? memory}) {
  final app = AppDependencies(
    database: testDatabase(),
    channel: channel ?? _NoopNfcChannel(),
    memoryPlatform: memory,
    logger: AppLogger(store: MemoryLogStore()),
    bundle: StationPackageBundle(rootBundle, {
      'TU': publishTuFixture(null, _assets),
    }),
    settingsStore: MemorySettingsStore(),
  );
  addTearDown(app.dispose);
  return app;
}

String _hexOf(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// 最小知识库资产：卡前缀库条目（issuer 01283910 → 福路通·榕城通 / 福州市）。
final Map<String, String> _assets = {
  'tunion_issuer_fingerprints': jsonEncode({
    'entries': [
      {
        'issuerId': '1122334455667788',
        'cityCode': '3910',
        'cityName': '福州市',
        'operator': '示例运营方',
        'cardFamily': '测试卡',
      },
    ],
  }),
  'tunion_terminal_rules': jsonEncode({'rules': []}),
  'tunion_card_prefixes': jsonEncode({
    'entries': [
      {
        'prefix': '31050600',
        'issuer': '01283910',
        'cardName': '福路通·榕城通',
        'city': '福州市',
      },
    ],
  }),
};

/// 空操作 NFC 通道：仅承载 AppDependencies 构造，测试中不触发扫描。
class _NoopNfcChannel implements NfcChannel {
  @override
  Future<NfcScanResult?> scanOnce() async => null;

  @override
  Future<void> stopScan() async {}

  @override
  Future<List<int>> transceive(List<int> apdu) async => const [0x6A, 0x82];
}
