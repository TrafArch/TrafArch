import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'nfc_models.dart';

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
    return await const MethodChannel('transit_card_analyzer/nfc')
        .invokeMethod<bool>('getFelicaReaderSupport');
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
  Future<NfcScanResult> waitForTag(String sessionId, {bool silentRetry = false});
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

  static const _channel = MethodChannel('transit_card_analyzer/nfc');

  const MethodChannelNfcChannel();

  @override
  Future<NfcScanResult?> scanSession(String sessionId) async {
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>('scanOnce', {
      'sessionId': sessionId,
    });
    return raw == null ? null : NfcScanResult.fromMap(raw);
  }

  @override
  Future<void> closeSession(String sessionId) async {
    await _channel
        .invokeMethod('stopScan', {'sessionId': sessionId})
        .timeout(const Duration(seconds: 12));
  }

  @override
  Future<List<int>> exchangeSession(String sessionId, List<int> apdu) async {
    final raw = await _channel.invokeMethod<List<dynamic>>('transceive', {
      'sessionId': sessionId,
      'apdu': apdu.toList(),
    });
    return raw?.map((e) => (e as num).toInt() & 0xFF).toList() ?? const [];
  }

  @override
  Future<NfcScanResult?> scanOnce() async {
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>('scanOnce');
    return raw == null ? null : NfcScanResult.fromMap(raw);
  }

  @override
  Future<void> stopScan() async {
    // Native reports failed retirement after ten seconds. The fallback must
    // exceed that deadline and propagate failure instead of pretending success.
    await _channel
        .invokeMethod('stopScan')
        .timeout(const Duration(seconds: 12));
  }

  @override
  Future<List<int>> transceive(List<int> apdu) async {
    // 保留普通 List<int> 的旧调用格式；原生同时支持 ByteArray。
    final raw = await _channel.invokeMethod<List<dynamic>>(
      'transceive',
      apdu is Uint8List ? apdu.toList() : apdu,
    );
    // 兼容两种原生返回形态：ByteArray（Uint8List，0~255）或 List<Byte>（-128~127）。
    // 统一 & 0xFF 归一化为无符号字节，防止 SW1SW2 判断与解析出错。
    return raw?.map((e) => (e as num).toInt() & 0xFF).toList() ?? const [];
  }
}
