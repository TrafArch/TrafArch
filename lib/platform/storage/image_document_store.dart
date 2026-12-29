import 'package:flutter/services.dart';

import 'document_channel.dart' as documents;

/// Saves a user-confirmed PNG through the system document picker.
abstract class ImageDocumentStore {
  static const maxBytes = 32 * 1024 * 1024;

  /// Returns the saved display name, or null when the user cancels.
  Future<String?> savePng(String fileName, Uint8List bytes);
}

class MethodChannelImageDocumentStore implements ImageDocumentStore {
  const MethodChannelImageDocumentStore();

  @override
  Future<String?> savePng(String fileName, Uint8List bytes) async {
    documents.checkName(fileName, 'png');
    if (bytes.isEmpty || bytes.length > ImageDocumentStore.maxBytes) {
      throw PlatformException(
        code: 'DOCUMENT_TOO_LARGE',
        message: '图片不得大于 32 MiB。',
      );
    }
    final result = await documents.channel.invokeMethod<Object?>('savePng', {
      'fileName': fileName,
      'bytes': bytes,
    });
    return documents.savedName(result);
  }
}
