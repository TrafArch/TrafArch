import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'nfc_models.dart';

const _nfc = MethodChannel('transit_card_analyzer/nfc');

enum NfcAdapterState { enabled, disabled, unavailable }

bool supportsForegroundReading(NfcChannel channel) =>
    channel is ForegroundNfcChannel &&
    (channel is! MethodChannelNfcChannel || Platform.isAndroid);

Stream<NfcAdapterState> watchNfcAdapterState() {
  if (!Platform.isAndroid) return const Stream.empty();
  const channel = EventChannel('transit_card_analyzer/nfc_status');
  return channel.receiveBroadcastStream().map(
    (event) => NfcAdapterState.values.byName(event as String),
  );
}

/// Advertised NFC-F reader capability, independent of NFC power.
/// Null means the platform could not establish support.
Future<bool?> getFelicaReaderSupport({bool? isAndroid}) async {
  if (!(isAndroid ?? Platform.isAndroid)) return null;
  try {
    return await _nfc.invokeMethod<bool>('getFelicaReaderSupport');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// NFC 硬件通道层（原 NfcService 拆分后的纯通道，无任何业务状态）。
///
/// 仅负责：发起扫描 / 停止扫描 / 收发 APDU。
/// 会话世代管理由 ScanController 持有，解析编排由 CardReadCoordinator 负责，
/// 本接口便于在测试中注入假通道（FakeChannel）驱动完整解析管道。
abstract class NfcChannel {
  /// 扫描一次标签；未发现标签返回 null；
  /// 原生错误以 PlatformException 抛出（NFC_DISABLED / NFC_STOPPED 等）。
  Future<NfcScanResult?> scanOnce();

  /// 停止扫描并释放原生连接。
  Future<void> stopScan();

  /// 发送 APDU 并返回响应（含 SW1SW2），失败以 PlatformException 抛出。
  Future<List<int>> transceive(List<int> apdu);
}

/// 原生（Android MethodChannel）通道实现。
abstract interface class SessionNfcChannel implements NfcChannel {
  Future<NfcScanResult?> scanSession(String sessionId);
  Future<void> closeSession(String sessionId);
  Future<List<int>> exchangeSession(String sessionId, List<int> apdu);
}

/// Directional discovery of a second RF interface during one logical read.
abstract interface class NfcProbeChannel implements SessionNfcChannel {
  Future<NfcScanResult?> probeSession(String sessionId, NfcProbeRadio radio);
}

/// Passive discovery owns a normal session, but does not start a logical read
/// (or replace the displayed result) until a tag arrives.
abstract interface class ForegroundNfcChannel implements SessionNfcChannel {
  Future<NfcScanResult> waitForTag(
    String sessionId, {
    bool silentRetry = false,
  });
}

class MethodChannelNfcChannel implements NfcProbeChannel, ForegroundNfcChannel {
  static const _foreground = MethodChannel(
    'transit_card_analyzer/nfc_foreground',
  );

  @override
  Future<NfcScanResult> waitForTag(
    String sessionId, {
    bool silentRetry = false,
  }) async {
    final raw = await _foreground.invokeMapMethod<Object?, Object?>(
      'waitForTag',
      {'sessionId': sessionId, if (silentRetry) 'silentRetry': true},
    );
    if (raw == null) throw PlatformException(code: 'NFC_SCAN_FAILED');
    return NfcScanResult.fromMap(raw);
  }

  static const _probes = MethodChannel('transit_card_analyzer/nfc_probe');

  @override
  Future<NfcScanResult?> probeSession(
    String sessionId,
    NfcProbeRadio radio,
  ) async {
    final raw = await _probes.invokeMapMethod<Object?, Object?>('scanOnce', {
      'sessionId': sessionId,
      'radio': radio.name,
    });
    return raw == null ? null : NfcScanResult.fromMap(raw);
  }

  const MethodChannelNfcChannel();

  @override
  Future<NfcScanResult?> scanSession(String sessionId) => _scan(sessionId);

  @override
  Future<NfcScanResult?> scanOnce() => _scan(null);

  Future<NfcScanResult?> _scan(String? sessionId) async {
    final raw = await _nfc.invokeMethod<Map<dynamic, dynamic>>(
      'scanOnce',
      sessionId == null ? null : {'sessionId': sessionId},
    );
    return raw == null ? null : NfcScanResult.fromMap(raw);
  }

  @override
  Future<void> closeSession(String sessionId) => _stop(sessionId);

  @override
  Future<void> stopScan() => _stop(null);

  Future<void> _stop(String? sessionId) async {
    // Native reports failed retirement after ten seconds. The fallback must
    // exceed that deadline and propagate failure instead of pretending success.
    await _nfc
        .invokeMethod(
          'stopScan',
          sessionId == null ? null : {'sessionId': sessionId},
        )
        .timeout(const Duration(seconds: 12));
  }

  @override
  Future<List<int>> exchangeSession(String sessionId, List<int> apdu) =>
      exchangeNfcBytes(apdu, sessionId: sessionId);

  @override
  Future<List<int>> transceive(List<int> apdu) => exchangeNfcBytes(apdu);
}

/// ISO-DEP 与 NFC-F 共用原生连接，按传输方式保留不同的方法名和会话参数键。
Future<List<int>> exchangeNfcBytes(
  List<int> bytes, {
  String? sessionId,
  bool felica = false,
}) async {
  // 旧调用传普通 List<int>，将 Uint8List 转为 List，避免编码成 ByteArray。
  // 带会话的调用始终复制输入并放入参数表。
  final payload = sessionId == null
      ? (bytes is Uint8List ? bytes.toList() : bytes)
      : {'sessionId': sessionId, (felica ? 'frame' : 'apdu'): bytes.toList()};
  final raw = await _nfc.invokeMethod<List<dynamic>>(
    felica ? 'transceiveFelica' : 'transceive',
    payload,
  );
  // 兼容 ByteArray（Uint8List，0~255）与 List<Byte>（-128~127），避免状态字误判。
  return raw?.map((e) => (e as num).toInt() & 0xFF).toList() ?? const [];
}
