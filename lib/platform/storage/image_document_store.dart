import 'package:flutter/services.dart';

import 'document_channel.dart' as documents;

/// Exports a PNG through the system document picker or share sheet.
abstract class ImageDocumentStore {
  static const maxBytes = 32 * 1024 * 1024;

  /// Returns the saved display name, or null when the user cancels.
  Future<String?> savePng(String fileName, Uint8List bytes);

  /// Completes when the chooser opens, not when the image is sent.
  Future<void> sharePng(String fileName, Uint8List bytes);
}

class MethodChannelImageDocumentStore implements ImageDocumentStore {
  const MethodChannelImageDocumentStore();

  @override
  Future<String?> savePng(String fileName, Uint8List bytes) async {
    final result = await _export('savePng', fileName, bytes);
    return documents.savedName(result);
  }

  @override
  Future<void> sharePng(String fileName, Uint8List bytes) async {
    await _export('sharePng', fileName, bytes);
  }

  Future<Object?> _export(
    String method,
    String fileName,
    Uint8List bytes,
  ) async {
    documents.checkName(fileName, 'png');
    if (bytes.isEmpty || bytes.length > ImageDocumentStore.maxBytes) {
      throw PlatformException(
        code: 'DOCUMENT_TOO_LARGE',
        message: '图片不得大于 32 MiB。',
      );
    }
    return documents.channel.invokeMethod<Object?>(method, {
      'fileName': fileName,
      'bytes': bytes,
    });
  }
}
