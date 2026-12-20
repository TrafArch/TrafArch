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

  Future<void> _update() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _results = const [];
    });
    final results = await widget.updates.check();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _results = results;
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
                ? '手动检查 TU、CU 和视觉库；失败时继续使用本地资料'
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
