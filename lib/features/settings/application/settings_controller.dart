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
  final _unsaved = <String>{};
  bool get hasUnsavedSettings => _unsaved.isNotEmpty;

  Future<void> retryUnsavedSettings() => Future.wait([
    for (final key in _unsaved.toList()) _set(key, _values[key]!),
  ]);
  bool get loggingEnabled => _values[SettingsKeys.loggingEnabled] == 'true';
  bool get autoSaveEnabled => _values[SettingsKeys.autoSaveEnabled] == 'true';
  ArchiveConflictPolicy get archiveConflictPolicy => _archiveConflictPolicy;
  bool get includeShanghaiOverdraft =>
      _values[SettingsKeys.includeShanghaiOverdraft] == 'true';
  bool get includeOctopusOverdraft =>
      _values[SettingsKeys.includeOctopusOverdraft] == 'true';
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

  Future<void> openWebLink(Uri url) => _browser.open(url);

  Future<void> initialize() => _initialization ??= () async {
    for (final key in [
      SettingsKeys.loggingEnabled,
      SettingsKeys.autoSaveEnabled,
      SettingsKeys.includeShanghaiOverdraft,
      SettingsKeys.includeOctopusOverdraft,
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
    return _set(SettingsKeys.archiveConflictPolicy, value.name);
  }

  Future<void> setIncludeShanghaiOverdraft(bool value) =>
      _set(SettingsKeys.includeShanghaiOverdraft, value.toString());
  Future<void> setIncludeOctopusOverdraft(bool value) =>
      _set(SettingsKeys.includeOctopusOverdraft, value.toString());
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
      try {
        await store.write(key, value);
        if (disposed || _revisions[key] != revision) return;
        final recovered = _unsaved.remove(key);
        if (_unsaved.isEmpty) persistenceError = null;
        if (recovered) notifyListeners();
      } catch (e) {
        if (disposed || _revisions[key] != revision) return;
        persistenceError = '$e';
        _unsaved.add(key);
        notifyListeners();
      }
    });
  }
}
