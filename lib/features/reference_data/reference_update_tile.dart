import 'package:flutter/material.dart';

import '../../services/downloaded_visual_pack.dart';
import 'application/reference_data_controller.dart';
import 'visual_update_service.dart';

/// User-driven only. Each stream has its own signed revision and activation.
class ReferenceUpdateTile extends StatefulWidget {
  const ReferenceUpdateTile({super.key, required this.references});

  final ReferenceDataController references;

  @override
  State<ReferenceUpdateTile> createState() => _ReferenceUpdateTileState();
}

class _ReferenceUpdateTileState extends State<ReferenceUpdateTile> {
  bool _checking = false;
  String? _current;
  List<String> _results = const [];

  Future<void> _update() async {
    if (_checking) return;
    final references = widget.references;
    setState(() {
      _checking = true;
      _results = const [];
    });
    final results = <String>[];
    try {
      for (final (stream, title, protocol) in const [
        (ReferenceUpdateStream.tu, 'TU', 'TU'),
        (ReferenceUpdateStream.cu, 'CU', 'CU'),
        (ReferenceUpdateStream.visuals, '视觉库', null),
      ]) {
        if (!mounted) return;
        setState(() => _current = title);
        final service = VisualUpdateService.production(
          stream: stream,
          readActiveRevision: protocol == null
              ? activeDownloadedVisualIdentity
              : () => references.activeVisualReference(protocol),
          activate: protocol == null
              ? installDownloadedVisualPack
              : ({required revision, required sha256, required sqliteBytes}) =>
                    references.activateVisualReference(
                      protocol,
                      revision: revision,
                      sha256: sha256,
                      sqliteBytes: sqliteBytes,
                    ),
        );
        try {
          final result = await service.update();
          results.add(
            '$title：${result == VisualUpdateResult.updated ? '已更新' : '已是最新'}',
          );
        } on VisualUpdateException catch (error) {
          final message = switch (error.failure) {
            VisualUpdateFailure.unconfigured => '此版本未配置更新公钥',
            VisualUpdateFailure.gateway => '更新服务暂不可用',
            VisualUpdateFailure.invalidManifest ||
            VisualUpdateFailure.rollback ||
            VisualUpdateFailure.invalidDownload => '校验未通过，保留现有资料',
            VisualUpdateFailure.activation => '未能启用，保留现有资料',
          };
          results.add('$title：$message');
        } on Exception {
          results.add('$title：更新失败，保留现有资料');
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _checking = false;
          _current = null;
          _results = results;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    leading: const Icon(Icons.sync_rounded, size: 21),
    title: const Text('检查交通资料更新'),
    subtitle: Text(
      _checking
          ? '正在检查 ${_current ?? '交通资料'}…'
          : _results.isEmpty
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
