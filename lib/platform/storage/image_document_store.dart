import 'package:flutter/services.dart';

/// Saves a user-confirmed PNG through the system document picker.
abstract class ImageDocumentStore {
  static const maxBytes = 32 * 1024 * 1024;

  /// Returns the saved display name, or null when the user cancels.
  Future<String?> savePng(String fileName, Uint8List bytes);
}

class MethodChannelImageDocumentStore implements ImageDocumentStore {
  const MethodChannelImageDocumentStore();
  static const _channel = MethodChannel(
    'transit_card_analyzer/archive_documents',
  );

  @override
  Future<String?> savePng(String fileName, Uint8List bytes) async {
    if (fileName.trim().isEmpty ||
        fileName.length > 240 ||
        !fileName.toLowerCase().endsWith('.png') ||
        RegExp(r'[\x00-\x1f\\/:*?"<>|]').hasMatch(fileName)) {
      throw ArgumentError.value(fileName, 'fileName', '需要有效的 PNG 文件名');
    }
    if (bytes.isEmpty || bytes.length > ImageDocumentStore.maxBytes) {
      throw PlatformException(
        code: 'DOCUMENT_TOO_LARGE',
        message: '图片不得大于 32 MiB。',
      );
    }
    final result = await _channel.invokeMethod<Object?>('savePng', {
      'fileName': fileName,
      'bytes': bytes,
    });
    if (result == null) return null;
    if (result is! String || result.trim().isEmpty) {
      throw PlatformException(
        code: 'DOCUMENT_WRITE_FAILED',
        message: '未能确认文件已保存，请重试。',
      );
    }
    return result;
  }
}
