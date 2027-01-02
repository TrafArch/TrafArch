import 'dart:convert';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:url_launcher/url_launcher.dart';

import '../../../platform/browser/feedback_browser.dart';
import '../../../platform/storage/settings_store.dart';
import '../../../platform/storage/app_logger.dart';
import '../../../shared/application/owned_notifier.dart';
import '../../../shared/domain/archive_conflict_policy.dart';
import '../../../shared/domain/tft_balance_source.dart';

class SettingsController extends OwnedNotifier {
  @Deprecated('随时读取已在正式版移除，仅用于旧安装迁移兼容。')
  bool get readAnytimeEnabled => _values[SettingsKeys.readAnytimeEnabled] == 'true';
  SettingsController(this.store, this.logger);
  static const FeedbackBrowser _browser = MethodChannelFeedbackBrowser();
  final SettingsStore store;
  final AppLogger logger;
  final Map<String, String> _values = {};
  final Map<String, int> _revisions = {};
  ArchiveConflictPolicy? _archiveConflictPolicy =
      ArchiveConflictPolicy.overwrite;
  bool _archiveConflictPolicyChosen = false;
  Future<void>? _initialization;
  Future<void>? _appearance;
  bool _appearanceReady = false;
  bool get appearanceReady => _appearanceReady;
  bool _initialized = false;
  bool get initialized => _initialized;
  Future<void> _writes = Future.value();
  Future<void> Function()? finishUiPreferenceWrites;
  bool Function()? hasUnsavedUiPreferences;
  Future<void> Function()? retryUiPreferenceWrites;
  Future<bool>? Function()? pendingConsentWrite;
  int Function()? consentFailureRevision;
  String? persistenceError;
  final _unsaved = <String>{};
  bool get hasUnsavedSettings =>
      _unsaved.isNotEmpty || (hasUnsavedUiPreferences?.call() ?? false);

  /// Include reversals queued while an earlier write is still in progress.
  /// Returns whether the consent gate confirmed any choice in this interval.
  /// Other failed settings remain retryable through [hasUnsavedSettings].
  Future<bool> finishWrites({List<Future<void>> waitingFor = const []}) async {
    // A choice can start and fail entirely while another file is being
    // written. A previous checkpoint's failure must not block a fresh retry.
    final failures = consentFailureRevision?.call();
    var consentSaved = true;
    Future<void>? finished;
    while (true) {
      final pending = _writes;
      // The consent gate owns both its receipt and the SDK acknowledgement.
      // Capture an in-flight choice before yielding to any other queue.
      final consent = pendingConsentWrite?.call();
      // A later choice can arrive while the recovery or archive file is
      // being written. Include those writes in the first check only.
      await Future.wait<void>([
        ...waitingFor,
        if (!identical(pending, finished)) pending,
        if (consent != null)
          consent.then((saved) {
            if (!saved) consentSaved = false;
          }),
      ]);
      waitingFor = const [];
      finished = pending;
      if (finishUiPreferenceWrites case final finish?) await finish();
      final current = pendingConsentWrite?.call();
      if (identical(pending, _writes) &&
          (current == null || identical(current, consent))) {
        return consentSaved && failures == consentFailureRevision?.call();
      }
    }
  }

  Future<void> retryUnsavedSettings() => Future.wait([
    for (final key in _unsaved.toList()) _set(key, _values[key]!),
    if (retryUiPreferenceWrites case final retry?) retry(),
  ]);
  bool get loggingEnabled => _values[SettingsKeys.loggingEnabled] == 'true';
  bool get autoSaveEnabled => _values[SettingsKeys.autoSaveEnabled] == 'true';
  // A read failure cannot grant permission to replace an existing archive.
  // Keep it distinct from an explicit "ask" so the user can choose that too.
  ArchiveConflictPolicy? get configuredArchiveConflictPolicy =>
      _archiveConflictPolicy;
  ArchiveConflictPolicy get archiveConflictPolicy =>
      _archiveConflictPolicy ?? ArchiveConflictPolicy.ask;
  bool get includeShanghaiOverdraft =>
      _values[SettingsKeys.includeShanghaiOverdraft] == 'true';
  bool get includeOctopusOverdraft =>
      _values[SettingsKeys.includeOctopusOverdraft] == 'true';

  static String _tftKey(TftCardKind kind) => switch (kind) {
    TftCardKind.tunion => SettingsKeys.tftTunionBalance,
    TftCardKind.standalone => SettingsKeys.tftStandaloneBalance,
  };
  TftBalanceSource tftBalanceSource(TftCardKind kind) =>
      kind.restore(_values[_tftKey(kind)]);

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

  // Start the first-frame read independently of unrelated settings and share
  // it with the live UI. Apply the timeout to the read, not the assignment:
  // a late disk response must never repaint the already visible theme.
  Future<void> initializeAppearance() => _appearance ??= _restoreAppearance();

  Future<void> _restoreAppearance() async {
    const keys = [
      SettingsKeys.themeMode,
      SettingsKeys.monetEnabled,
      SettingsKeys.manualPalette,
      SettingsKeys.dockedNavigation,
    ];
    final source = store;
    final values = source is FileSettingsStore
        ? source.startupValues(keys)
        : null;
    if (values == null) {
      await Future.wait<void>([
        for (final key in keys)
          _restore(key, timeout: const Duration(seconds: 1)),
      ]);
    } else if (!disposed) {
      for (final entry in values.entries) {
        if (!_revisions.containsKey(entry.key)) {
          _values[entry.key] = entry.value;
        }
      }
    }
    if (!disposed) _appearanceReady = true;
  }

  Future<void> _restore(String key, {Duration? timeout}) async {
    try {
      final read = store.read(key);
      final value = await (timeout == null ? read : read.timeout(timeout));
      if (!disposed && value != null && !_revisions.containsKey(key)) {
        _values[key] = value;
      }
    } catch (e) {
      if (!disposed) persistenceError = '$e';
    }
    // A scan can start while unrelated settings are still loading. Use
    // the effective value, including a newer choice made during the read.
    if (key == SettingsKeys.loggingEnabled && !disposed) {
      logger.enabled = loggingEnabled;
    }
  }

  Future<void> initialize() => _initialization ??= () async {
    // Start independent reads together so the file store can share one read.
    // Appearance and logging still take effect as soon as each is ready.
    await Future.wait<void>([
      initializeAppearance(),
      for (final key in [
        SettingsKeys.loggingEnabled,
        SettingsKeys.autoSaveEnabled,
        SettingsKeys.includeShanghaiOverdraft,
        SettingsKeys.includeOctopusOverdraft,
        for (final kind in TftCardKind.values) _tftKey(kind),
        SettingsKeys.hapticEnabled,
      ])
        _restore(key),
      _restoreArchiveConflictPolicy(),
    ]);
    if (disposed) return;
    _initialized = true;
    notifyListeners();
  }();

  Future<void> _restoreArchiveConflictPolicy() async {
    try {
      final raw = await store.read(SettingsKeys.archiveConflictPolicy);
      if (!disposed && !_archiveConflictPolicyChosen && raw != null) {
        _archiveConflictPolicy = ArchiveConflictPolicy.parse(raw);
      }
    } catch (e) {
      if (!disposed && !_archiveConflictPolicyChosen) {
        persistenceError = '$e';
        _archiveConflictPolicy = null;
      }
    }
  }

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

  Future<void> setTftBalanceSource(TftCardKind kind, TftBalanceSource source) {
    if (!kind.sources.contains(source) ||
        (_initialized && tftBalanceSource(kind) == source)) {
      return Future.value();
    }
    return _set(_tftKey(kind), source.name);
  }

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

  bool get walletOrderUnsaved =>
      _unsaved.contains(SettingsKeys.galleryWalletOrder);

  // Keep the previous completed move as a fallback if a later drag fails.
  Future<void> setWalletOrder(List<String> ids) =>
      _set(SettingsKeys.galleryWalletOrder, jsonEncode(ids), coalesce: false);

  Future<void> _set(String key, String value, {bool coalesce = true}) {
    if (disposed) return Future.value();
    final revision = _revisions[key] = (_revisions[key] ?? 0) + 1;
    _values[key] = value;
    logger.enabled = loggingEnabled;
    // Publish the selected value before persistence: widget interaction never
    // waits for queued disk writes, including rapid reversals.
    notifyListeners();
    return _writes = _writes.then((_) async {
      // Coalesce stale pending values for this key; the latest intent wins.
      // Disposal stops new input and notifications, but must not drop a
      // setting the user has already selected, e.g. disabling local logs.
      if (coalesce && _revisions[key] != revision) return;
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
