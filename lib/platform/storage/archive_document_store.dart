import 'dart:convert';

import 'package:flutter/services.dart';

import 'document_channel.dart' as documents;

/// A user-selected document. Its data is validated by the archive feature.
class PickedArchiveDocument {
  const PickedArchiveDocument({required this.name, required this.content});
  final String name;
  final String content;
}

abstract class ArchiveDocumentStore {
  static const maxBytes = 32 * 1024 * 1024;

  /// Cancellation is not a failure and returns null.
  Future<PickedArchiveDocument?> openJson();

  /// Ask the user where to save a JSON file. Returns its display name, or null
  /// when cancelled; a failed write must throw rather than return a name.
  Future<String?> saveJson(String fileName, String content);
}

class PickedArchiveFile {
  const PickedArchiveFile(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

abstract interface class ArchiveFilePicker {
  Future<PickedArchiveFile?> openImport();
}

class MethodChannelArchiveDocumentStore
    implements ArchiveDocumentStore, ArchiveFilePicker {
  const MethodChannelArchiveDocumentStore();

  @override
  Future<PickedArchiveFile?> openImport() async {
    final item = await documents.channel.invokeMethod<Object?>('openImport');
    if (item == null) return null;
    if (item case {'name': final String name, 'bytes': final Uint8List bytes}) {
      return PickedArchiveFile(name, bytes);
    }
    throw const FormatException('无法读取所选备份文件');
  }

  @override
  Future<PickedArchiveDocument?> openJson() async {
    final result = await documents.channel.invokeMethod<Object?>('openJson');
    if (result == null) return null;
    if (result case {'name': final String name, 'content': final String content}
        when name.trim().isNotEmpty) {
      _checkSize(content);
      return PickedArchiveDocument(name: name, content: content);
    }
    throw PlatformException(
      code: 'DOCUMENT_READ_FAILED',
      message: '未能取得所选文件的内容，请重新选择。',
    );
  }

  @override
  Future<String?> saveJson(String fileName, String content) async {
    documents.checkName(fileName, 'json');
    _checkSize(content);
    final result = await documents.channel.invokeMethod<Object?>('saveJson', {
      'fileName': fileName,
      'content': content,
    });
    return documents.savedName(result);
  }

  void _checkSize(String content) {
    if (content.length > ArchiveDocumentStore.maxBytes ||
        utf8.encode(content).length > ArchiveDocumentStore.maxBytes) {
      throw PlatformException(
        code: 'DOCUMENT_TOO_LARGE',
        message: 'JSON 文件不得大于 32 MiB，请分卡导出。',
      );
    }
  }
}
