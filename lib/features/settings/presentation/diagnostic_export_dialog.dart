import 'dart:async';

import 'package:flutter/material.dart';

import '../../../gallery/gallery_feedback.dart';
import '../../../gallery/gallery_popup.dart';

import '../../../app/app_dependencies.dart';
import '../../../platform/storage/app_logger.dart';
import '../../../shared/diagnostics/diagnostic_event.dart';

// One manager per originating route, including the wait for its first disk snapshot.
final _openManagers = Expando<bool Function()>();

Future<void> showDiagnosticExportDialog(
  BuildContext context,
  AppDependencies app, {
  bool Function()? canPresent,
}) async {
  final origin = ModalRoute.of(context) ?? context;
  if (_openManagers[origin]?.call() == true) return;
  var presenting = false;
  bool ownsRequest() =>
      presenting || (context.mounted && canPresent?.call() != false);
  _openManagers[origin] = ownsRequest;
  // A prune can finish between reading the snapshot and mounting the dialog.
  final cleanup = app.diagnostics.cleanupResults.listen(null)..pause();
  try {
    final sessions = await app.diagnostics.sessions();
    if (!context.mounted || canPresent?.call() == false) return;
    presenting = true;
    final saved = await showGalleryDialog<String>(
      context: context,
      builder: (_) => _DiagnosticExportDialog(
        app: app,
        sessions: sessions,
        cleanup: cleanup,
      ),
    );
    // Opening this dialog changes the navigation revision in canPresent.
    // After it closes, check that the originating page is still current.
    if (saved == null ||
        !context.mounted ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    if (context.findAncestorWidgetOfExactType<GalleryFeedbackHost>() != null) {
      GalleryFeedbackHost.show(
        context,
        saved,
        type: GalleryFeedbackType.success,
      );
    } else {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(saved)));
    }
  } catch (_) {
    if (context.mounted && canPresent?.call() != false) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('日志读取失败，请稍后重试。')));
    }
  } finally {
    if (identical(_openManagers[origin], ownsRequest)) {
      _openManagers[origin] = null;
    }
    await cleanup.cancel();
  }
}

class _DiagnosticExportDialog extends StatefulWidget {
  const _DiagnosticExportDialog({
    required this.app,
    required this.sessions,
    required this.cleanup,
  });
  final AppDependencies app;
  final List<DiagnosticSession> sessions;
  final StreamSubscription<DiagnosticCleanup> cleanup;
  @override
  State<_DiagnosticExportDialog> createState() =>
      _DiagnosticExportDialogState();
}

class _DiagnosticExportDialogState extends State<_DiagnosticExportDialog> {
  late List<DiagnosticSession> sessions = widget.sessions;
  // Sessions are newest first. Do not preselect an older NFC session off
  // screen when the most recent recording came from the QR scanner.
  late final Set<String> selected = {
    ?sessions.where((s) => s.hasExportContent).firstOrNull?.id,
  };
  bool busy = false;
  String? error;
  String? _saved;

  final _refreshing = <String>{};

  @override
  void initState() {
    super.initState();
    widget.cleanup.onData((event) {
      final id = event.id;
      if (!mounted || !sessions.any((session) => session.id == id)) return;
      if (!event.deleted) {
        unawaited(_reload({id}, afterDelete: true));
        return;
      }
      setState(() {
        sessions = [
          for (final session in sessions)
            if (session.id != id) session,
        ];
        selected.remove(id);
      });
    });
    widget.cleanup.resume();
    widget.app.diagnostics.addListener(_refreshEndedSessions);
    // A session may have ended while the opening snapshot was being read.
    _refreshEndedSessions();
  }

  void _refreshEndedSessions() {
    final diagnostics = widget.app.diagnostics;
    final ended = {
      for (final session in sessions)
        if (session.running &&
            !diagnostics.isRecording(session.id) &&
            !_refreshing.contains(session.id))
          session.id,
    };
    if (ended.isNotEmpty) _reload(ended);
  }

  void _applySnapshot(Set<String> ids, List<DiagnosticSession> snapshot) {
    if (!mounted) return;
    final latest = {for (final session in snapshot) session.id: session};
    setState(() {
      sessions = [
        for (final s in sessions)
          if (ids.contains(s.id)) ?latest[s.id] else s,
      ];
      selected.removeWhere((id) => ids.contains(id) && !latest.containsKey(id));
    });
  }

  Future<void> _reload(Set<String> ids, {bool afterDelete = false}) async {
    _refreshing.addAll(ids);
    try {
      _applySnapshot(ids, await widget.app.diagnostics.sessions(ids: ids));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (!afterDelete) {
          error = '日志状态刷新失败，请重新打开日志管理器。';
          return;
        }
        // Some segments may already be gone. A stale snapshot cannot
        // describe what a subsequent export would contain.
        sessions = [
          for (final s in sessions)
            if (ids.contains(s.id))
              DiagnosticSession(
                id: s.id,
                raw: '',
                events: const [],
                bytes: 0,
                legacy: s.legacy,
                readFailed: true,
              )
            else
              s,
        ];
        error = '无法确认清理结果，请重试读取。';
      });
    } finally {
      _refreshing.removeAll(ids);
    }
  }

  @override
  void dispose() {
    widget.app.diagnostics.removeListener(_refreshEndedSessions);
    super.dispose();
  }

  void _beginAction() {
    setState(() {
      busy = true;
      error = null;
    });
  }

  Future<void> _retryRead(Set<String> ids) async {
    _beginAction();
    await _reload(ids);
    if (!mounted) return;
    setState(() => busy = false);
    // The retry snapshot can still contain an active session whose end
    // notification was coalesced while that file was already refreshing.
    _refreshEndedSessions();
  }

  Future<void> _export() async {
    _beginAction();
    final ids = Set.of(selected);
    final result = await widget.app.diagnostics.exportLog(
      sessionIds: ids,
      onInvalidSelection: (snapshot) => _applySnapshot(ids, snapshot),
    );
    if (!mounted) return;
    if (result == null || result.failed) {
      setState(() {
        busy = false;
        error = result?.message ?? '当前无法导出，请稍后重试。';
      });
    } else {
      setState(() => _saved = result.message);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showGalleryDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清理所选日志？'),
        content: const Text('将删除所选的本地日志文件。已导出的文件仍保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _beginAction();
    final requested = Set.of(selected);
    final originalSizes = {
      for (final s in sessions)
        if (requested.contains(s.id)) s.id: s.bytes,
    };
    try {
      await widget.app.diagnostics.deleteSessions(requested);
    } catch (_) {
      if (!mounted) return;
      await _reload(requested, afterDelete: true);
      if (!mounted) return;
      final partial =
          !selected.containsAll(requested) ||
          sessions.any((s) => s.bytes < (originalSizes[s.id] ?? 0));
      setState(() {
        busy = false;
        error ??= selected.isEmpty
            ? '所选日志已不在列表中。'
            : partial
            ? '已清理部分日志，未清理的记录仍保留选中，可重试。'
            : '日志清理失败，请稍后重试。';
      });
      return;
    }
    if (!mounted) return;
    List<DiagnosticSession>? remaining;
    try {
      remaining = await widget.app.diagnostics.sessions();
    } catch (_) {
      // The files were removed even if the refreshed listing is unavailable.
    }
    if (!mounted) return;
    setState(() {
      sessions =
          remaining ??
          [
            for (final session in sessions)
              if (!requested.contains(session.id)) session,
          ];
      selected.clear();
      busy = false;
      if (remaining == null) error = '所选日志已清理，列表刷新失败，请重新打开日志管理器。';
    });
  }

  Widget _sessionTile(DiagnosticSession session) {
    final time = session.startedAt;
    final card = session.cardInfo;
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      value: selected.contains(session.id),
      title: Text(
        session.legacy
            ? '旧版日志'
            : session.readFailed && session.modifiedAt != null
            ? '日志文件 · 最后修改 ${AppLogger.formatTimestamp(session.modifiedAt!.toLocal())}'
            : '${session.isScan
                  ? '读卡'
                  : session.isQr
                  ? '二维码'
                  : '类型未知'} · ${time == null ? '时间未知' : AppLogger.formatTimestamp(time.toLocal())}',
      ),
      subtitle: Text(
        session.readFailed
            ? session.statusText
            : '${session.statusText} · ${(session.bytes / 1024).toStringAsFixed(1)} KiB'
                  '${card == null ? '' : '\n${card['cardName'] ?? '卡片名称未知'} · ${card['cardTypeLabel'] ?? card['cardType'] ?? '卡种未知'}\n卡号：${card['cardNumber'] ?? '未读取'}'}',
      ),
      onChanged: busy
          ? null
          : (value) => setState(() {
              if (value == true) {
                selected.add(session.id);
              } else {
                selected.remove(session.id);
              }
            }),
    );
  }

  @override
  Widget build(BuildContext context) {
    // A newer modal may cover us while the system is writing the file.
    // Deliver the path only when this manager can close its own route.
    if (_saved != null && ModalRoute.isCurrentOf(context) == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _saved == null ||
            ModalRoute.isCurrentOf(context) != true) {
          return;
        }
        final message = _saved;
        _saved = null;
        Navigator.of(context).pop(message);
      });
    }
    final unreadable = {
      for (final s in sessions)
        if (s.readFailed) s.id,
    };
    final chosen = sessions.where((s) => selected.contains(s.id));
    final canExport =
        selected.isNotEmpty && chosen.every((s) => s.hasExportContent);
    final canDelete = selected.isNotEmpty && chosen.every((s) => !s.running);
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: const Text('日志管理器'),
        scrollable: true,
        insetPadding: const EdgeInsets.all(16),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '选择需要排查的读取记录。完整诊断包含已读取的卡号、卡片名称、卡种；按解析器和字段分类，附带卡片或二维码原始数据，请检查后再分享。',
              ),
              const SizedBox(height: 12),
              const Text('导出所选读卡及二维码记录中已支持解析器的当次解析字段与原始响应，保存在本机下载目录。'),
              if (sessions.isNotEmpty)
                Wrap(
                  alignment: WrapAlignment.end,
                  children: [
                    if (unreadable.isNotEmpty)
                      TextButton(
                        onPressed: busy ? null : () => _retryRead(unreadable),
                        child: const Text('重试读取'),
                      ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() {
                              if (selected.length == sessions.length) {
                                selected.clear();
                              } else {
                                selected.addAll(sessions.map((s) => s.id));
                              }
                            }),
                      child: Text(
                        selected.length == sessions.length ? '取消全选' : '全选记录',
                      ),
                    ),
                  ],
                ),
              const Divider(),
              if (sessions.isEmpty)
                const Center(child: Text('暂无日志记录'))
              else
                for (final session in sessions) _sessionTile(session),
            ],
          ),
        ),
        actions: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Keep failures next to the retry actions, even when the
              // selected session is many screens from the end of the list.
              if (error != null)
                Semantics(
                  liveRegion: true,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height / 5,
                    ),
                    child: SingleChildScrollView(
                      child: Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                ),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: busy || !canDelete ? null : _delete,
                    child: const Text('清理所选'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: busy || !canExport ? null : _export,
                    child: Text(busy ? '正在处理…' : '导出'),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}
