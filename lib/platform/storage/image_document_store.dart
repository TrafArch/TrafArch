import 'dart:async';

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

/// Stores that can withdraw an in-flight share before handing it to the OS.
abstract interface class CancellableImageDocumentStore
    implements ImageDocumentStore {
  @override
  Future<void> sharePng(
    String fileName,
    Uint8List bytes, {
    Future<void>? cancelled,
  });
}

class MethodChannelImageDocumentStore implements CancellableImageDocumentStore {
  const MethodChannelImageDocumentStore();

  static int _nextShare = 0;

  @override
  Future<String?> savePng(String fileName, Uint8List bytes) async {
    final result = await _export('savePng', fileName, bytes);
    return documents.savedName(result);
  }

  @override
  Future<void> sharePng(
    String fileName,
    Uint8List bytes, {
    Future<void>? cancelled,
  }) async {
    if (cancelled == null) {
      await _export('sharePng', fileName, bytes);
      return;
    }
    final id = (++_nextShare).toString();
    var finished = false;
    unawaited(
      cancelled.then((_) async {
        if (finished) return;
        try {
          await documents.channel.invokeMethod<bool>('cancelSharePng', {
            'shareId': id,
          });
        } on MissingPluginException {
          // Older handlers do not support cancelling a pending share.
        } on PlatformException {
          // The engine may have already released the document handler.
        }
      }),
    );
    try {
      await _export('sharePng', fileName, bytes, shareId: id);
    } finally {
      finished = true;
    }
  }

  Future<Object?> _export(
    String method,
    String fileName,
    Uint8List bytes, {
    String? shareId,
  }) async {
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
      'shareId': ?shareId,
    });
  }
}
