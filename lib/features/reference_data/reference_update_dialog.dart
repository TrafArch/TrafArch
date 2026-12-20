import 'package:flutter/material.dart';

import '../../gallery/gallery_popup.dart';
import '../../gallery/gallery_theme.dart';
import 'application/reference_update_coordinator.dart';

class ReferenceUpdateDialog extends StatelessWidget {
  const ReferenceUpdateDialog({super.key, required this.report});

  final List<ReferenceUpdateEntry> report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens =
        theme.extension<GalleryTokens>() ??
        GalleryTokens(scheme: theme.colorScheme);
    final updated = report
        .where((entry) => entry.status == ReferenceUpdateStatus.updated)
        .toList();
    final failed = report.where(
      (entry) => entry.status == ReferenceUpdateStatus.failed,
    );
    final retained = failed.where((entry) => entry.available != false);
    final unavailable = failed.where((entry) => entry.available == false);
    void close() {
      if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context);
    }

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 8, 10),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                '交通资料已更新',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontSize: 19,
                  fontWeight: FontWeight.w600,
                  color: tokens.text,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '关闭',
            onPressed: close,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
    final body = Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('本次已自动更新 ${updated.length} 项资料。'),
          for (final entry in updated) ...[
            const SizedBox(height: 14),
            Semantics(
              header: true,
              child: Text(
                '${entry.title}${entry.revision == null ? '' : ' · 发布序号 ${entry.revision}'}',
                style: theme.textTheme.titleSmall,
              ),
            ),
            const SizedBox(height: 4),
            if (entry.releaseNotes case final notes?) ...[
              if (notes.summary.isNotEmpty) Text(notes.summary),
              for (final item in notes.items) Text('• $item'),
            ] else
              const Text('此版本未提供更新说明'),
          ],
          if (retained.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              '${retained.map((entry) => entry.title).join('、')}未更新，继续使用原有资料。',
            ),
          ],
          if (unavailable.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              '${unavailable.map((entry) => entry.title).join('、')}暂无可用资料，可稍后联网重试。',
            ),
          ],
        ],
      ),
    );
    final actions = Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: FilledButton(onPressed: close, child: const Text('知道了')),
      ),
    );
    return GalleryPanelDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: tokens.line),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 444),
        child: LayoutBuilder(
          builder: (context, box) {
            final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
            final rule = Divider(height: 1, color: tokens.line);
            if (box.maxHeight < 320 * scale || box.maxWidth < 260 * scale) {
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [header, rule, body, actions],
                ),
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                header,
                rule,
                Flexible(child: SingleChildScrollView(child: body)),
                actions,
              ],
            );
          },
        ),
      ),
    );
  }
}
