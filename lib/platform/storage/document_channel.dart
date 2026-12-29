import 'package:flutter/services.dart';

/// JSON archives and PNG exports share the same Android document picker.
const channel = MethodChannel('transit_card_analyzer/archive_documents');
final _invalidName = RegExp(r'[\x00-\x1f\\/:*?"<>|]');

void checkName(String fileName, String extension) {
  if (fileName.trim().isEmpty ||
      fileName.length > 240 ||
      !fileName.toLowerCase().endsWith('.$extension') ||
      _invalidName.hasMatch(fileName)) {
    throw ArgumentError.value(
      fileName,
      'fileName',
      '需要有效的 ${extension.toUpperCase()} 文件名',
    );
  }
}

String? savedName(Object? result) {
  if (result == null) return null;
  if (result is! String || result.trim().isEmpty) {
    throw PlatformException(
      code: 'DOCUMENT_WRITE_FAILED',
      message: '未能确认文件已保存，请重试。',
    );
  }
  return result;
}
