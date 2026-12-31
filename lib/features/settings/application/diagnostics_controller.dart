import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';

import '../../../platform/storage/app_logger.dart';
import '../../../platform/storage/log_exporter.dart';
import '../../../shared/application/owned_notifier.dart';
import '../../../shared/diagnostics/diagnostic_event.dart';
import 'diagnostic_export.dart';

typedef LogExportResult = ({bool failed, String message});

class DiagnosticsController extends OwnedNotifier {
  DiagnosticsController(this._logger, this._logExporter) {
    _logger.addListener(notifyListeners);
  }
  final AppLogger _logger;
  final LogExporter _logExporter;
  bool _exportingLog = false;
  String? _logExportMessage;
  bool _logExportFailed = false;
  bool get exportingLog => _exportingLog;
  String? get logExportMessage => _logExportMessage;
  bool get logExportFailed => _logExportFailed;
  String? get storageIssue => _logger.storageIssue;
  Stream<DiagnosticCleanup> get cleanupResults => _logger.cleanupResults;
  bool isRecording(String id) => _logger.isRecording(id);
  Future<List<DiagnosticSession>> sessions({Set<String>? ids}) async =>
      (await _logger.readSessions(
        ids: ids,
        includeUnreadable: true,
      )).where((session) => session.visibleInManager).toList();
  Future<void> deleteSessions(Set<String> ids) => _logger.deleteSessions(ids);

  LogExportResult _result(String message, {bool failed = false}) {
    _logExportFailed = failed;
    _logExportMessage = message;
    return (failed: failed, message: message);
  }

  // Return this request's outcome before listeners can start another export.
  Future<LogExportResult?> exportLog({
    Set<String>? sessionIds,
    void Function(List<DiagnosticSession>)? onInvalidSelection,
  }) async {
    if (_exportingLog || disposed) return null;
    final requestedIds = sessionIds == null ? null : Set<String>.of(sessionIds);
    _exportingLog = true;
    _logExportMessage = null;
    _logExportFailed = false;
    notifyListeners();

    var reading = true;
    try {
      final now = DateTime.now();
      // Snapshot inside the serial file queue; new events cannot move its end.
      // The manager can display unreadable rows from this exact snapshot.
      // Other callers still get strict reads. Never encode a placeholder.
      var selected = await _logger.readSessions(
        ids: requestedIds,
        includeUnreadable: requestedIds != null && onInvalidSelection != null,
      );
      reading = false;
      selected = selected.where((session) => session.visibleInManager).toList();
      if (disposed) return null;
      if (requestedIds == null && selected.isNotEmpty) {
        selected = [selected.first];
      }
      String? selectionError;
      if (requestedIds != null && selected.length != requestedIds.length) {
        selectionError = '所选日志已被清理，请重新选择。';
      } else if (selected.any((session) => session.readFailed)) {
        selectionError = '导出失败，请重试读取或取消勾选不可读的日志。';
      } else if (selected.any((session) => !session.hasExportContent)) {
        selectionError = '所选日志中有未保存内容的会话，请取消勾选后重试。';
      }
      if (selectionError != null) {
        onInvalidSelection?.call(selected);
        return _result(selectionError, failed: true);
      }
      final bytes = selected.fold<int>(
        0,
        (size, session) => size + session.bytes,
      );
      final content = bytes >= 64 * 1024
          ? await compute(_encodeSessions, (selected, now))
          : buildFullDiagnostics(selected, now);
      if (disposed) return null;
      final path = await _logExporter.saveToDownloads(
        'transit_card_log_${_fileStamp(now)}.json',
        content,
      );
      return _result('已导出到下载目录：$path');
    } catch (error) {
      // Native messages and filesystem exceptions can include private paths
      // or fragments of the diagnostic data. Only expose known outcomes.
      final message = reading
          ? '导出失败，无法读取所选日志，请稍后重试。'
          : switch (error) {
              PlatformException(code: 'PERMISSION_DENIED') =>
                '未授予存储权限，无法导出到下载目录。',
              PlatformException(code: 'EXPORT_IN_PROGRESS') =>
                '已有导出正在等待存储权限，请稍后重试。',
              PlatformException(code: 'EXPORT_CANCELLED') => '日志导出已取消。',
              _ => '导出失败，请稍后重试。',
            };
      return _result(message, failed: true);
    } finally {
      _exportingLog = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _logger.removeListener(notifyListeners);
    super.dispose();
  }

  /// 导出文件名时间戳：yyyyMMdd_HHmmss。
  static String _fileStamp(DateTime t) {
    String pad2(int v) => v.toString().padLeft(2, '0');
    return '${t.year}${pad2(t.month)}${pad2(t.day)}_'
        '${pad2(t.hour)}${pad2(t.minute)}${pad2(t.second)}';
  }
}

String _encodeSessions((List<DiagnosticSession>, DateTime) input) =>
    buildFullDiagnostics(input.$1, input.$2);
