import 'package:flutter/material.dart' show ThemeMode;
import 'package:url_launcher/url_launcher.dart';

import '../../../platform/browser/feedback_browser.dart';
import '../../../platform/storage/settings_store.dart';
import '../../../platform/storage/app_logger.dart';
import '../../../shared/application/owned_notifier.dart';
import '../../../shared/domain/archive_conflict_policy.dart';

class SettingsController extends OwnedNotifier {
  SettingsController(
    this.store,
    this.logger, {
    this._browser = const MethodChannelFeedbackBrowser(),
  });
  final SettingsStore store;
  final AppLogger logger;
  final FeedbackBrowser _browser;
  final Map<String, String> _values = {};
  final Map<String, int> _revisions = {};
  ArchiveConflictPolicy _archiveConflictPolicy =
      ArchiveConflictPolicy.overwrite;
  bool _archiveConflictPolicyChosen = false;
  Future<void>? _initialization;
  bool _initialized = false;
  bool get initialized => _initialized;
  Future<void> _writes = Future.value();
  String? persistenceError;
  bool openingFeedbackSurvey = false;
  String? feedbackBrowserError;

  /// 无可用浏览器时链接已自动复制到剪贴板，界面据此弹一次气泡提示。
  String? feedbackBrowserNotice;

  void clearFeedbackBrowserNotice() => feedbackBrowserNotice = null;

  bool get loggingEnabled => _values[SettingsKeys.loggingEnabled] == 'true';
  bool get autoSaveEnabled => _values[SettingsKeys.autoSaveEnabled] == 'true';
  ArchiveConflictPolicy get archiveConflictPolicy => _archiveConflictPolicy;
  bool get includeShanghaiOverdraft =>
      _values[SettingsKeys.includeShanghaiOverdraft] == 'true';
  bool get monetEnabled =>
      (_values[SettingsKeys.monetEnabled] ?? 'true') == 'true';
  bool get hapticEnabled =>
      (_values[SettingsKeys.hapticEnabled] ?? 'true') == 'true';
  ThemeMode get themeMode => switch (_values[SettingsKeys.themeMode]) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };
  String get manualPalette => _values[SettingsKeys.manualPalette] ?? 'blue';
  bool get dockedNavigation => _values[SettingsKeys.dockedNavigation] == 'true';

  Future<bool> openFeedbackEmail(String address) async {
    try {
      return await launchUrl(
        Uri(scheme: 'mailto', path: address),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }

  Future<bool> openFeedbackQqGroup(String groupNumber, Uri joinUrl) async {
    final qqUrl = Uri(
      scheme: 'mqqapi',
      host: 'card',
      path: '/show_pslcard',
      queryParameters: {
        'src_type': 'internal',
        'version': '1',
        'uin': groupNumber,
        'card_type': 'group',
        'source': 'qrcode',
      },
    );
    // 直接启动 QQ；未安装或唤起失败时交给外部浏览器打开原邀请页。
    // 不先用 canLaunchUrl 查询，避免 Android 包可见性限制导致误判。
    for (final url in [qqUrl, joinUrl]) {
      if (disposed) return false;
      try {
        if (await launchUrl(url, mode: LaunchMode.externalApplication)) {
          return true;
        }
      } catch (_) {
        // 启动失败继续尝试网页，均不可用时由反馈页提示复制群号。
      }
    }
    return false;
  }

  Future<void> openWebLink(Uri url) => _browser.open(url);

  Future<void> openFeedbackSurvey(Uri url) async {
    if (disposed || openingFeedbackSurvey) return;
    openingFeedbackSurvey = true;
    feedbackBrowserError = null;
    notifyListeners();
    try {
      await _browser.open(url);
    } on FeedbackBrowserException catch (error) {
      if (disposed) return;
      if (error.copiedToClipboard) {
        // 链接已在浏览器层复制入剪贴板：不阻塞页面，仅提示气泡。
        feedbackBrowserNotice = error.message;
      } else {
        feedbackBrowserError = error.message;
      }
    } catch (_) {
      if (!disposed) feedbackBrowserError = '问卷暂时无法打开，请重试或复制问卷链接。';
    } finally {
      if (!disposed) {
        openingFeedbackSurvey = false;
        notifyListeners();
      }
    }
  }

  Future<void> initialize() => _initialization ??= () async {
    for (final key in [
      SettingsKeys.loggingEnabled,
      SettingsKeys.autoSaveEnabled,
      SettingsKeys.includeShanghaiOverdraft,
      SettingsKeys.monetEnabled,
      SettingsKeys.hapticEnabled,
      SettingsKeys.themeMode,
      SettingsKeys.manualPalette,
      SettingsKeys.dockedNavigation,
    ]) {
      try {
        final value = await store.read(key);
        if (disposed) return;
        // 未保存过的键保留 getter 的默认值，不能被 null 覆盖成 false。
        if (value != null && !_revisions.containsKey(key)) {
          _values[key] = value;
        }
      } catch (e) {
        if (!disposed) persistenceError = '$e';
      }
    }
    try {
      final raw = await store.read(SettingsKeys.archiveConflictPolicy);
      if (!disposed && !_archiveConflictPolicyChosen && raw != null) {
        _archiveConflictPolicy = ArchiveConflictPolicy.parse(raw);
      }
    } catch (e) {
      if (!disposed) persistenceError = '$e';
    }
    if (disposed) return;
    logger.enabled = loggingEnabled;
    _initialized = true;
    notifyListeners();
  }();

  Future<void> setLoggingEnabled(bool value) async {
    if (disposed || value == loggingEnabled) return;
    final write = _set(SettingsKeys.loggingEnabled, value.toString());
    await write;
    await logger.flush();
  }

  Future<void> setAutoSaveEnabled(bool value) =>
      _set(SettingsKeys.autoSaveEnabled, value.toString());
  Future<void> setArchiveConflictPolicy(ArchiveConflictPolicy value) {
    if (disposed || (_initialized && value == _archiveConflictPolicy)) {
      return Future.value();
    }
    _archiveConflictPolicyChosen = true;
    _archiveConflictPolicy = value;
    notifyListeners();
    return _writes = _writes.then((_) async {
      try {
        await store.write(SettingsKeys.archiveConflictPolicy, value.name);
        if (!disposed) persistenceError = null;
      } catch (e) {
        if (!disposed) persistenceError = '$e';
      }
      notifyListeners();
    });
  }

  Future<void> setIncludeShanghaiOverdraft(bool value) =>
      _set(SettingsKeys.includeShanghaiOverdraft, value.toString());
  Future<void> setMonetEnabled(bool value) =>
      _set(SettingsKeys.monetEnabled, value.toString());
  Future<void> setHapticEnabled(bool value) =>
      _set(SettingsKeys.hapticEnabled, value.toString());
  Future<void> setThemeMode(ThemeMode value) =>
      _set(SettingsKeys.themeMode, value.name);
  Future<void> setManualPalette(String value) =>
      _set(SettingsKeys.manualPalette, value);
  Future<void> setDockedNavigation(bool value) =>
      _set(SettingsKeys.dockedNavigation, value.toString());

  Future<void> _set(String key, String value) {
    if (disposed) return Future.value();
    final revision = _revisions[key] = (_revisions[key] ?? 0) + 1;
    _values[key] = value;
    logger.enabled = loggingEnabled;
    // Publish the selected value before persistence: widget interaction never
    // waits for queued disk writes, including rapid reversals.
    notifyListeners();
    return _writes = _writes.then((_) async {
      // Coalesce stale pending values for this key; the latest intent wins.
      if (disposed || _revisions[key] != revision) return;
      var errorChanged = false;
      try {
        await store.write(key, value);
        if (!disposed && persistenceError != null) {
          persistenceError = null;
          errorChanged = true;
        }
      } catch (e) {
        if (!disposed && persistenceError != '$e') {
          persistenceError = '$e';
          errorChanged = true;
        }
      }
      // Avoid rebuilding the settings view a second time when the
      // optimistic value was already rendered; notify only for an error change.
      if (!disposed && errorChanged) notifyListeners();
    });
  }
}
