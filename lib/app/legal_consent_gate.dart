import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../features/settings/presentation/legal_document_links.dart';
import '../features/settings/presentation/firebase_analytics_tile.dart';
import '../platform/analytics/firebase_collection.dart';
import '../platform/browser/feedback_browser.dart';
import '../platform/storage/settings_store.dart';
import '../gallery/gallery_consent_screen.dart';
import '../gallery/gallery_color_engine.dart';
import '../gallery/gallery_theme.dart';
import 'startup_placeholder.dart';

class LegalConsentGate extends StatefulWidget {
  const LegalConsentGate({super.key, required this.child, this.settingsStore});

  final Widget child;
  final SettingsStore? settingsStore;

  // Only the default app shares the default gate's short-lived disk read.
  // A custom store or dependency factory keeps its own source of truth.
  static FileSettingsStore? startupStoreOf(BuildContext context) =>
      context.findAncestorStateOfType<_LegalConsentGateState>()?._files;

  static Future<GalleryMonetColors?>? takeStartupColors(
    BuildContext context,
    SettingsStore store,
  ) {
    final gate = context.findAncestorStateOfType<_LegalConsentGateState>();
    if (gate == null ||
        !identical(store, gate._files) ||
        gate._files?.hasStartupRead != true) {
      return null;
    }
    final colors = gate._startupColors;
    gate._startupColors = null;
    return colors;
  }

  static Color? transitionCanvasOf(BuildContext context) {
    final gate = context.findAncestorStateOfType<_LegalConsentGateState>();
    if (gate == null || !gate._leavingPrompt) return null;
    return GalleryTokens.forPalette(
      'blue',
      monet: gate._consentMonet,
      dark: MediaQuery.platformBrightnessOf(context) == Brightness.dark,
      highContrast: MediaQuery.highContrastOf(context),
    ).canvas;
  }

  @override
  State<LegalConsentGate> createState() => _LegalConsentGateState();
}

class _LegalConsentGateState extends State<LegalConsentGate>
    with WidgetsBindingObserver {
  late final _files = widget.settingsStore == null ? FileSettingsStore() : null;
  late final _store = widget.settingsStore ?? _files!;
  Future<GalleryMonetColors?>? _startupColors;
  bool _leavingPrompt = false;
  bool? _accepted;
  GalleryMonetColors? _consentMonet;
  bool _saving = false;
  String? _error;
  String? _analyticsError;
  bool _analyticsAvailable = false;
  bool _analyticsEnabled = false;
  bool _disableUnconfirmed = false;
  Future<void>? _restoringAnalytics;
  bool _restoreSuperseded = false;
  static const _legalVersion = 'v3';
  static const _withAnalytics = '$_legalVersion:analytics-on';
  static const _withoutAnalytics = '$_legalVersion:analytics-off';
  static const _stopError = '已保存关闭选择，但未能确认 Firebase 分析已停止。请重启后重试。';

  String _receipt(bool enabled) => enabled ? _withAnalytics : _withoutAnalytics;
  bool get _canEnableAnalytics =>
      _analyticsAvailable && _restoringAnalytics == null;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _files?.finishStartupRead();
    super.dispose();
  }

  void _startHandoff() {
    WidgetsBinding.instance.addObserver(this);
    final request = _startupColors = _loadConsentColors();
    request.then((colors) {
      // If the palette arrives before mounting the app, the very first
      // build can use it without an otherwise empty FutureBuilder frame.
      if (mounted && identical(_startupColors, request)) {
        _startupColors = SynchronousFuture(colors);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A wallpaper change while the app is away invalidates this sample.
    if (state != AppLifecycleState.resumed) _startupColors = null;
  }

  void _finishHandoff() {
    // Preference, appearance and palette reads all start during the first
    // build of the app. Never keep their snapshot for later user actions.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.removeObserver(this);
      _files?.finishStartupRead();
      _startupColors = null;
    });
  }

  Future<void> _load() async {
    String? receipt;
    try {
      final read =
          _files?.readStartupConsent() ??
          _store.read(SettingsKeys.legalConsent);
      receipt = await read.timeout(const Duration(seconds: 3));
    } catch (_) {
      _files?.finishStartupRead();
      _error = '无法读取同意记录，请重新确认。';
    }
    if (!mounted) return;
    final accepted = receipt == _withAnalytics || receipt == _withoutAnalytics;
    // The stored choice must remain revocable even without the SDK.
    _analyticsEnabled = receipt == _withAnalytics;
    // Both platform requests use the Android main thread. Dispatch the one
    // that determines the first frame before the optional analytics query.
    final promptColors = accepted ? null : _loadConsentColors();
    if (accepted && _files != null) _startHandoff();
    final analytics = _restoringAnalytics = _initializeAnalytics(
      receipt,
      accepted: accepted,
    );
    if (accepted) {
      // Only the local receipt gates the app. Keep the same child mounted
      // while the optional SDK catches up with the saved preference.
      setState(() => _accepted = true);
      _finishHandoff();
    } else {
      // Documents and decline can be used as soon as the theme is ready.
      // Do not offer a choice or accept until its initial value is known.
      _files?.finishStartupRead();
      _consentMonet = await promptColors!.timeout(
        galleryStartupColorTimeout,
        onTimeout: () => null,
      );
      if (!mounted) return;
      setState(() => _accepted = false);
    }
    await analytics;
    if (mounted) setState(() => _restoringAnalytics = null);
  }

  Future<void> _initializeAnalytics(
    String? receipt, {
    required bool accepted,
  }) async {
    try {
      _analyticsAvailable = await FirebaseCollection.available();
      // A revocation supersedes this startup choice even if the local write
      // fails before the query returns. Leave the switch available for retry.
      if (!mounted || _restoreSuperseded) return;
      if (!accepted) {
        _analyticsEnabled =
            _analyticsAvailable &&
            _error == null &&
            receipt != 'v2:analytics-off';
      } else if (_analyticsEnabled && _files?.startupConsentChanged == true) {
        // Never pass an old opt-in to the SDK after another writer revoked
        // it. On a failed recheck remain opted out and use the normal retry.
        _analyticsEnabled = false;
        final current = await _files!.readLatestConsent().timeout(
          const Duration(seconds: 3),
        );
        if (!mounted || _restoreSuperseded) return;
        _analyticsEnabled = current == _withAnalytics;
      }
      if (_analyticsAvailable) {
        await FirebaseCollection.setEnabled(accepted && _analyticsEnabled);
      }
    } catch (_) {
      if (!mounted && !_saving) return;
      _analyticsError ??= !_analyticsAvailable && _analyticsEnabled
          ? '暂时无法确认 Firebase 分析状态，仍可撤回已保存的授权。'
          : '暂时无法确认 Firebase 分析状态，请重启后重试。';
      if (!accepted) {
        _analyticsAvailable = false;
        _analyticsEnabled = false;
      }
      try {
        await FirebaseCollection.setEnabled(false);
      } catch (_) {
        _disableUnconfirmed = true;
      }
    }
  }

  Future<GalleryMonetColors?> _loadConsentColors() async {
    try {
      const key = SettingsKeys.monetEnabled;
      final saved = _files?.startupValues(const [key]);
      final enabled = saved == null ? await _store.read(key) : saved[key];
      if (!mounted || enabled == 'false') return null;
      return await readGallerySystemMonet();
    } catch (_) {
      // An appearance preference must never change the consent decision.
      return null;
    }
  }

  void _selectAnalytics(bool enabled) =>
      setState(() => _analyticsEnabled = enabled);

  // The switch follows the local receipt. Keep it disabled until the SDK
  // also acknowledges this choice, including a compensating opt-out.
  void _publishSavedChoice(bool enabled) {
    if (_analyticsEnabled == enabled) return;
    _analyticsEnabled = enabled;
    if (mounted) setState(() {});
  }

  Future<void> _saveConsent(bool enabled) async {
    final restoring = _restoringAnalytics;
    final choice = _analyticsAvailable && enabled;
    await _store.write(SettingsKeys.legalConsent, _receipt(choice));
    _publishSavedChoice(choice);
    if (restoring != null) {
      // Commit opt-out immediately, then serialize the stop behind any
      // in-flight SDK call. The checkpoint must observe this whole operation.
      await restoring;
      _analyticsError = null;
    }
    if (!_analyticsAvailable) {
      // Retry only if the startup query and fallback stop both failed.
      // Builds that reported no analytics service stay offline.
      if (_disableUnconfirmed) {
        try {
          await FirebaseCollection.setEnabled(false);
          _disableUnconfirmed = false;
        } catch (_) {
          _analyticsError = _stopError;
        }
      }
      return;
    }
    // The local consent record has committed. Keep the switch in sync with
    // that record even if the optional SDK or the compensating write fails.
    try {
      await FirebaseCollection.setEnabled(enabled);
    } catch (_) {
      if (enabled) {
        try {
          await _store.write(SettingsKeys.legalConsent, _withoutAnalytics);
          _publishSavedChoice(false);
          _analyticsError = '未能更新 Firebase 分析，请重试。';
        } catch (_) {
          _analyticsError = '分析开启失败，未能保存关闭选择。请重新关闭。';
        }
      }
      try {
        await FirebaseCollection.setEnabled(false);
      } catch (_) {
        _analyticsError = _analyticsEnabled
            ? '未能确认分析状态，也未能保存关闭选择。请重新关闭。'
            : _stopError;
      }
    }
  }

  Future<bool>? _analyticsWrite;
  Future<bool>? _pendingWrite() => _analyticsWrite;
  int _failedChoices = 0;
  int _failureRevision() => _failedChoices;

  void _updateAnalytics(bool enabled) {
    if (_saving ||
        (enabled && !_canEnableAnalytics) ||
        enabled == _analyticsEnabled) {
      return;
    }
    setState(() {
      _saving = true;
      if (_restoringAnalytics != null) _restoreSuperseded = true;
      _analyticsError = null;
    });
    _analyticsWrite = _saveAnalyticsChoice(enabled);
  }

  Future<bool> _saveAnalyticsChoice(bool enabled) async {
    var saved = false;
    try {
      await _saveConsent(enabled);
      saved = _analyticsError == null;
      return saved;
    } catch (_) {
      if (mounted) setState(() => _analyticsError = '未能更新 Firebase 分析，请重试。');
      return false;
    } finally {
      if (!saved) _failedChoices++;
      _analyticsWrite = null;
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _accept(Future<void> Function()? afterSave) async {
    if (_saving || _restoringAnalytics != null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await _saveConsent(_analyticsEnabled);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '未能保存同意记录，请重试。';
      });
      return;
    }
    if (!mounted) return;
    // Use the existing dialog exit to prepare the newly committed settings.
    // The already displayed prompt cannot be covered by a native splash.
    _leavingPrompt = true;
    if (_files case final files?) {
      files.readStartupConsent().ignore();
      _startHandoff();
    }
    await afterSave?.call();
    if (mounted) {
      setState(() {
        _accepted = true;
        _saving = false;
      });
      _finishHandoff();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_accepted == true) return _scope(widget.child, _updateAnalytics);
    if (_accepted == null) return const StartupPlaceholder();
    final prompt = LegalConsentPrompt._(
      _saving ? null : _accept,
      _error,
      _restoringAnalytics != null,
    );
    return _scope(
      GalleryConsentScreen(prompt, monet: _consentMonet),
      _selectAnalytics,
    );
  }

  Widget _scope(Widget child, ValueChanged<bool> onChanged) =>
      AnalyticsPreferenceScope(
        enabled: _analyticsEnabled,
        available: _analyticsAvailable,
        error:
            _analyticsError ??
            (_restoringAnalytics == null ? null : '正在确认 Firebase 分析状态。'),
        onChanged: !_saving && (_analyticsEnabled || _canEnableAnalytics)
            ? onChanged
            : null,
        pendingWrite: _pendingWrite,
        failureRevision: _failureRevision,
        child: child,
      );
}

class LegalConsentPrompt {
  const LegalConsentPrompt._(this._accept, this._error, this._pending);

  static const title = '使用 TrafArch 前请确认';
  final Future<void> Function(Future<void> Function()?)? _accept;
  final String? _error;
  final bool _pending;

  Widget content({LegalLinkNotice? onLinkNotice}) => Builder(
    builder: (context) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('请阅读以下两份文件。点按名称可查看全文，同意两者后才能继续使用。'),
        LegalDocumentLinks(
          openWebLink: const MethodChannelFeedbackBrowser().open,
          onNotice: onLinkNotice,
        ),
        if (_pending)
          const ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Firebase 分析'),
            subtitle: Text('正在确认 Firebase 分析状态。'),
          )
        else
          const FirebaseAnalyticsTile(compact: true),
        if (_error case final message?)
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    ),
  );

  List<Widget> actions({Future<void> Function()? afterSave}) => [
    TextButton(
      onPressed: _accept == null ? null : SystemNavigator.pop,
      child: const Text('不同意并退出'),
    ),
    FilledButton(
      onPressed: _accept == null || _pending ? null : () => _accept(afterSave),
      child: const Text('同意并继续'),
    ),
  ];
}
