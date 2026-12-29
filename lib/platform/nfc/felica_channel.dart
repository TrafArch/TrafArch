library;

import 'nfc_service.dart';

/// NFC-F（FeliCa）原始帧通道：发送完整帧（含 LEN），返回完整响应帧。
///
/// 与 [NfcChannel] 共用原生 NFC 连接（同一条 MethodChannel），
/// 仅新增 FeliCa 帧收发方法；连接关闭仍由 stopScan 统一处理。
abstract class FelicaChannel {
  Future<List<int>> transceive(List<int> frame);
}

/// 原生（Android MethodChannel）实现。
abstract interface class SessionFelicaChannel implements FelicaChannel {
  Future<List<int>> exchangeSession(String sessionId, List<int> frame);
}

class MethodChannelFelicaChannel
    implements FelicaChannel, SessionFelicaChannel {
  const MethodChannelFelicaChannel();

  @override
  Future<List<int>> exchangeSession(String sessionId, List<int> frame) =>
      exchangeNfcBytes(frame, sessionId: sessionId, felica: true);

  @override
  Future<List<int>> transceive(List<int> frame) =>
      exchangeNfcBytes(frame, felica: true);
}
