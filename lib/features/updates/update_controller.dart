import 'dart:async';

import 'package:flutter/services.dart';

import '../../platform/updates/android_update_platform.dart';
import '../../shared/application/owned_notifier.dart';
import 'apk_download.dart';
import 'cnb_release.dart';
import 'cnb_transport.dart';
import 'update_channel_resolver.dart';
import 'update_service.dart';

enum UpdateCheck { current, ahead, available, task }

enum UpdateStage {
  idle,
  available,
  downloading,
  verifying,
  cleanupFailed,
  failed,
  ready,
  external,
  fallback,
  permission,
  preparing,
  waiting,
  confirm,
  lost,
}

/// Scoped to AppDependencies, not a route. Closing the dialog never cancels a
/// download. Only a visible, foreground user action may open Android's installer.
class UpdateController extends OwnedNotifier {
  UpdateController({
    required this.service,
    required this.platform,
    required this.beforeInstall,
    UpdateChannelResolver? resolver,
    this.createDownload = BackgroundApkDownload.new,
  }) : resolver = resolver ?? UpdateChannelResolver(platform),
       _ownsResolver = resolver == null {
    platform.listen(_receipt);
  }

  final UpdateService service;
  final AndroidUpdatePlatform platform;
  final UpdateChannelResolver resolver;
  final bool _ownsResolver;
  final Future<void> Function() beforeInstall;
  final ApkDownload Function() createDownload;
  UpdateDevice? get device => resolver.device;
  bool get _apkAllowed => !disposed && device?.canUpdateApk == true;
  bool _readDevice = false;
  UpdateManifest? manifest;
  // A later device lookup can fail while the old download is still running.
  // Keep the selected target. Starting a download still requires a live device.
  ({UpdateManifest manifest, ApkTarget preferred})? _newerRelease;
  ApkTarget? target;
  ApkTarget? recommended;
  UpdateStage stage = UpdateStage.idle;
  int received = 0;
  String? message;
  int? sessionBuild;
  bool canAbandon = false;
  bool automaticPending = false;
  bool resumedPermission = false;
  bool _foreground = true;
  bool _visible = false;
  int _interruptions = 0;
  int _permissionRevision = 0;
  bool _startup = false;
  bool _manual = false;
  bool _cancelled = false;
  bool _installing = false;
  bool _launchOnReceipt = false;
  bool _refreshAgain = false;
  String? _pendingSubmitFailure;
  int? _sessionId;
  ApkDownload? _transfer;
  Future<UpdateCheck>? _checking;
  Future<void>? _refreshing;
  Timer? _poll;
  int _pollStep = 0;
  static const _delays = [1, 3, 10];

  bool get checking => _checking != null;
  bool get foreground => _foreground;
  bool get working => _installing || _cancelled;
  bool get submissionUncertain => _pendingSubmitFailure != null;
  bool get transferring =>
      stage == UpdateStage.downloading || stage == UpdateStage.verifying;
  bool get _hasVerifiedPackage =>
      stage == UpdateStage.ready ||
      stage == UpdateStage.fallback ||
      stage == UpdateStage.permission;
  bool get canDiscard =>
      _apkAllowed &&
      _foreground &&
      !working &&
      !checking &&
      !submissionUncertain &&
      target != null &&
      (_hasVerifiedPackage || stage == UpdateStage.cleanupFailed);
  bool get hasSession =>
      stage == UpdateStage.waiting ||
      stage == UpdateStage.confirm ||
      stage == UpdateStage.lost;
  bool get hasTask =>
      transferring ||
      hasSession ||
      _hasVerifiedPackage ||
      stage == UpdateStage.cleanupFailed ||
      stage == UpdateStage.external ||
      stage == UpdateStage.preparing ||
      stage == UpdateStage.failed;

  void _set(UpdateStage next, [String? detail]) {
    _permissionRevision++;
    stage = next;
    // Returning from the installer leaves the older candidate in place.
    // Keep the newer release visible alongside any installer result.
    final notice = newerNotice;
    message = notice == null ? detail : [?detail, notice].join('\n');
    notifyListeners();
  }

  Future<void> coldStart() async {
    if (_startup || disposed) return;
    _startup = true;
    try {
      await resolver.resolve();
      if (!_apkAllowed || _manual) return;
      final first = await platform.claimColdStart();
      if (disposed || _manual) return;
      if (!first) {
        // A replacement Flutter engine still owns the pending Android
        // session. Only the automatic release fetch is once per process.
        await _readLocalState();
        return;
      }
      final result = await _singleCheck();
      if (!disposed && !_manual && result == UpdateCheck.available) {
        automaticPending = true;
        notifyListeners();
      }
    } catch (_) {
      // Offline use and reading a card must never depend on the update server.
    }
  }

  Future<UpdateCheck> check() {
    _manual = true;
    automaticPending = false;
    return _singleCheck();
  }

  Future<UpdateCheck> _singleCheck() => _checking ??= _read().whenComplete(() {
    _checking = null;
    notifyListeners();
  });

  Future<UpdateDevice> _readLocalState() async {
    // Share the initial channel lookup with startup. Subsequent checks must
    // still observe a changed build after returning from an external installer.
    final local = _readDevice && _apkAllowed
        ? await resolver.refresh()
        : await resolver.resolve();
    if (disposed) throw const UpdateFailure('更新检查已结束');
    if (local == null) throw const UpdateFailure('暂时无法识别发行渠道，请重试');
    if (!local.canUpdateApk) throw const UpdateFailure('当前应用签名不支持 APK 更新');
    _readDevice = true;
    if (!_installing && !transferring) await refreshInstall();
    return local;
  }

  Future<UpdateCheck> _read() async {
    final local = await _readLocalState();
    if (!_apkAllowed) throw const UpdateFailure('更新检查已结束');
    // A pending Android session takes priority over any release manifest.
    // Its confirmation and cancellation are available even when offline.
    if (hasSession) return UpdateCheck.task;
    final found = await service.checkNow();
    if (!_apkAllowed || found == null || found.release == null) {
      throw const UpdateFailure('检查更新失败，请稍后重试');
    }
    if (hasSession || _installing) return UpdateCheck.task;
    final release = found.release!;
    final preferred = release.select(local.abis);
    // A package awaiting removal must not become installable
    // again just because the user re-opened the task via Check for updates.
    if (transferring || stage == UpdateStage.cleanupFailed) {
      _newerRelease =
          found.build > target!.build &&
              local.sdk >= release.minSdk &&
              preferred != null
          ? (manifest: found, preferred: preferred)
          : null;
      return UpdateCheck.task;
    }
    if (!found.isNewerThan(local.build)) {
      await _clearCandidate();
      return found.build == local.build
          ? UpdateCheck.current
          : UpdateCheck.ahead;
    }
    if (local.sdk < release.minSdk) {
      throw UpdateFailure('新版本需要 Android API ${release.minSdk} 或更高版本');
    }
    if (preferred == null) throw const UpdateFailure('暂无兼容此设备架构的安装包');
    final previous = target;
    _newerRelease = null;
    if (previous != null &&
        stage != UpdateStage.available &&
        (found.build != previous.build ||
            release.apks[previous.abi]?.sha256 != previous.sha256)) {
      if (found.build > previous.build && _hasVerifiedPackage) {
        _newerRelease = (manifest: found, preferred: preferred);
        resumedPermission = false;
        _set(UpdateStage.ready);
        return UpdateCheck.task;
      }
      await _clearCandidate();
    }
    // A ready cache is reusable only after re-reading and verifying the
    // *current* release. Re-checking must never replace an active transfer.
    final options = {preferred, release.apks[CnbRelease.universal]!};
    ApkTarget? cached;
    PlatformException? cacheFailure;
    for (final option in options) {
      try {
        if (await platform.cached(option.toMap())) {
          cached = option;
          break;
        }
      } on PlatformException catch (error) {
        // Android may already have removed the rejected candidate. Only a
        // newly verified alternative may keep the task ready for install.
        if (!_hasVerifiedPackage) rethrow;
        cacheFailure ??= error;
      }
    }
    if (disposed || transferring || _installing || hasSession) {
      return UpdateCheck.task;
    }
    manifest = found;
    recommended = preferred;
    if (cached == null && cacheFailure != null) {
      target = release.apks[previous?.abi] ?? preferred;
      _requireRedownload(
        cacheFailure.code == 'storage'
            ? '无法复核已下载的安装包，请检查存储空间后重试'
            : _error(cacheFailure),
      );
      return UpdateCheck.task;
    }
    target = cached ?? preferred;
    resumedPermission = false;
    received = cached?.bytes ?? 0;
    _set(cached == null ? UpdateStage.available : UpdateStage.ready);
    return UpdateCheck.available;
  }

  Future<void> _clearCandidate([String? detail]) async {
    final old = target;
    if (old != null) await _cleanUpDownload(old);
    target = null;
    recommended = null;
    _newerRelease = null;
    manifest = null;
    received = 0;
    resumedPermission = false;
    _set(UpdateStage.idle, detail);
  }

  void toggleUniversal() {
    if (stage != UpdateStage.available || checking) return;
    target = target == recommended
        ? manifest!.release!.apks[CnbRelease.universal]!
        : recommended;
    notifyListeners();
  }

  Future<void> startDownload() async {
    final apk = target;
    if (!_apkAllowed ||
        apk == null ||
        checking ||
        _transfer != null ||
        _installing ||
        (stage != UpdateStage.available && stage != UpdateStage.failed)) {
      return;
    }
    final transfer = _transfer = createDownload();
    var published = false;
    received = 0;
    _cancelled = false;
    _set(UpdateStage.downloading);
    try {
      final path = await platform.prepare(apk.toMap());
      if (_cancelled || disposed) return;
      if (!_apkAllowed) throw const UpdateFailure('无法验证发行渠道，请重试');
      await transfer.start(apk, path, (count) {
        if (_cancelled || disposed || _transfer != transfer) return;
        received = count;
        notifyListeners();
      });
      if (_cancelled || disposed) return;
      received = apk.bytes;
      _set(UpdateStage.verifying);
      await platform.inspect(apk.toMap());
      published = true;
      if (!_cancelled && !disposed) _set(UpdateStage.ready);
    } catch (error) {
      if (!_cancelled && !disposed) {
        await _cleanUpDownload(published ? apk : null);
        _requireRedownload(_error(error));
      }
    } finally {
      if (_cancelled && !disposed) {
        final removed = await _cleanUpDownload(published ? apk : null);
        if (published && !removed) {
          _set(UpdateStage.cleanupFailed, _removalError);
        } else {
          _switchToNewer();
          received = 0;
          _set(UpdateStage.available);
        }
      }
      _transfer = null;
      _cancelled = false;
      notifyListeners();
    }
  }

  static const _removalError = '下载已取消，但未能删除安装包。请重试删除。';

  Future<bool> _cleanUpDownload(ApkTarget? apk) async {
    try {
      if (apk == null) {
        await platform.cancelDownload();
      } else {
        await platform.discard(apk.toMap());
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  void cancelDownload() {
    if (!transferring || _cancelled) return;
    _cancelled = true;
    _transfer?.cancel();
    notifyListeners();
  }

  String? get newerNotice => !_hasVerifiedPackage || _newerRelease == null
      ? null
      : '发现更新的构建 ${_newerRelease!.manifest.build}，删除此安装包后可查看新版本。';

  void _switchToNewer() {
    if (_newerRelease case final newer?) {
      manifest = newer.manifest;
      recommended = target = newer.preferred;
      _newerRelease = null;
    }
  }

  void _requireRedownload(String failure) {
    // There is no longer a usable file to keep. A retry should target the
    // latest compatible release we already checked, just like cancellation.
    final newer = _newerRelease?.manifest;
    _switchToNewer();
    received = 0;
    resumedPermission = false;
    _set(
      UpdateStage.failed,
      newer == null ? failure : '$failure。重新下载将使用较新的构建 ${newer.build}。',
    );
  }

  void _finishAction() {
    _installing = false;
    notifyListeners();
  }

  Future<void> discard() async {
    // An old button can outlive the phase that displayed it. Never remove
    // a candidate during handoff or while Android owns its installation.
    if (!canDiscard) return;
    final previousFailure = stage == UpdateStage.cleanupFailed ? message : null;
    _installing = true;
    notifyListeners();
    try {
      await platform.discard(target!.toMap());
      _switchToNewer();
      received = 0;
      resumedPermission = false;
      _set(UpdateStage.available);
    } catch (_) {
      resumedPermission = false;
      _set(UpdateStage.cleanupFailed, previousFailure ?? '未能删除安装包。请重试删除。');
    } finally {
      _finishAction();
    }
  }

  void setDialogVisible(bool value) {
    if (_visible && !value) _interruptions++;
    _visible = value;
    if (value) automaticPending = false;
    if (!value) _launchOnReceipt = false;
  }

  void setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    if (!value) {
      _interruptions++;
      _launchOnReceipt = false;
      _poll?.cancel();
    } else if (_apkAllowed) {
      if (stage == UpdateStage.permission ||
          (stage == UpdateStage.fallback && resumedPermission)) {
        unawaited(_checkPermission());
      }
      if (hasSession) unawaited(refreshInstall());
    }
    notifyListeners();
  }

  static const _permissionCheckError = '暂时无法核对安装来源权限，请稍后重试';

  Future<void> _checkPermission() async {
    // The user may return twice, change the permission, or move on to a
    // different task before the platform answers the first request.
    final revision = ++_permissionRevision;
    bool current() =>
        !disposed && _foreground && revision == _permissionRevision;
    try {
      final granted = await platform.canInstall();
      if (!current() || (granted && resumedPermission)) return;
      resumedPermission = granted;
      _set(
        granted ? UpdateStage.fallback : UpdateStage.permission,
        granted ? null : '尚未允许此来源，可以稍后再安装',
      );
    } catch (_) {
      if (!current()) return;
      resumedPermission = false;
      // An unavailable query cannot establish that the user denied access.
      // Keep the verified package and let the user retry from the app.
      _set(UpdateStage.fallback, _permissionCheckError);
    }
  }

  Future<void> settings() async {
    if (!_apkAllowed ||
        !_foreground ||
        _installing ||
        stage != UpdateStage.permission) {
      return;
    }
    _installing = true;
    notifyListeners();
    try {
      await platform.openSettings();
    } catch (error) {
      _set(stage, _error(error));
    } finally {
      _finishAction();
    }
  }

  Future<void> install() => _install(fallback: false);

  Future<void> installFallback() => _install(fallback: true);

  bool _interrupted(int visibility) =>
      !_foreground || !_visible || !_apkAllowed || visibility != _interruptions;

  // A dismissed or interrupted install keeps the verified package ready.
  bool _pauseIfInterrupted(int visibility) {
    if (!_interrupted(visibility)) return false;
    _set(UpdateStage.ready);
    return true;
  }

  Future<void> _install({required bool fallback}) async {
    final apk = target;
    if (apk == null ||
        _installing ||
        !_foreground ||
        !_visible ||
        !_apkAllowed ||
        checking ||
        (fallback
            ? stage != UpdateStage.fallback
            : stage != UpdateStage.ready && stage != UpdateStage.fallback)) {
      return;
    }
    _installing = true;
    final visibility = _interruptions;
    int? prepared;
    var submitting = false;
    _set(UpdateStage.preparing);
    try {
      await beforeInstall();
      if (_pauseIfInterrupted(visibility)) return;
      if (!fallback) {
        resumedPermission = false;
        await _openInstaller(apk, visibility);
        return;
      }
      final bool allowed;
      try {
        allowed = await platform.canInstall();
      } catch (error) {
        resumedPermission = false;
        if (error is PlatformException && error.code == 'permission') rethrow;
        throw const UpdateFailure(_permissionCheckError);
      }
      if (!allowed) {
        resumedPermission = false;
        _set(UpdateStage.permission);
        return;
      }
      if (_pauseIfInterrupted(visibility)) return;
      prepared = await platform.stageInstall(apk.toMap());
      // Reading a card or leaving the app during the copy invalidates the
      // original approval. Never commit solely on the earlier safety check.
      if (!_interrupted(visibility)) await beforeInstall();
      if (_pauseIfInterrupted(visibility)) return;
      _launchOnReceipt = true;
      sessionBuild = apk.build;
      _pollStep = 0;
      submitting = true;
      _sessionId = await platform.submit(prepared);
      prepared = null;
      _set(UpdateStage.waiting);
    } catch (error) {
      _launchOnReceipt = false;
      final code = error is PlatformException ? error.code : '';
      if (const {
        'hash',
        'signer',
        'installed_signer',
        'certificate_unavailable',
        'multiple_signers',
        'package_name',
        'invalid',
        'incompatible',
        'stale',
      }.contains(code)) {
        await _cleanUpDownload(apk);
        _requireRedownload(_error(error));
      } else if (!fallback && code == 'installer_unavailable') {
        _set(UpdateStage.fallback);
      } else if (fallback && code == 'permission') {
        resumedPermission = false;
        _set(UpdateStage.permission);
      } else if (submitting) {
        // Binder can lose the reply after Android has sealed the session.
        // Offer a retry only when status confirms no session remains.
        _pendingSubmitFailure = _error(error);
        canAbandon = false;
        _set(UpdateStage.waiting);
      } else {
        _set(
          fallback ? UpdateStage.fallback : UpdateStage.ready,
          _error(error),
        );
      }
    } finally {
      if (prepared != null && !disposed) {
        try {
          await platform.cancelInstall(prepared);
        } catch (_) {
          // Query the recorded session before allowing another attempt.
          _refreshAgain = true;
        }
        // An interruption returns from the try block. Reconcile the
        // unfinished copy here, before releasing the installation guard.
        if (!submitting && _refreshAgain) await refreshInstall();
      }
      _finishAction();
    }
    if (!disposed && (hasSession || _refreshAgain)) await refreshInstall();
  }

  Future<void> _openInstaller(ApkTarget apk, int visibility) async {
    final token = await platform.prepareInstaller(apk.toMap());
    var handedOff = false;
    try {
      // The APK was rehashed off the UI thread. A card read or a dismissal
      // during that work invalidates the original user action.
      if (!_interrupted(visibility)) await beforeInstall();
      if (_pauseIfInterrupted(visibility)) return;
      _set(UpdateStage.external);
      final result = await platform.openInstaller(token);
      handedOff = true;
      if (disposed) return;
      final local = await resolver.refresh();
      if (disposed) return;
      // External installers can return before installation, or return no
      // result at all. A result code alone never establishes success.
      if (local == null) {
        throw PlatformException(code: 'certificate_unavailable');
      }
      if (!local.canUpdateApk) {
        throw PlatformException(code: 'installed_signer');
      }
      if (local.build >= apk.build) {
        await _clearCandidate(local.build == apk.build ? '应用已更新' : '本机已有更高版本');
      } else if (result == 'failed') {
        _set(UpdateStage.fallback);
      } else {
        _set(
          UpdateStage.ready,
          result == 'cancelled' ? null : '尚未检测到新版本安装完成，请在安装器中确认',
        );
      }
    } finally {
      if (!handedOff && !disposed) {
        try {
          await platform.cancelInstaller(token);
        } catch (_) {
          // A dropped ticket holds no URI grant and cannot launch on its own.
        }
      }
    }
  }

  void _receipt() {
    if (!_apkAllowed) return;
    if (_installing) {
      _refreshAgain = true;
    } else {
      unawaited(refreshInstall());
    }
  }

  Future<void> refreshInstall() {
    if (!_apkAllowed) return Future.value();
    if (_refreshing != null) _refreshAgain = true;
    return _refreshing ??= _reconcile().whenComplete(() => _refreshing = null);
  }

  Future<void> _reconcile() async {
    do {
      _refreshAgain = false;
      _poll?.cancel();
      try {
        final result = await platform.status();
        if (!_apkAllowed) return;
        final submitFailure = _pendingSubmitFailure;
        _pendingSubmitFailure = null;
        if (result.state == 'idle') {
          if (submitFailure != null) {
            _set(UpdateStage.fallback, submitFailure);
          } else if (hasSession) {
            _set(
              target == null ? UpdateStage.idle : UpdateStage.ready,
              '未检测到待安装任务，请重新确认',
            );
          }
          continue;
        }
        final matched = _sessionId != null && result.id == _sessionId;
        _sessionId = result.id;
        sessionBuild = result.build;
        canAbandon = result.canAbandon;
        switch (result.state) {
          case 'incomplete' when _installing && stage == UpdateStage.ready:
            // The user interrupted the copy and status finished the cleanup.
            continue;
          case 'confirm':
            _set(UpdateStage.confirm);
            if (matched && _launchOnReceipt && _foreground && _visible) {
              await confirm();
            }
          case 'lost':
            _set(UpdateStage.lost);
          case 'waiting':
          case 'success':
            _set(UpdateStage.waiting);
            _scheduleStatus();
          case 'installed':
          case 'superseded':
            _launchOnReceipt = false;
            await _clearCandidate(
              result.state == 'installed' ? '应用已更新' : '本机已有更高版本',
            );
          default:
            _launchOnReceipt = false;
            if (target == null) {
              _set(UpdateStage.idle);
              continue;
            }
            final invalid = const {
              'invalid',
              'incompatible',
              'conflict',
            }.contains(result.state);
            final failure = _error(PlatformException(code: result.state));
            if (invalid) {
              await _cleanUpDownload(target!);
              _requireRedownload(failure);
            } else {
              _set(UpdateStage.ready, failure);
            }
        }
      } catch (error) {
        if (!disposed && hasSession) {
          _set(stage, '暂时无法查询系统安装状态，请稍后重试');
        }
      }
    } while (_refreshAgain && _apkAllowed);
  }

  void _scheduleStatus() {
    _poll?.cancel();
    if (!_apkAllowed || !_foreground || _pollStep >= _delays.length) return;
    _poll = Timer(Duration(seconds: _delays[_pollStep++]), _receipt);
  }

  Future<void> confirm() async {
    final id = _sessionId;
    if (!_apkAllowed ||
        id == null ||
        stage != UpdateStage.confirm ||
        _installing ||
        !_visible ||
        !_foreground) {
      return;
    }
    _installing = true;
    _launchOnReceipt = false;
    final visibility = _interruptions;
    try {
      await beforeInstall();
      if (_interrupted(visibility)) return;
      await platform.confirm(id);
      _set(UpdateStage.waiting);
      _scheduleStatus();
    } catch (error) {
      _set(UpdateStage.confirm, _error(error));
    } finally {
      _finishAction();
      if (_refreshAgain && _refreshing == null) _receipt();
    }
  }

  Future<void> abandon() async {
    if (!_apkAllowed ||
        !hasSession ||
        !canAbandon ||
        _installing ||
        _sessionId == null) {
      return;
    }
    _installing = true;
    try {
      await platform.abandon(_sessionId!);
      _poll?.cancel();
      _launchOnReceipt = false;
      canAbandon = false;
      _sessionId = null;
      _set(UpdateStage.idle, '已取消安装，请重新检查更新');
    } catch (error) {
      _set(stage, _error(error));
    } finally {
      _finishAction();
    }
  }

  String _error(Object error) {
    if (error is UpdateFailure) return error.message;
    if (error is! PlatformException) return '操作失败，请稍后重试';
    return switch (error.code) {
      'hash' => '安装包不完整或校验失败，请重新下载',
      'storage' => '无法写入安装包，请检查剩余空间',
      'certificate_unavailable' => '系统未能读取签名证书，无法验证更新',
      'multiple_signers' => '检测到多个签名，无法验证更新',
      'installed_signer' => '当前应用签名与发布证书不匹配，无法覆盖更新',
      'signer' => '下载的安装包签名与发布证书不匹配，已阻止安装',
      'package_name' => '应用包名不匹配，已阻止安装',
      'conflict' => '系统报告安装包与已安装的应用冲突',
      'stale' => '本机已有相同或更高版本，请重新检查',
      'incompatible' => '安装包与设备不兼容',
      'invalid' => '安装包信息不匹配，已阻止安装',
      'settings' => '无法打开安装来源设置，请在系统设置中手动授权',
      'blocked' => '系统已阻止安装，请检查来源权限或设备管理策略',
      'verification' => '系统未能完成开发者验证，请查看系统提示',
      'aborted' => '安装已取消或中止，可稍后重试',
      'foreground' => '请返回前台后继续安装',
      'busy' => '系统仍在处理上次安装，请稍后查看状态',
      'permission' => '请先允许 TrafArch 安装应用',
      _ => '未能完成安装，请检查系统状态后重试',
    };
  }

  @override
  void dispose() {
    service.cancelCheck();
    _poll?.cancel();
    _transfer?.cancel();
    platform.listen(null);
    if (_ownsResolver) resolver.dispose();
    super.dispose();
  }
}
