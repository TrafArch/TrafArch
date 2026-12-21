import 'dart:async';

import 'package:flutter/material.dart';

import 'application/reference_update_coordinator.dart';

class ReferenceUpdateTile extends StatefulWidget {
  const ReferenceUpdateTile({super.key, required this.updates});

  final ReferenceUpdateCoordinator updates;

  @override
  State<ReferenceUpdateTile> createState() => _ReferenceUpdateTileState();
}

class _ReferenceUpdateTileState extends State<ReferenceUpdateTile> {
  bool _checking = false;
  List<String> _results = const [];
  Object? _manualOwner;

  @override
  void initState() {
    super.initState();
    _resumeCheck();
  }

  @override
  void didUpdateWidget(ReferenceUpdateTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.updates != widget.updates) {
      _releaseManualPresentation(oldWidget.updates);
      _checking = false;
      _results = const [];
      _resumeCheck();
    }
  }

  @override
  void dispose() {
    _releaseManualPresentation(widget.updates);
    super.dispose();
  }

  void _releaseManualPresentation(ReferenceUpdateCoordinator updates) {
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
      _results = [for (final entry in report) entry.message];
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_manualOwner, owner)) return;
      _manualOwner = null;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      final visible =
          (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
          (ModalRoute.of(context)?.isCurrent ?? true);
      updates.endManualPresentation(owner, displayed: visible ? report : null);
    });
  }

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    leading: const Icon(Icons.sync_rounded, size: 21),
    title: const Text('检查交通资料更新'),
    subtitle: _checking
        ? ListenableBuilder(
            listenable: widget.updates,
            builder: (context, child) =>
                Text('正在检查 ${widget.updates.current ?? '交通资料'}…'),
          )
        : Text(
            _results.isEmpty
                ? '手动检查 TU、CU、视觉库和公交库；失败时继续使用本地资料'
                : _results.join('\n'),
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
