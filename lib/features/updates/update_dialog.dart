import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../gallery/gallery_popup.dart';
import '../../gallery/gallery_theme.dart';
import 'cnb_release.dart';
import 'update_controller.dart';

String _mib(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

extension UpdatePresentation on UpdateController {
  int get percent => (received * 100 / target!.bytes).round().clamp(0, 100);

  String get taskLabel => switch (stage) {
    UpdateStage.available => '发现新版本',
    UpdateStage.downloading => '正在下载更新 · $percent%',
    UpdateStage.verifying => '正在校验安装包',
    UpdateStage.cleanupFailed => '安装包待删除',
    UpdateStage.ready => '更新已就绪',
    UpdateStage.external => '等待安装器',
    UpdateStage.fallback => '备用安装',
    UpdateStage.permission => '需要安装权限',
    UpdateStage.preparing => '正在准备安装',
    UpdateStage.waiting => submissionUncertain ? '待核对安装状态' : '等待系统安装',
    UpdateStage.confirm => '请确认安装',
    UpdateStage.lost => '系统安装需要处理',
    UpdateStage.failed => '更新未完成',
    UpdateStage.idle => '更新状态',
  };
}

/// Both entry points keep this route open across download, verification and
/// the round trip to an installer. The controller outlives this route.
class UpdateDialog extends StatefulWidget {
  const UpdateDialog({super.key, required this.controller});
  final UpdateController controller;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  UpdateController get c => widget.controller;
  bool _linkFailed = false;
  bool _opening = false;
  bool _resolving = false;
  bool _retryFailed = false;

  void _close() {
    if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context);
  }

  Future<void> _releasePage() async {
    if (_opening || c.device?.canUpdateApk != true) return;
    setState(() {
      _opening = true;
      _linkFailed = false;
    });
    var opened = false;
    try {
      final page = c.manifest?.release?.page ?? Uri.parse(CnbRelease.root);
      opened = await launchUrl(page, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Never fall back to an unvalidated URL from a network response.
    }
    if (mounted) {
      setState(() {
        _opening = false;
        _linkFailed = !opened;
      });
    }
  }

  Future<void> _retryChannel() async {
    if (_resolving || !c.foreground || !c.resolver.failed || c.disposed) return;
    setState(() => _resolving = true);
    // Only identify the local channel. A download or installation still
    // requires a separate user action after the lookup succeeds.
    final device = await c.resolver.resolve();
    if (!mounted) return;
    setState(() {
      _resolving = false;
      _retryFailed = device == null;
    });
  }

  Widget _channelStatus() {
    final message = switch (c.device) {
      null when _retryFailed => '仍无法识别发行渠道，请稍后重试。',
      null => '暂时无法识别发行渠道，请重试后继续更新。',
      final device when device.isGooglePlay => '请通过 Google Play 商店更新。',
      _ => '当前应用不支持应用内更新。',
    };
    return AlertDialog(
      scrollable: true,
      title: const Text('检查更新'),
      content: Semantics(liveRegion: true, child: Text(message)),
      actions: [
        TextButton(onPressed: _close, child: const Text('关闭')),
        if (c.resolver.failed)
          FilledButton(
            onPressed: _resolving || c.working || c.checking || !c.foreground
                ? null
                : _retryChannel,
            child: Text(_resolving ? '正在识别…' : '重试识别'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([c, c.resolver]),
    builder: (context, _) {
      if (c.device?.canUpdateApk != true &&
          !(c.resolver.failed && c.transferring)) {
        return _channelStatus();
      }
      final theme = Theme.of(context);
      final tokens =
          theme.extension<GalleryTokens>() ??
          GalleryTokens(scheme: theme.colorScheme);
      final title = c.stage == UpdateStage.downloading ? '正在下载更新' : c.taskLabel;
      final needsDecision = c.stage == UpdateStage.available;
      final header = Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 8, 10),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                liveRegion: true,
                child: Text(
                  title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontSize: 19,
                    fontWeight: FontWeight.w600,
                    color: tokens.text,
                  ),
                ),
              ),
            ),
            if (!needsDecision)
              IconButton(
                tooltip: c.hasTask ? '收起更新窗口' : '关闭',
                onPressed: _close,
                icon: const Icon(Icons.close_rounded),
              ),
          ],
        ),
      );
      final body = Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (c.target case final apk? when c.stage != UpdateStage.idle)
              _PackageCard(controller: c, apk: apk, tokens: tokens)
            else if (c.hasSession && c.sessionBuild != null)
              Text(
                'TrafArch · 构建 ${c.sessionBuild}',
                style: theme.textTheme.titleMedium,
              ),
            if (c.stage != UpdateStage.idle) const SizedBox(height: 14),
            ..._details(theme, tokens),
            if (c.stage == UpdateStage.ready || c.newerNotice != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: c.canDiscard ? c.discard : null,
                  child: const Text('删除安装包'),
                ),
              ),
            if (c.message case final message?)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    message,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: c.stage == UpdateStage.idle
                          ? tokens.text
                          : tokens.danger,
                    ),
                  ),
                ),
              ),
            if (c.stage == UpdateStage.available ||
                c.stage == UpdateStage.fallback ||
                (c.stage == UpdateStage.permission && c.message != null) ||
                c.stage == UpdateStage.cleanupFailed ||
                c.stage == UpdateStage.failed)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _opening ? null : _releasePage,
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('查看发布页'),
                ),
              ),
            if (_linkFailed)
              Text(
                '无法打开 CNB 发布页，请稍后重试',
                style: TextStyle(color: tokens.danger),
              ),
          ],
        ),
      );
      final actions = _actions(tokens);
      final panel = GalleryPanelDialog(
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
              final scrollAll =
                  box.maxHeight < 320 * scale || box.maxWidth < 260 * scale;
              final rule = Divider(height: 1, color: tokens.line);
              if (scrollAll) {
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
                  Flexible(
                    child: SingleChildScrollView(
                      key: ValueKey(c.stage),
                      child: body,
                    ),
                  ),
                  actions,
                ],
              );
            },
          ),
        ),
      );
      return PopScope<void>(canPop: !needsDecision, child: panel);
    },
  );

  List<Widget> _details(ThemeData theme, GalleryTokens tokens) {
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: tokens.muted,
      height: 1.5,
    );
    switch (c.stage) {
      case UpdateStage.available:
        final manifest = c.manifest!;
        final previous = manifest.release!.previousTag;
        final skipped =
            previous != null && !previous.endsWith('-${c.device?.build}');
        return [
          Text(
            '本次更新',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          _ReleaseNotes(notes: manifest.notes, tokens: tokens),
          if (skipped) Text('这里只列出最近一次发布的更改。', style: muted),
          const SizedBox(height: 12),
          Text('下载可能消耗移动数据流量。', style: muted),
        ];
      case UpdateStage.downloading:
        final apk = c.target!;
        return [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            children: [
              Text('已下载 ${_mib(c.received)} / ${_mib(apk.bytes)} MiB'),
              Text(
                '${c.percent}%',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: tokens.action,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          LinearProgressIndicator(
            minHeight: 7,
            borderRadius: BorderRadius.circular(9),
            value: (c.received / apk.bytes).clamp(0, 1),
            semanticsLabel: '下载进度',
          ),
          const SizedBox(height: 12),
          Text('收起后会继续下载，可在设置的「检查更新」中查看进度。', style: muted),
        ];
      case UpdateStage.verifying:
      case UpdateStage.preparing:
        return [
          Text(c.transferring ? '下载成功，正在校验安装包的完整性和签名。' : '正在复核安装包并交给系统，请稍候。'),
          const SizedBox(height: 14),
          LinearProgressIndicator(
            minHeight: 5,
            borderRadius: BorderRadius.circular(9),
          ),
        ];
      case UpdateStage.ready:
        return [
          Row(
            children: [
              Icon(Icons.check_circle_rounded, color: tokens.ok, size: 20),
              const SizedBox(width: 8),
              const Expanded(child: Text('安装包与开发者签名校验通过')),
            ],
          ),
          const SizedBox(height: 8),
          Text('点击「安装」后，请在系统选择的安装器中确认更新。安装时 TrafArch 会关闭。', style: muted),
        ];
      case UpdateStage.external:
        return const [Text('请在安装器中确认更新。返回后将核对已安装的版本。')];
      case UpdateStage.fallback:
        return [
          Text(
            c.resumedPermission
                ? '已允许此来源。点击「继续安装」后，请在系统窗口中确认更新。'
                : '系统选择的安装器未能完成安装。可以重试，或改由 TrafArch 请求系统安装。备用安装可能需要您允许此来源。',
          ),
          if (!c.resumedPermission)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: c.working || c.checking ? null : c.install,
                child: const Text('重试系统安装器'),
              ),
            ),
        ];
      case UpdateStage.permission:
        return const [Text('备用安装需要允许 TrafArch 安装应用。授权后返回这里，点击「继续安装」。')];
      case UpdateStage.waiting:
        if (c.submissionUncertain) {
          return const [Text('尚未确认系统是否收到安装请求。请查看状态，避免重复提交。')];
        }
        return const [Text('已交给 Android 处理。请按系统提示完成安装，或稍后回来查看状态。')];
      case UpdateStage.confirm:
        return const [Text('安装包已交给 Android。点击「继续安装」打开系统确认窗口。')];
      case UpdateStage.lost:
        return [
          Text(
            c.canAbandon
                ? '系统确认窗口已失效。可以取消这次安装，再重新检查更新。'
                : '系统确认窗口已失效。请先在系统中处理原安装任务，再查看状态。',
          ),
        ];
      case UpdateStage.idle:
      case UpdateStage.cleanupFailed:
      case UpdateStage.failed:
        return const [];
    }
  }

  Widget _actions(GalleryTokens tokens) {
    final enabled = !c.working && !c.checking && c.foreground;
    Widget mainAction(String label, VoidCallback callback) =>
        FilledButton(onPressed: enabled ? callback : null, child: Text(label));
    Widget dismiss(String label) =>
        TextButton(onPressed: _close, child: Text(label));
    List<Widget> choice(String later, String action, VoidCallback callback) => [
      dismiss(later),
      mainAction(action, callback),
    ];
    final actions = switch (c.stage) {
      UpdateStage.available => choice('暂不更新', '下载更新', c.startDownload),
      UpdateStage.downloading || UpdateStage.verifying => [
        TextButton(
          onPressed: !c.working && c.foreground ? c.cancelDownload : null,
          child: Text('取消下载', style: TextStyle(color: tokens.danger)),
        ),
        FilledButton(onPressed: _close, child: const Text('收起')),
      ],
      UpdateStage.cleanupFailed => choice('关闭', '重试删除', c.discard),
      UpdateStage.failed => choice('关闭', '重新下载', c.startDownload),
      UpdateStage.ready => choice('稍后安装', '安装', c.install),
      UpdateStage.fallback => choice(
        '稍后安装',
        c.resumedPermission ? '继续安装' : '使用备用安装',
        c.installFallback,
      ),
      UpdateStage.permission => choice('稍后安装', '去设置', c.settings),
      UpdateStage.preparing || UpdateStage.external => [dismiss('收起')],
      UpdateStage.confirm || UpdateStage.waiting || UpdateStage.lost => [
        dismiss('收起'),
        if (c.canAbandon)
          TextButton(
            onPressed: enabled ? c.abandon : null,
            child: Text('取消本次安装', style: TextStyle(color: tokens.danger)),
          ),
        if (c.stage == UpdateStage.confirm)
          mainAction('继续安装', c.confirm)
        else
          mainAction('查看状态', c.refreshInstall),
      ],
      UpdateStage.idle => [dismiss('关闭')],
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: actions,
        ),
      ),
    );
  }
}

class _PackageCard extends StatelessWidget {
  const _PackageCard({
    required this.apk,
    required this.tokens,
    required this.controller,
  });
  final ApkTarget apk;
  final GalleryTokens tokens;
  final UpdateController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = controller.device;
    final universal = apk.abi == CnbRelease.universal;
    final offering = controller.stage == UpdateStage.available;
    final muted = theme.textTheme.bodySmall?.copyWith(color: tokens.muted);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.line),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (offering && current != null) ...[
              Text('当前版本  ${current.version} (${current.build})', style: muted),
              const SizedBox(height: 5),
            ],
            Text(
              'TrafArch ${apk.version} (${apk.build})',
              style: theme.textTheme.titleMedium?.copyWith(
                color: tokens.text,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(Icons.android_rounded, size: 18, color: tokens.action),
                Text(
                  universal ? '通用包' : '${apk.abi}${offering ? ' · 推荐' : ''}',
                  style: muted,
                ),
                Text(
                  '${_mib(apk.bytes)} MiB',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.text,
                  ),
                ),
              ],
            ),
            if (offering && controller.recommended?.abi != CnbRelease.universal)
              TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: controller.checking
                    ? null
                    : controller.toggleUniversal,
                child: Text(universal ? '改用推荐包' : '改用通用包'),
              ),
          ],
        ),
      ),
    );
  }
}

class _ReleaseNotes extends StatelessWidget {
  const _ReleaseNotes({required this.notes, required this.tokens});
  final String notes;
  final GalleryTokens tokens;
  static final _commit = RegExp(r'^([a-f0-9]{7,40})\s+');

  @override
  Widget build(BuildContext context) {
    final lines = notes
        .trim()
        .split('\n')
        .where((line) => line.trim().isNotEmpty);
    final style = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(height: 1.5, color: tokens.text);
    if (lines.isEmpty) return Text('本次发布未提供更新说明。', style: style);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final line in lines.take(80))
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text.rich(
              TextSpan(
                children: [
                  if (_commit.firstMatch(line) case final match?)
                    TextSpan(
                      text: '${match[1]}  ',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: tokens.action,
                      ),
                    ),
                  TextSpan(text: line.replaceFirst(_commit, '')),
                ],
              ),
              style: style,
            ),
          ),
        if (lines.length > 80) Text('更多更改请查看发布页。', style: style),
      ],
    );
  }
}
