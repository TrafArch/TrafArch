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

  @override
  State<LegalConsentGate> createState() => _LegalConsentGateState();
}

class _LegalConsentGateState extends State<LegalConsentGate> {
  late final _store = widget.settingsStore ?? FileSettingsStore();
  bool? _accepted;
  GalleryMonetColors? _consentMonet;
  bool _saving = false;
  String? _error;
  String? _analyticsError;
  bool _analyticsAvailable = false;
  bool _analyticsEnabled = false;
  bool _disableUnconfirmed = false;
  static const _legalVersion = 'v3';
  static const _withAnalytics = '$_legalVersion:analytics-on';
  static const _withoutAnalytics = '$_legalVersion:analytics-off';
  static const _stopError = '已保存关闭选择，但未能确认 Firebase 分析已停止。请重启后重试。';

  String _receipt(bool enabled) => enabled ? _withAnalytics : _withoutAnalytics;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    String? receipt;
    try {
      receipt = await _store
          .read(SettingsKeys.legalConsent)
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      _error = '无法读取同意记录，请重新确认。';
    }
    if (!mounted) return;
    final accepted = receipt == _withAnalytics || receipt == _withoutAnalytics;
    // The stored choice must remain revocable even without the SDK.
    _analyticsEnabled = receipt == _withAnalytics;
    // Only the local receipt decides whether the prompt is required.
    // An optional SDK failure cannot invalidate a saved decision.
    try {
      _analyticsAvailable = await FirebaseCollection.available();
      if (!mounted) return;
      if (!accepted) {
        _analyticsEnabled =
            _analyticsAvailable &&
            _error == null &&
            receipt != 'v2:analytics-off';
      }
      if (_analyticsAvailable) {
        await FirebaseCollection.setEnabled(accepted && _analyticsEnabled);
      }
    } catch (_) {
      _analyticsError = !_analyticsAvailable && _analyticsEnabled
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
    if (!accepted && mounted) {
      _consentMonet = await _loadConsentColors().timeout(
        galleryStartupColorTimeout,
        onTimeout: () => null,
      );
    }
    if (mounted) setState(() => _accepted = accepted);
  }

  Future<GalleryMonetColors?> _loadConsentColors() async {
    try {
      if (await _store.read(SettingsKeys.monetEnabled) == 'false') return null;
      return await readGallerySystemMonet();
    } catch (_) {
      // An appearance preference must never change the consent decision.
      return null;
    }
  }

  void _selectAnalytics(bool enabled) =>
      setState(() => _analyticsEnabled = enabled);

  Future<void> _saveConsent(bool enabled) async {
    await _store.write(
      SettingsKeys.legalConsent,
      _receipt(_analyticsAvailable && enabled),
    );
    if (!_analyticsAvailable) {
      _analyticsEnabled = false;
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
    _analyticsEnabled = enabled;
    try {
      await FirebaseCollection.setEnabled(enabled);
    } catch (_) {
      if (enabled) {
        try {
          await _store.write(SettingsKeys.legalConsent, _withoutAnalytics);
          _analyticsEnabled = false;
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
        (!_analyticsAvailable && enabled) ||
        enabled == _analyticsEnabled) {
      return;
    }
    setState(() {
      _saving = true;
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
    if (_saving) return;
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
    await afterSave?.call();
    if (mounted) {
      setState(() {
        _accepted = true;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_accepted == true) return _scope(widget.child, _updateAnalytics);
    if (_accepted == null) return const StartupPlaceholder();
    final prompt = LegalConsentPrompt._(_saving ? null : _accept, _error);
    return _scope(
      GalleryConsentScreen(prompt, monet: _consentMonet),
      _selectAnalytics,
    );
  }

  Widget _scope(Widget child, ValueChanged<bool> onChanged) =>
      AnalyticsPreferenceScope(
        enabled: _analyticsEnabled,
        available: _analyticsAvailable,
        error: _analyticsError,
        onChanged: !_saving && (_analyticsAvailable || _analyticsEnabled)
            ? onChanged
            : null,
        pendingWrite: _pendingWrite,
        failureRevision: _failureRevision,
        child: child,
      );
}

class LegalConsentPrompt {
  const LegalConsentPrompt._(this._accept, this._error);

  static const title = '使用 TrafArch 前请确认';
  final Future<void> Function(Future<void> Function()?)? _accept;
  final String? _error;

  Widget content({LegalLinkNotice? onLinkNotice}) => Builder(
    builder: (context) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('请阅读以下两份文件。点按名称可查看全文，同意两者后才能继续使用。'),
        LegalDocumentLinks(
          openWebLink: const MethodChannelFeedbackBrowser().open,
          onNotice: onLinkNotice,
        ),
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
      onPressed: _accept == null ? null : () => _accept(afterSave),
      child: const Text('同意并继续'),
    ),
  ];
}
