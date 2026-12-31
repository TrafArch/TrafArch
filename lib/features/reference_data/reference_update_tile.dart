import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderParagraph;

import 'application/reference_update_coordinator.dart';

class ReferenceUpdateTile extends StatefulWidget {
  const ReferenceUpdateTile({
    super.key,
    required this.updates,
    this.hostVisible = true,
    this.onCopyDiagnostics,
  });

  final ReferenceUpdateCoordinator updates;
  final bool hostVisible;
  final ValueChanged<String>? onCopyDiagnostics;

  @override
  State<ReferenceUpdateTile> createState() => _ReferenceUpdateTileState();
}

class _ReferenceUpdateTileState extends State<ReferenceUpdateTile>
    with WidgetsBindingObserver {
  bool _checking = false;
  List<String> _results = const [];
  Object? _manualOwner;
  List<ReferenceUpdateEntry>? _pendingDisplay;
  final _subtitle = GlobalKey();
  ScrollPosition? _position;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resumeCheck();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (_position != position) {
      _position?.removeListener(_acknowledgeWhenVisible);
      _position = position?..addListener(_acknowledgeWhenVisible);
    }
    if (ModalRoute.isCurrentOf(context) != false) _acknowledgeWhenVisible();
  }

  @override
  void didChangeMetrics() => _acknowledgeWhenVisible();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _acknowledgeWhenVisible();
  }

  @override
  void didUpdateWidget(ReferenceUpdateTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updates != widget.updates) {
      _releaseManualPresentation(oldWidget.updates);
      _checking = false;
      _results = const [];
      _resumeCheck();
    } else if (widget.hostVisible && !oldWidget.hostVisible) {
      _acknowledgeWhenVisible();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _position?.removeListener(_acknowledgeWhenVisible);
    _releaseManualPresentation(widget.updates);
    super.dispose();
  }

  void _releaseManualPresentation(ReferenceUpdateCoordinator updates) {
    _pendingDisplay = null;
    if (_manualOwner case final owner?) {
      _manualOwner = null;
      // Route removal may dispose this tile during a build. Notify once that
      // frame finishes rather than rebuilding the presenter during disposal.
      scheduleMicrotask(() => updates.endManualPresentation(owner));
    }
  }

  void _resumeCheck() {
    final updates = widget.updates;
    final request = updates.pendingManualCheck;
    if (request == null) return;
    _checking = true;
    // Registering the presenter can notify the page hosting this tile.
    scheduleMicrotask(() {
      if (mounted && identical(updates, widget.updates)) {
        unawaited(_present(request));
      }
    });
  }

  void _update() {
    if (_checking) return;
    setState(() {
      _checking = true;
      _results = const [];
    });
    unawaited(_present(widget.updates.checkManually()));
  }

  Future<void> _present(Future<List<ReferenceUpdateEntry>> request) async {
    final updates = widget.updates;
    _releaseManualPresentation(updates);
    final owner = _manualOwner = Object();
    updates.beginManualPresentation(owner);
    final List<ReferenceUpdateEntry> report;
    try {
      report = await request;
    } catch (_) {
      if (!mounted || !identical(_manualOwner, owner)) return;
      setState(() => _checking = false);
      _releaseManualPresentation(updates);
      return;
    }
    if (!mounted || !identical(_manualOwner, owner)) return;
    setState(() {
      _checking = false;
      _results = {for (final entry in report) entry.message}.toList();
      _pendingDisplay = report;
    });
    _acknowledgeWhenVisible();
  }

  // Settings may remain mounted behind another route or while the app is
  // inactive. Consume the result on the first visible frame, or let a new
  // settings route claim it after disposal.
  void _acknowledgeWhenVisible() {
    final owner = _manualOwner;
    final report = _pendingDisplay;
    if (owner == null || report == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_manualOwner, owner)) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
      if (!widget.hostVisible || ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      // Settings groups several rows in one sliver child. The result can be
      // laid out outside the viewport even while the route is current.
      final box = _subtitle.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport != null) {
        final transform = box.getTransformTo(viewport);
        final bounds = MatrixUtils.transformRect(transform, box.paintBounds);
        final visible = viewport.paintBounds;
        if (!bounds.isFinite || !bounds.overlaps(visible)) return;
        // The outer edge of a paragraph can enter the viewport while all
        // glyphs are clipped. Wait for a readable line, even at large scales.
        if (box is RenderParagraph &&
            (bounds.top < visible.top || bounds.bottom > visible.bottom)) {
          final lines = box.getBoxesForSelection(
            TextSelection(
              baseOffset: 0,
              extentOffset: box.text.toPlainText().length,
            ),
          );
          if (!lines.any((line) {
            final rect = MatrixUtils.transformRect(transform, line.toRect());
            return !rect.isEmpty &&
                rect.top >= visible.top &&
                rect.bottom <= visible.bottom;
          })) {
            return;
          }
        }
      }
      _manualOwner = null;
      _pendingDisplay = null;
      widget.updates.endManualPresentation(owner, displayed: report);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Widget _status() {
    final updates = widget.updates;
    if (_checking) {
      final action = updates.retrying
          ? '正在补查'
          : updates.joinedStartup
          ? '正在接续启动检查 ·'
          : '正在检查';
      return Text('$action ${updates.current ?? '交通资料'}…');
    }
    final text = Text(
      _results.isEmpty ? '手动检查 TU、CU、视觉库和公交库；失败时继续使用本地资料' : _results.join('\n'),
      key: _subtitle,
    );
    final copy = widget.onCopyDiagnostics;
    if (copy == null || !updates.canCopyDiagnostics) return text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        text,
        TextButton.icon(
          onPressed: () {
            if (updates.diagnostics case final text?) copy(text);
          },
          icon: const Icon(Icons.copy_rounded, size: 16),
          label: Text(_results.isEmpty ? '复制上次更新诊断' : '复制更新诊断'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    leading: const Icon(Icons.sync_rounded, size: 21),
    title: const Text('检查交通资料更新'),
    subtitle: ListenableBuilder(
      listenable: widget.updates,
      builder: (context, child) => _status(),
    ),
    trailing: _checking
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.chevron_right_rounded, size: 18),
    onTap: _checking ? null : _update,
  );
}
