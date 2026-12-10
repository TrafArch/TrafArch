import 'dart:async';

import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:transit_card_analyzer/features/qr/domain/qr_barcode_payload.dart';

import 'dart:convert';

import 'dart:io';

import 'support/published_reference_fixture.dart';

import 'package:flutter/material.dart';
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
    final sample = _sampleQr();
    final transit = Barcode(rawValue: latin1.decode(sample));
    const link = Barcode(rawValue: 'https://example.org/');
    const broken = Barcode(rawValue: 'invalid');
    expect(qrPayloadOfBarcodes([link, transit]), sample);
    expect(qrPayloadOfBarcodes([transit, link]), sample);
    expect(qrPayloadOfBarcodes([link, broken]), latin1.encode(link.rawValue!));
  });

  group('JT/T 1179 二维码解析与展示扩展', () {
    test('成功二维码及证书按两个解析器保存全部字段', () async {
      final logger = AppLogger(store: MemoryLogStore())..enabled = true;
      final app = AppDependencies(
        database: testDatabase(),
        settingsStore: MemorySettingsStore(),
        logger: logger,
      );
      addTearDown(app.dispose);
      expect(app.parseQrBytes(_sampleQr()), isTrue);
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
      final sample = _sampleQr();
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
      final sample = _sampleQr();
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
      final data = JtT1179QrParser.parse(_sampleQr());
      expect(data.issuerIdText, '01283910');
      expect(data.paymentAccountDigits, '6225880123456789');
    });
  });

  group('AppDependencies 二维码状态', () {
    test('parseQrBytes 成功：保存结果并清空错误', () {
      final app = _newApp();
      expect(app.hasQrData, isFalse);

      expect(app.parseQrBytes(_sampleQr()), isTrue);
      expect(app.hasQrData, isTrue);
      expect(app.qrError, isNull);
      expect(app.qrRaw!.length, 335);
    });

    test('parseQrText：HEX 与 Base64 均可解析', () {
      final hexApp = _newApp();
      expect(hexApp.parseQrText(_hexOf(_sampleQr())), isTrue);
      expect(hexApp.qrData!.issuerIdText, '01283910');

      final base64App = _newApp();
      expect(base64App.parseQrText(base64.encode(_sampleQr())), isTrue);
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
      final broken = _sampleQr().sublist(0, 100);
      expect(app.parseQrBytes(broken), isFalse);
      expect(app.hasQrData, isFalse);
      expect(app.qrRaw!.length, 100);
      expect(app.qrError, contains('二维码'));
    });

    for (final action in ['cancel', 'replace', 'clear']) {
      test('冷启动期间二维码操作保留最终选择 $action', () async {
        final memory = _DelayedQrRestore()
          ..text = RecoveryState(
            savedAt: DateTime.now(),
            tab: 0,
            route: '/qr',
            qrBytes: _sampleQr(),
          ).encode();
        final app = _newApp(memory: memory);
        final restore = app.init();
        await memory.readStarted.future;
        final replacement = _sampleQr()..[131] = 0x42;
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
          'cancel' => _sampleQr(),
          'replace' => replacement,
          _ => null,
        });
      });
    }

    for (final asText in [false, true]) {
      test('更换乘车码后冷启动恢复新码并保留其他现场字段 asText=$asText', () async {
        final memory = _QrMemory()..release.complete();
        final app = _newApp(memory: memory);
        await app.init();
        app.recoveryRoute = '/qr';
        final old = _sampleQr();
        expect(app.parseQrBytes(old), isTrue);
        expect(await app.handleMemoryPressure(true), isTrue);
        final saved = jsonDecode(memory.text!) as Map<String, dynamic>;
        saved['futureField'] = '保留';
        memory.text = jsonEncode(saved);
        final replacement = _sampleQr()..[120] = 0x42;
        await app.runQrAcquisition((_) async {
          expect(
            asText
                ? app.parseQrText(_hexOf(replacement))
                : app.parseQrBytes(replacement),
            isTrue,
          );
        });
        expect(jsonDecode(memory.text!), {...saved, 'qrBytes': replacement});
        final restarted = _newApp(memory: memory);
        await restarted.init();
        expect(restarted.qrRaw, replacement);
        expect(restarted.recoveryRoute, '/qr');
      });
    }

    test('更新恢复现场失败仍可查看新码，重新采集可重试写入', () async {
      final memory = _QrMemory()..release.complete();
      final app = _newApp(memory: memory);
      await app.init();
      final original = _sampleQr();
      expect(app.parseQrBytes(original), isTrue);
      expect(await app.handleMemoryPressure(true), isTrue);
      final replacement = _sampleQr()..[120] = 0x42;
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
        expect(app.parseQrBytes(_sampleQr()), isTrue);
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

    test('现场写入失败时保留乘车码以便重试，重试只清除二维码', () async {
      final memory = _QrMemory()..release.complete();
      final app = _newApp(memory: memory);
      await app.init();
      expect(app.parseQrBytes(_sampleQr()), isTrue);
      expect(await app.handleMemoryPressure(true), isTrue);
      final saved = jsonDecode(memory.text!) as Map<String, dynamic>;
      saved['futureField'] = {'keep': true};
      memory.text = jsonEncode(saved);
      memory.failWrite = true;
      expect(await app.clearQr(), isFalse);
      expect(app.qrRaw, _sampleQr());
      memory.failWrite = false;
      expect(await app.clearQr(), isTrue);
      expect(jsonDecode(memory.text!), {...saved, 'qrBytes': null});
    });

    test('clearQr：清空全部二维码状态', () {
      final app = _newApp();
      expect(app.parseQrBytes(_sampleQr()), isTrue);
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

  @override
  Future<String?> readRecovery() async => text;

  @override
  Future<void> clearRecovery() async => text = null;

  @override
  Future<void> writeRecovery(String content) async {
    if (!entered.isCompleted) entered.complete();
    await release.future;
    if (failWrite) throw StateError('recovery write failed');
    text = content;
  }
}

AppDependencies _newApp({NfcChannel? channel, MemoryPlatform? memory}) {
  final app = AppDependencies(
    database: testDatabase(),
    channel: channel ?? _NoopNfcChannel(),
    memoryPlatform: memory,
    logger: AppLogger(store: MemoryLogStore()),
    bundle: _FakeBundle(_assets),
    settingsStore: MemorySettingsStore(),
  );
  addTearDown(app.dispose);
  return app;
}

String _hexOf(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// JT/T 1179 表 18 证书样例（117 字节）：发卡机构 cn8 '01283910' ·
/// 失效 2030-12 · 序列号 010203 · SM2 公钥与签名字节占位（不解析）。
List<int> _sampleCertificate() => [
  0x24, // 记录头
  0x01, 0x01, 0x00, 0x00, // 服务标识（交通电子现金）
  0x01, // 中心 CA 公钥索引
  0x12, // 证书格式
  0x01, 0x28, 0x39, 0x10, // 发卡机构标识 BCD '01283910'
  0x12, 0x30, // 失效日期 MMYY：2030-12
  0x01, 0x02, 0x03, // 证书序列号
  0x04, // 公钥签名算法（SM2）
  0x04, // 公钥加密算法（保留）
  0x00, // 公钥参数标识
  0x21, // 公钥长度（33 字节）
  0x02, ...List.filled(32, 0x22), // 发卡机构公钥
  ...List.filled(64, 0x33), // 数字签名
];

/// JT/T 1179 表 2 二维码样例（335 字节）：
/// 支付账户号 Cn '6225880123456789'（右补 FF）· 用户账户号 ASCII
/// '1380013800' · 单次消费上限 2000 分 · 生成时间 1700000000 · 有效 300 秒。
List<int> _sampleQr() {
  final body = <int>[
    ..._sampleCertificate(), // 3. 发卡机构公钥证书
    0x62, 0x25, 0x88, 0x01, 0x23, 0x45, 0x67, 0x89, // 4. 支付账户号
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    ...'1380013800'.codeUnits, // 5. 用户账户号（ASCII）
    ...'SHML'.codeUnits, // 6. 发卡机构代码
    ...'UNIO'.codeUnits, // 7. 发码平台代码
    0x01, // 8. 用户账户类型
    0x00, 0x07, 0xD0, // 9. 单次消费金额上限 2000 分
    0x02, ...List.filled(32, 0x11), // 10. 支付账户用户公钥
    0x77, 0x35, 0x94, 0x00, // 11. 授权过期时间 2000000000
    0x01, 0x2C, // 12. 二维码有效时间 300 秒
    0x03, // 13. 发卡机构自定义域长度
    0xAA, 0xBB, 0xCC, // 14. 发卡机构自定义域
    0x15, ...List.filled(64, 0x44), // 15. 发卡机构授权签名
    0x65, 0x53, 0xF1, 0x00, // 16. 生成时间 1700000000
    0x15, ...List.filled(64, 0x55), // 17. 支付账户用户私钥签名
  ];
  return [0x80, (body.length >> 8) & 0xFF, body.length & 0xFF, ...body];
}

/// 最小知识库资产：卡前缀库条目（issuer 01283910 → 福路通·榕城通 / 福州市）。
final Map<String, String> _assets = {
  'assets/data/tunion_issuer_fingerprints.json': jsonEncode({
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
  'assets/data/tunion_terminal_rules.json': jsonEncode({'rules': []}),
  'assets/data/tunion_card_prefixes.json': jsonEncode({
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

/// 假资产包：按 Key 返回预置 JSON 字符串。
class _FakeBundle extends CachingAssetBundle {
  final Map<String, String> _texts;
  _FakeBundle(this._texts);
  late final _published = publishTuFixture(null, _texts);

  @override
  Future<ByteData> load(String key) async {
    final published = _published[key];
    if (published != null) return ByteData.sublistView(published);
    final text = _texts[key];
    if (text == null) throw FlutterError('资产不存在：$key');
    return ByteData.view(Uint8List.fromList(utf8.encode(text)).buffer);
  }
}

/// 空操作 NFC 通道：仅承载 AppDependencies 构造，测试中不触发扫描。
class _NoopNfcChannel implements NfcChannel {
  @override
  Future<NfcScanResult?> scanOnce() async => null;

  @override
  Future<void> stopScan() async {}

  @override
  Future<List<int>> transceive(List<int> apdu) async => const [0x6A, 0x82];
}
