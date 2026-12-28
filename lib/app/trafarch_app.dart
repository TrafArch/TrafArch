import 'dart:async';

import 'package:flutter/widgets.dart';

import '../features/settings/presentation/firebase_analytics_tile.dart';
import '../gallery/gallery_app.dart';
import '../gallery/gallery_preferences.dart';
import '../platform/storage/settings_store.dart';
import 'app_dependencies.dart';
import 'legal_consent_gate.dart';
import 'startup_placeholder.dart';

class TransitCardAnalyzerApp extends StatefulWidget {
  const TransitCardAnalyzerApp({
    super.key,
    this.createDependencies,
    this.enableUpdateChecks = true,
  });

  /// The root widget owns the returned state's initialization and disposal.
  final AppDependencies Function()? createDependencies;
  final bool enableUpdateChecks;

  @override
  State<TransitCardAnalyzerApp> createState() => _TransitCardAnalyzerAppState();
}

class _TransitCardAnalyzerAppState extends State<TransitCardAnalyzerApp>
    with WidgetsBindingObserver {
  late final AppDependencies _app;
  late final GalleryPreferences _preferences;
  bool _startupUpdateShown = false;

  @override
  void initState() {
    super.initState();
    _app =
        widget.createDependencies?.call() ??
        AppDependencies(
          settingsStore: LegalConsentGate.startupStoreOf(context),
        );
    final store = _app.settings.store;
    _preferences = GalleryPreferences(
      readEnabled: () async =>
          await store.read(SettingsKeys.galleryPredictiveBackEnabled) !=
          'false',
      writeEnabled: (value) =>
          store.write(SettingsKeys.galleryPredictiveBackEnabled, '$value'),
      readGlance: () => store.read(SettingsKeys.gallerySidebarGlance),
      writeGlance: (value) =>
          store.write(SettingsKeys.gallerySidebarGlance, value),
    )..load();
    _app.settings
      ..finishUiPreferenceWrites = _preferences.finishPreferenceWrites
      ..retryUiPreferenceWrites = _preferences.retryUnsavedPreferences
      ..hasUnsavedUiPreferences = () => _preferences.hasUnsavedPreferences;
    final consent = context
        .getInheritedWidgetOfExactType<AnalyticsPreferenceScope>();
    _app.settings.pendingConsentWrite = consent?.pendingWrite;
    _app.settings.consentFailureRevision = consent?.failureRevision;
    WidgetsBinding.instance.addObserver(this);
    unawaited(_app.init(afterFirstFrame: waitForStartupFrame(() => mounted)));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _preferences.dispose();
    _app.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) &&
        _app.scanning &&
        !_app.finishingReadLocally) {
      unawaited(_app.stop());
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_app.flushDiagnostics());
    }
  }

  @override
  void didHaveMemoryPressure() {
    unawaited(_app.handleMemoryPressure(false));
  }

  bool _claimStartupUpdatePrompt() {
    if (_startupUpdateShown) return false;
    _startupUpdateShown = true;
    return true;
  }

  @override
  Widget build(BuildContext context) => GalleryApp(
    liveApp: _app,
    preferences: _preferences,
    claimStartupUpdatePrompt: widget.enableUpdateChecks
        ? _claimStartupUpdatePrompt
        : null,
    checkReferenceUpdates: widget.enableUpdateChecks
        ? _app.checkReferenceUpdatesAtStartup
        : null,
    openWebLink: _app.openWebLink,
    openEmail: _app.openFeedbackEmail,
  );
}
