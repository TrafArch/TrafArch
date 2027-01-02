import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../gallery/gallery_popup.dart';
import '../reference_data/application/reference_update_coordinator.dart';
import '../reference_data/reference_update_dialog.dart';
import 'cnb_release.dart';
import 'cnb_transport.dart';
import 'update_channel_resolver.dart';
import 'update_controller.dart';
import 'update_dialog.dart';
import 'update_service.dart';

typedef UpdatePresenter = Future<bool> Function(Future<void> Function() show);

Future<void> _present(
  UpdatePresenter? presenter,
  Future<void> Function() show,
) => presenter == null ? show() : presenter(show);

bool get _appInForeground {
  final state = WidgetsBinding.instance.lifecycleState;
  return state == null || state == AppLifecycleState.resumed;
}

class UpdatePrompt extends StatefulWidget {
  const UpdatePrompt({
    super.key,
    required this.service,
    required this.child,
    this.resolver,
    this.controller,
    this.readiness,
    this.canPresent,
    this.presenter,
    this.openUrl,
    this.shouldShow,
    this.referenceUpdates,
    this.checkReferenceUpdates,
  });
  final UpdateService service;
  final UpdateController? controller;
  final Listenable? readiness;
  final bool Function()? canPresent;
  final UpdatePresenter? presenter;
  final Widget child;
  final UpdateChannelResolver? resolver;
  final Future<bool> Function(Uri)? openUrl;
  final bool Function()? shouldShow;
  final ReferenceUpdateCoordinator? referenceUpdates;
  final Future<void> Function()? checkReferenceUpdates;
  @override
  State<UpdatePrompt> createState() => _UpdatePromptState();
}

class _UpdatePromptState extends State<UpdatePrompt>
    with WidgetsBindingObserver {
  bool _scheduled = false;
  bool _presenting = false;
  UpdateManifest? _pendingLink;
  bool _apkCheckSettled = false;
  bool _referenceScheduled = false;
  bool _referencePresenting = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.readiness?.addListener(_schedule);
    widget.controller?.addListener(_schedule);
    widget.referenceUpdates?.addListener(_scheduleReference);
    WidgetsBinding.instance.addPostFrameCallback(_afterFirstFrame);
  }

  void _afterFirstFrame(Duration _) {
    if (!mounted) return;
    final binding = WidgetsBinding.instance;
    // The home tree can mount during a deferred frame. allowFirstFrame will
    // schedule the next one, so do not keep requesting frames while blocked.
    if (!binding.sendFramesToEngine) {
      binding.addPostFrameCallback(_afterFirstFrame);
      return;
    }
    _started = true;
    unawaited(widget.checkReferenceUpdates?.call());
    unawaited(_check());
  }

  @override
  void didUpdateWidget(UpdatePrompt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.readiness != oldWidget.readiness) {
      oldWidget.readiness?.removeListener(_schedule);
      widget.readiness?.addListener(_schedule);
    }
    if (widget.controller != oldWidget.controller ||
        widget.resolver != oldWidget.resolver ||
        widget.service != oldWidget.service) {
      oldWidget.controller?.removeListener(_schedule);
      widget.controller?.addListener(_schedule);
      _pendingLink = null;
      _apkCheckSettled = false;
      if (_started) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _check());
      }
    }
    if (widget.referenceUpdates != oldWidget.referenceUpdates) {
      oldWidget.referenceUpdates?.removeListener(_scheduleReference);
      widget.referenceUpdates?.addListener(_scheduleReference);
    }
    _schedule();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ModalRoute.isCurrentOf(context);
    _schedule();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.readiness?.removeListener(_schedule);
    widget.controller?.removeListener(_schedule);
    widget.referenceUpdates?.removeListener(_scheduleReference);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller?.setForeground(state == AppLifecycleState.resumed);
    _schedule();
  }

  bool _currentSource(UpdateController? controller, UpdateService service) =>
      mounted &&
      identical(widget.controller, controller) &&
      identical(widget.service, service);

  Future<void> _check() async {
    if (!mounted) return;
    final controller = widget.controller;
    final service = widget.service;
    final resolver = widget.resolver;
    try {
      if (resolver != null) {
        final device = await resolver.resolve();
        if (!_currentSource(controller, service) ||
            resolver != widget.resolver ||
            device?.canUpdateApk != true) {
          return;
        }
      }
      await _checkApk(controller, service);
    } finally {
      if (_currentSource(controller, service) && resolver == widget.resolver) {
        _apkCheckSettled = true;
        _schedule();
      }
    }
  }

  Future<void> _checkApk(
    UpdateController? controller,
    UpdateService service,
  ) async {
    if (controller != null) {
      controller.setForeground(_appInForeground);
      await controller.coldStart();
      return;
    }
    final manifest = await service.checkOnce();
    if (_currentSource(controller, service) &&
        manifest != null &&
        manifest.isNewerThan(service.currentBuild)) {
      _pendingLink = manifest;
    }
  }

  bool get _pending =>
      widget.controller?.automaticPending ??
      (_pendingLink != null && widget.service.isLatestResult(_pendingLink!));

  bool get _ready =>
      mounted &&
      _pending &&
      (widget.controller?.foreground ?? _appInForeground) &&
      ModalRoute.isCurrentOf(context) != false &&
      widget.canPresent?.call() != false;

  void _schedule() {
    _scheduleReference();
    if (_scheduled || _presenting || !mounted || !_pending) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _scheduled = false;
      if (!mounted) return;
      final link = _pendingLink;
      // A manual check may already be showing this same custom release.
      if (link != null) {
        final root = Navigator.of(context, rootNavigator: true);
        if (_visibleUpdates[root]?.containsKey(link.build) == true) {
          _pendingLink = null;
          return;
        }
      }
      if (!_ready) return;
      _presenting = true;
      try {
        if (link != null) {
          Future<void> present() async {
            if (!_ready || !identical(link, _pendingLink)) return;
            _pendingLink = null;
            if (widget.shouldShow?.call() == false) return;
            await showUpdateDialog(context, link, openUrl: widget.openUrl);
          }

          await _present(widget.presenter, present);
          return;
        }
        await _showRelease(
          context,
          widget.controller!,
          widget.presenter,
          permit: () => _ready && widget.shouldShow?.call() != false,
        );
      } finally {
        _presenting = false;
        _scheduleReference();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool get _referenceReady =>
      mounted &&
      _apkCheckSettled &&
      !_presenting &&
      !_pending &&
      widget.controller?.checking != true &&
      _appInForeground &&
      ModalRoute.isCurrentOf(context) != false &&
      widget.canPresent?.call() != false;

  void _scheduleReference() {
    if (!mounted ||
        _referenceScheduled ||
        _referencePresenting ||
        !_apkCheckSettled ||
        widget.referenceUpdates?.pendingAutomaticReport == null) {
      return;
    }
    _referenceScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _referenceScheduled = false;
      if (!_referenceReady) return;
      final coordinator = widget.referenceUpdates;
      if (coordinator == null) return;
      var observed = coordinator.pendingAutomaticReport;
      if (observed == null) return;
      _referencePresenting = true;
      try {
        Future<void> present() async {
          if (!_referenceReady ||
              !identical(widget.referenceUpdates, coordinator)) {
            return;
          }
          // A manual check can revise the pending report while the host
          // releases passive listening. Only show and acknowledge that revision.
          final report = coordinator.pendingAutomaticReport;
          observed = report;
          if (report == null) return;
          final route = showGalleryDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => ReferenceUpdateDialog(report: report),
          );
          coordinator.acknowledgeAutomaticReport(report);
          await route;
        }

        await _present(widget.presenter, present);
      } finally {
        _referencePresenting = false;
        // A check can finish after present() returned but before its host
        // released the presentation slot. Don't spin on a declined request.
        if (mounted &&
            !identical(
              widget.referenceUpdates?.pendingAutomaticReport,
              observed,
            )) {
          _scheduleReference();
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

const latestVersionMessage = '当前版本已是最新版本';

class UpdateCheckButton extends StatefulWidget {
  const UpdateCheckButton({
    super.key,
    required this.service,
    this.resolver,
    this.controller,
    this.presenter,
    this.openUrl,
    this.onFeedback,
    this.canPresent,
    this.navigationRevision,
  });
  final UpdateService service;
  final UpdateController? controller;
  final UpdatePresenter? presenter;
  final bool Function()? canPresent;
  final Object Function()? navigationRevision;
  final Future<bool> Function(Uri)? openUrl;
  final void Function(String message, bool isError)? onFeedback;
  final UpdateChannelResolver? resolver;

  @override
  State<UpdateCheckButton> createState() => _UpdateCheckButtonState();
}

class _UpdateCheckButtonState extends State<UpdateCheckButton>
    with
        AutomaticKeepAliveClientMixin<UpdateCheckButton>,
        WidgetsBindingObserver {
  bool _checking = false;
  bool _offerReleasePage = false;
  Object? _openingReleasePage;
  int _taskRevision = 0;
  UpdateChannelResolver? get _resolver =>
      widget.resolver ?? widget.controller?.resolver;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadChannel();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Resuming before the manifest or presenter returns must not revive a
    // manual custom-source prompt. The controller owns ongoing APK tasks.
    if (_checking &&
        widget.controller == null &&
        state != AppLifecycleState.resumed) {
      _taskRevision++;
    }
  }

  void _loadChannel() {
    final resolver = _resolver;
    if (resolver != null && !resolver.failed) unawaited(resolver.resolve());
  }

  @override
  void didUpdateWidget(UpdateCheckButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resolver != widget.resolver ||
        oldWidget.controller != widget.controller ||
        oldWidget.service != widget.service) {
      _offerReleasePage = false;
      _openingReleasePage = null;
      _loadChannel();
    }
  }

  @override
  bool get wantKeepAlive => true;
  bool get _current =>
      mounted &&
      ModalRoute.isCurrentOf(context) != false &&
      widget.canPresent?.call() != false;

  Future<void> _checkUpdates() async {
    if (_checking || !_current || !_appInForeground) return;
    final resolver = _resolver;
    // If the user handles the running download while this request waits,
    // its result no longer owns the dialog, banner or release-page action.
    final revision = _taskRevision;
    final service = widget.service;
    final controller = widget.controller;
    // A new check belongs to the settings visit that started it. Existing
    // download and installation tasks remain available across navigation.
    final navigation = controller?.hasTask == true
        ? null
        : widget.navigationRevision;
    final origin = navigation?.call();
    bool current() =>
        _current &&
        identical(service, widget.service) &&
        identical(controller, widget.controller) &&
        identical(resolver, _resolver) &&
        (controller?.foreground ?? _appInForeground) &&
        (controller?.device?.isGooglePlay == true ||
            navigation?.call() == origin) &&
        revision == _taskRevision;
    setState(() {
      _checking = true;
      _offerReleasePage = false;
      _openingReleasePage = null;
    });
    try {
      if (resolver != null) {
        final device = await resolver.resolve();
        if (!current() || !_appInForeground) return;
        if (device == null) {
          _feedback('暂时无法识别发行渠道，请重试', isError: true);
          return;
        }
        if (device.isGooglePlay) {
          if (!await resolver.openPlayStore() && current()) {
            _feedback('无法打开 Google Play 商店，请稍后重试', isError: true);
          }
          return;
        }
        if (!device.canUpdateApk) {
          _feedback('当前应用签名不受支持，无法使用应用内自动更新', isError: true);
          return;
        }
      }
      if (!service.isConfigured) return;
      if (controller != null) {
        final result = await controller.check();
        if (!current()) return;
        setState(() => _checking = false);
        if (result == UpdateCheck.available || result == UpdateCheck.task) {
          await _openTask(controller, checkIsCurrent: current);
        } else {
          _feedback(
            result == UpdateCheck.ahead ? '当前版本高于公开发布版本' : latestVersionMessage,
          );
        }
        return;
      }
      final manifest = await service.checkNow();
      if (!current() || manifest == null) return;
      if (manifest.isNewerThan(service.currentBuild)) {
        Future<void> present() async {
          // Recheck after the host has released passive NFC listening.
          if (!current()) return;
          setState(() => _checking = false);
          await showUpdateDialog(
            context,
            manifest,
            openUrl: widget.openUrl,
            onDownloadFailure: (message) => _feedback(message, isError: true),
          );
        }

        final presenter = widget.presenter;
        if (presenter == null) {
          await present();
        } else if (!await presenter(present) && current()) {
          _feedback('请先完成当前操作，再查看更新');
        }
      } else {
        _feedback(
          manifest.build < service.currentBuild
              ? '当前版本高于公开发布版本'
              : latestVersionMessage,
        );
      }
    } catch (error) {
      if (current()) {
        _offerReleasePage =
            controller != null && resolver?.device?.canUpdateApk == true;
        _feedback(
          error is UpdateFailure ? error.message : '检查更新失败，请稍后重试',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _openTask(
    UpdateController controller, {
    bool Function()? checkIsCurrent,
  }) async {
    // The presenter may still be waiting for passive NFC listening to stop.
    bool permit() =>
        checkIsCurrent?.call() ?? (_current && controller.foreground);

    // A manual refresh can invalidate the automatic prompt while its host
    // waits for passive NFC listening to stop. Reuse only a shown route.
    final existing = _activeRelease[controller];
    if (existing != null) {
      if (await existing || !mounted || !permit()) return;
    }
    final opened = await _showRelease(
      context,
      controller,
      widget.presenter,
      permit: permit,
    );
    if (!opened && permit()) _feedback('请先完成当前操作，再查看更新');
  }

  Future<void> _openReleasePage() async {
    if (_resolver?.device?.canUpdateApk != true) return;
    if (!_current || !_offerReleasePage || _openingReleasePage != null) return;
    final request = Object();
    setState(() => _openingReleasePage = request);
    final page = Uri.parse(CnbRelease.root);
    var opened = false;
    try {
      opened =
          await (widget.openUrl?.call(page) ??
              launchUrl(page, mode: LaunchMode.externalApplication));
    } catch (_) {
      // Keep retrying the check available even without a browser.
    }
    if (!mounted || !identical(request, _openingReleasePage)) return;
    setState(() => _openingReleasePage = null);
    if (!opened && _current) _feedback('无法打开 CNB 发布页，请稍后重试', isError: true);
  }

  void _feedback(String message, {bool isError = false}) {
    if (widget.onFeedback case final onFeedback?) {
      onFeedback(message, isError);
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: Listenable.merge([controller, _resolver]),
      builder: (context, _) {
        final device = _resolver?.device;
        final play = device?.isGooglePlay == true;
        final direct = device?.canUpdateApk == true;
        final failed = _resolver?.failed == true;
        // A failed refresh must leave an existing transfer cancellable.
        final task = direct
            ? controller?.hasTask == true
            : failed && controller?.transferring == true;
        final hint = play
            ? '通过 Google Play 商店更新'
            : failed
            ? '暂时无法识别发行渠道，点击重试'
            : device != null && !direct
            ? '当前应用签名不支持自动更新'
            : direct && controller != null
            ? '通过 CNB 获取最新版本'
            : null;
        final subtitle = task
            ? [controller!.taskLabel, if (failed) ?hint].join('\n')
            : hint;
        final theme = Theme.of(context);
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          onTap: _checking ? null : _checkUpdates,
          leading: _checking
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  Icons.system_update_rounded,
                  size: 21,
                  color: theme.colorScheme.onPrimaryContainer,
                ),
          title: Text(
            _checking && !play ? '正在检查…' : '检查更新',
            style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14),
          ),
          trailing: task
              ? TextButton(
                  onPressed: _checking && !controller!.transferring
                      ? null
                      : () async {
                          _taskRevision++;
                          await _openTask(controller!);
                        },
                  child: Text(switch (controller!.stage) {
                    UpdateStage.downloading || UpdateStage.verifying => '查看进度',
                    UpdateStage.failed => '重新下载',
                    UpdateStage.permission ||
                    UpdateStage.fallback ||
                    UpdateStage.ready => '继续安装',
                    _ => '查看状态',
                  }),
                )
              : play
              ? const Icon(Icons.open_in_new_rounded, size: 18)
              : direct && _offerReleasePage
              ? TextButton(
                  onPressed: _openingReleasePage == null
                      ? _openReleasePage
                      : null,
                  child: const Text('查看发布页'),
                )
              : const Icon(Icons.chevron_right_rounded, size: 18),
          subtitle: subtitle == null
              ? null
              : Text(subtitle, style: theme.textTheme.bodySmall),
        );
      },
    );
  }
}

final _activeRelease = Expando<Future<bool>>();

Future<bool> _showRelease(
  BuildContext context,
  UpdateController controller,
  UpdatePresenter? presenter, {
  required bool Function() permit,
}) {
  Future<bool> open() async {
    var shown = false;
    Future<void> present() async {
      if (!context.mounted || controller.disposed || !permit()) return;
      shown = true;
      controller.setDialogVisible(true);
      try {
        // The dialog's PopScope blocks dismissal only while the user still
        // has to choose. Once a task starts, a barrier tap can put it away.
        await showGalleryDialog<void>(
          context: context,
          builder: (_) => UpdateDialog(controller: controller),
        );
      } finally {
        controller.setDialogVisible(false);
      }
    }

    await _present(presenter, present);
    return shown;
  }

  return _activeRelease[controller] ??= open().whenComplete(() {
    _activeRelease[controller] = null;
  });
}

final _visibleUpdates = Expando<Map<int, Future<void>>>();

Future<void> showUpdateDialog(
  BuildContext context,
  UpdateManifest manifest, {
  Future<bool> Function(Uri)? openUrl,
  ValueChanged<String>? onDownloadFailure,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final visible = _visibleUpdates[navigator] ??= {};
  bool reportFailure(String message) {
    // A root dialog can outlive the settings row that opened it.
    if (!context.mounted || onDownloadFailure == null) return false;
    onDownloadFailure(message);
    return true;
  }

  return visible[manifest.build] ??=
      showGalleryDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _UpdateDialog(manifest, openUrl, reportFailure),
      ).whenComplete(() {
        visible.remove(manifest.build);
      });
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog(this.manifest, this.openUrl, this.reportFailure);

  final UpdateManifest manifest;
  final Future<bool> Function(Uri)? openUrl;
  final bool Function(String) reportFailure;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  static const _failure = '无法打开下载链接，请稍后重试';
  bool _opening = false;
  bool _linkFailed = false;

  Future<void> _download() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _linkFailed = false;
    });
    var opened = false;
    try {
      final url = widget.manifest.downloadUrl;
      opened =
          await (widget.openUrl?.call(url) ??
              launchUrl(url, mode: LaunchMode.externalApplication));
    } catch (_) {
      // The same action can be retried when the platform launcher recovers.
    }
    if (!mounted) return;
    final current = ModalRoute.isCurrentOf(context) == true;
    if (opened && current) {
      Navigator.pop(context);
      return;
    }
    final inline = current && !widget.reportFailure(_failure);
    if (!mounted) return;
    setState(() {
      _opening = false;
      _linkFailed = inline;
    });
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: false,
    child: AlertDialog(
      title: Text('发现新版本 ${widget.manifest.version}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_linkFailed)
              Semantics(
                liveRegion: true,
                child: Text(
                  _failure,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Text(widget.manifest.notes),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('暂不更新'),
        ),
        TextButton(
          onPressed: _opening ? null : _download,
          child: const Text('前往下载'),
        ),
      ],
    ),
  );
}
