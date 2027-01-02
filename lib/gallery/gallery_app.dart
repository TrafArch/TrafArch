import 'dart:async';
import 'dart:collection' show ListBase;
import 'dart:convert';
import 'dart:io' show File, Platform, ZLibCodec;
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui'
    as ui
    show Codec, FrameInfo, Gradient, Image, PathMetric, Picture, Shader;
import 'dart:ui'
    show
        ImageDescriptor,
        ImmutableBuffer,
        ImageFilter,
        ImageByteFormat,
        Size,
        lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart'
    show
        RenderAbstractViewport,
        RenderProxyBox,
        BoxHitTestResult,
        RenderWrap,
        WrapParentData;
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app/app_info.dart';
import '../app/app_dependencies.dart';
import '../app/legal_consent_gate.dart';
import '../app/startup_placeholder.dart';
import '../features/archive/application/amusement_ic_archive_projection.dart';
import '../features/archive/application/archive_card_expiry.dart';
import '../features/archive/application/archive_history.dart';
import '../features/archive/application/archive_transfer_controller.dart';
import '../features/archive/application/tu_reader_card_info.dart';
import '../features/archive/application/tu_reader_import.dart';
import '../features/archive/application/tu_reader_location.dart';
import '../features/archive/data/tu_reader_backup.dart';
import '../features/archive/application/archive_record_count.dart';
import '../features/archive/application/cu_archive_projection.dart';
import '../features/archive/application/suica_archive_projection.dart';
import '../features/archive/data/app_database.dart';
import '../features/archive/data/archive_display_index.dart';
import '../features/archive/data/archive_projection_pages.dart';
import '../features/archive/data/card_repository.dart';
import '../features/archive/domain/amusement_ic_archive_identity.dart';
import '../features/archive/domain/archive_balance.dart';
import '../features/archive/domain/archive_export_options.dart';
import '../features/archive/domain/card_archive_document.dart';
import '../features/archive/domain/card_name_extension.dart';
import '../features/archive/domain/card_session_snapshot.dart';
import '../features/archive/domain/card_types.dart';
import '../features/archive/domain/pending_card_save.dart';
import '../features/archive/domain/suica_archive_identity.dart';
import '../features/archive/domain/suica_manual_number.dart';
import '../features/archive/presentation/archive_balance_display.dart';
import '../protocols/transit/local/cards/macau_pass_card.dart';
import '../features/archive/presentation/archive_trip_presenter.dart';
import '../features/archive/presentation/archive_benefits.dart';
import '../features/archive/presentation/archive_discount_evidence.dart'
    show ArchiveDiscountEvidence;
import '../features/archive/presentation/shanghai_archive_mirrored_records.dart';
import '../features/archive/presentation/archive_transfer_dialogs.dart';
import '../features/expert/expert_city_union.dart';
import '../features/expert/expert_formatters.dart';
import '../features/expert/expert_transactions.dart';
import '../features/expert/recovered_process_evidence.dart';
import '../features/expert/recovered_raw_evidence.dart';
import '../features/home/presentation/result_labels.dart';
import '../features/qr/presentation/jt_t1179_qr_display.dart';
import '../features/qr/presentation/qr_validity_view.dart';
import '../protocols/transit/qr/jt_t1179_qr_parser.dart';
import '../features/qr/presentation/qr_acquire.dart';
import '../features/recovery/recovery_state.dart';
import '../features/reference_data/data/city_union_lookup_rules.dart';
import '../features/reference_data/data/tunion_knowledge_base.dart';
import '../features/reference_data/domain/tu_transit_facility.dart';
import '../features/reference_data/reference_update_tile.dart';
import '../features/scan/application/scan_controller.dart';
import '../features/settings/presentation/diagnostic_export_dialog.dart';
import '../features/settings/presentation/firebase_analytics_tile.dart';
import '../features/transit_analysis/balance_interpretation.dart';
import '../features/transit_analysis/cu_transaction_analysis.dart'
    show CuTransactionView;
import '../features/transit_analysis/shanghai_balance_display.dart';
import '../features/transit_analysis/tft_balances.dart';
import '../features/transit_analysis/transaction_scene.dart';
import '../features/transit_analysis/transfer_benefits.dart'
    show cityTransferRule;
import '../features/transit_analysis/tunion_analysis_models.dart';
import '../features/trips/annual_footprints.dart';
import '../features/trips/journey_transport_icon.dart';
import '../features/trips/transaction_scene_icon.dart';
import '../features/trips/cu_trip_presenter.dart';
import '../features/trips/journey_presentation.dart';
import '../features/trips/local_card_trip_presenter.dart';
import '../features/trips/suica_trip_presenter.dart'
    show suicaHistorySourceLabel;
import '../features/trips/trip_filters.dart';
import '../features/trips/trip_entry_presenter.dart';
import '../features/trips/trip_card_presentation.dart';
import '../features/updates/update_prompt.dart';
import '../platform/browser/feedback_browser.dart';
import '../platform/nfc/nfc_models.dart';
import '../platform/qr/qr_image_picker.dart';
import '../platform/storage/archive_document_store.dart';
import '../platform/storage/image_document_store.dart';
import '../protocols/felica/felica_hex.dart';
import '../protocols/felica/models/amusement_ic_data.dart';
import '../protocols/felica/models/felica_card_type.dart';
import '../protocols/felica/models/felica_capture.dart';
import '../protocols/felica/models/jpy_amount_formatter.dart';
import '../protocols/octopus/octopus_balance.dart';
import '../protocols/octopus/octopus_balance_reader.dart';
import '../protocols/transit/card_parser.dart';
import '../protocols/transit/city_union/city_union_file_parser.dart'
    show CityUnionFileParser;
import '../protocols/transit/city_union/city_union_models.dart';
import '../protocols/transit/multiapp/application_evidence.dart';
import '../protocols/transit/tunion/tunion_cash_log.dart';
import '../protocols/transit/tunion/tunion_models.dart';
import '../protocols/transit/tunion/tunion_process_parser.dart'
    show TUnionProcessParser;
import '../shared/app_support.dart';
import '../shared/presentation/application_evidence_panel.dart';
import '../shared/domain/archive_conflict_policy.dart';
import '../shared/domain/tft_balance_source.dart';
import 'annual_letter.dart';
import 'annual_letter_export.dart';
import 'gallery_appearance.dart';
import 'gallery_controller.dart';
import 'gallery_balance_presentation.dart';
import 'gallery_chart_palette.dart';
import 'gallery_color_engine.dart';
import 'gallery_color_space.dart';
import 'gallery_contributors.dart';
import 'gallery_data.dart';
import 'gallery_theme.dart';
import 'gallery_design.dart';
import 'gallery_layout.dart';
import '../platform/storage/settings_store.dart';
import 'gallery_preferences.dart';
import 'gallery_feedback.dart';
import 'gallery_knowledge_index.dart';
import 'gallery_motion.dart';
import 'gallery_popup.dart';
import '../shared/presentation/system_bars.dart';
import '../services/downloaded_visual_pack.dart';
import 'gallery_rail_line_catalog.dart';
import 'gallery_spending.dart';
import 'gallery_system_gesture.dart';
import 'gallery_archive_spending.dart';

part 'gallery_components.dart';
part 'gallery_surfaces.dart';
part 'gallery_appearance_settings.dart';
part 'gallery_amusement_card.dart';
part 'gallery_pages.dart';
part 'gallery_rail_line_badge.dart';
part 'gallery_inspection.dart';
part 'gallery_knowledge_search.dart';
part 'gallery_overlays.dart';
part 'gallery_modal.dart';
part 'gallery_trip_detail.dart';
part 'gallery_business_ticket.dart';
part 'gallery_business_foil.dart';
part 'gallery_trip_transition.dart';
part 'gallery_information.dart';
part 'gallery_navigation.dart';
part 'gallery_card_transition.dart';
part 'gallery_adaptive_navigation.dart';
part 'gallery_sidebar_glance.dart';
part 'gallery_navigation_item.dart';
part 'gallery_read_prompt.dart';
part 'gallery_wallet_item.dart';
part 'gallery_wallet_preload.dart';
part 'gallery_archive_index.dart';
part 'gallery_archive_pages.dart';
part 'gallery_archive_batches.dart';
part 'gallery_detail.dart';
part 'gallery_face_crop.dart';
part 'gallery_local_photo.dart';
part 'gallery_face_palette.dart';
part 'gallery_card_scrim.dart';
part 'gallery_live_read.dart';
part 'gallery_annual_archive.dart';
part 'gallery_annual_index.dart';
part 'gallery_annual_state.dart';
part 'gallery_annual_page.dart';
part 'gallery_annual_letter.dart';
part 'gallery_annual_ticket_art.dart';
part 'gallery_foreground_read.dart';
part 'gallery_live_archive.dart';
part 'gallery_live_knowledge.dart';

class GalleryApp extends StatefulWidget {
  const GalleryApp({
    super.key,
    this.controller,
    this.liveApp,
    this.claimStartupUpdatePrompt,
    this.checkReferenceUpdates,
    this.now = DateTime.now,
    this.openWebLink,
    this.openEmail,
    this.preferences,
    this.railLineCatalog,
    this.loadKnowledgeIndex = GalleryKnowledgeIndex.load,
  }) : assert(liveApp == null || controller == null);
  final GalleryController? controller;
  final AppDependencies? liveApp;
  final DateTime Function() now;
  final bool Function()? claimStartupUpdatePrompt;
  final Future<void> Function()? checkReferenceUpdates;
  final Future<void> Function(Uri)? openWebLink;
  final Future<bool> Function(String)? openEmail;
  final GalleryPreferences? preferences;
  final GalleryRailLineCatalog? railLineCatalog;
  final Future<GalleryKnowledgeIndex> Function() loadKnowledgeIndex;

  @override
  State<GalleryApp> createState() => _GalleryAppState();
}

class _GalleryAppState extends State<GalleryApp> {
  late final Future<GalleryController> _ready;
  GalleryController? _owned;
  _GalleryLiveRead? _liveRead;
  late final GalleryPreferences _preferences;
  late final AppLifecycleListener _systemColorLifecycle;
  GalleryMonetColors? _systemMonet;
  int _systemColorRequest = 0;
  Completer<void>? _startupMonet;
  // Null while bootstrapping or when there is no live preference listener.
  bool? _monetEnabled;

  /// Last palette read from storage or written successfully.
  String? _cachedMonet;
  bool _writingMonet = false;
  String? _pendingMonet;
  final _appearance = _GalleryAppearance();
  final _rootBackStack = _GalleryBackStack();
  late final _rootObservers = <NavigatorObserver>[_rootBackStack];
  Future<GalleryKnowledgeIndex>? _knowledgeIndex;
  KnowledgeBase? _indexedKnowledge;

  Future<GalleryKnowledgeIndex> _loadKnowledge() async {
    Future<GalleryKnowledgeIndex> Function() load = widget.loadKnowledgeIndex;
    if (widget.liveApp case final app?) {
      await app.references.initialize();
      final knowledge = app.knowledgeBase;
      if (!identical(knowledge, _indexedKnowledge)) {
        _indexedKnowledge = knowledge;
        _knowledgeIndex = null;
      }
      load = () =>
          GalleryKnowledgeIndex.loadPaths(knowledge?.packagePaths ?? const {});
    }
    final request = _knowledgeIndex ??= Future.sync(load);
    try {
      final index = await request;
      await _applySnapshotLineCounts(index);
      return index;
    } catch (_) {
      if (identical(request, _knowledgeIndex)) _knowledgeIndex = null;
      rethrow;
    }
  }

  /// 发布包索引本身不含「设计快照」的声明线路数。样例 fixtures 的 regions
  /// 提供了该值，载入后按体系 + 城市编码补进索引，搜索路径（城市页、
  /// 搜索结果摘要）因此与首页城市卡共用同一口径；live 的 regions 为空，
  /// 等价于不补。
  Future<void> _applySnapshotLineCounts(GalleryKnowledgeIndex index) async {
    final controller = await _ready;
    final systems = controller.data.knowledge['systems'];
    if (systems is! Map) return;
    index.applyDeclaredLineCounts({
      for (final entry in systems.entries)
        if (entry.value case final Map system)
          '${entry.key}': {
            if (system['regions'] case final List regions)
              for (final region in regions)
                if (region is Map &&
                    region['lineCount'] is int &&
                    region['code'] != null)
                  '${region['code']}': region['lineCount'] as int,
          },
    });
  }

  @override
  void initState() {
    super.initState();
    _systemColorLifecycle = AppLifecycleListener(
      onResume: () {
        _liveRead?.refreshCalendarDay();
        if (_monetEnabled != false) _refreshSystemMonet();
      },
    );
    // Both production entry points hand off from the consent gate, including
    // after first-time consent. Standalone galleries have no launch handoff.
    if (widget.liveApp != null &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        context.findAncestorWidgetOfExactType<LegalConsentGate>() != null) {
      _startupMonet = Completer<void>();
    }
    final earlyColors = _startupMonet == null
        ? null
        : LegalConsentGate.takeStartupColors(
            context,
            widget.liveApp!.settings.store,
          );
    _refreshSystemMonet(initial: earlyColors);
    _preferences = widget.preferences ?? GalleryPreferences();
    _ready = _createController().then((controller) {
      if (mounted) _appearance.watch(controller, _preferences.appearance);
      return controller;
    });
  }

  Future<GalleryController> _createController() {
    if (widget.liveApp case final app?) {
      final controller = _owned = GalleryController(GalleryData.live());
      return _prepareLive(app, controller);
    }
    return widget.controller != null
        ? Future.value(widget.controller!)
        : GalleryData.load().then((data) {
            final controller = GalleryController(data);
            if (!mounted) {
              controller.dispose();
            } else {
              _owned = controller;
            }
            return controller;
          });
  }

  Future<GalleryController> _prepareLive(
    AppDependencies app,
    GalleryController controller,
  ) {
    final startup = _startupMonet;
    if (startup != null) unawaited(_readStartupPalette(app, startup));
    // Start both budgets together. The ordinary file-backed launch may have
    // already resolved both inputs while the gate was scheduling this build.
    final colorsReady = startup != null && !startup.isCompleted
        ? startup.future.timeout(galleryStartupColorTimeout, onTimeout: () {})
        : null;
    Future<GalleryController> appearanceReady() {
      if (mounted && startup != null) {
        _monetEnabled = app.monetEnabled;
        app.settings.addListener(_onMonetChanged);
        if (app.monetEnabled && !startup.isCompleted && colorsReady != null) {
          return colorsReady.then((_) => _attachLive(app, controller));
        }
      }
      return SynchronousFuture(_attachLive(app, controller));
    }

    if (!app.settings.appearanceReady) {
      return app.settings.initializeAppearance().then((_) => appearanceReady());
    }
    try {
      return appearanceReady();
    } catch (error, stack) {
      return Future.error(error, stack);
    }
  }

  GalleryController _attachLive(
    AppDependencies app,
    GalleryController controller,
  ) {
    if (!mounted) return controller;
    if (_startupMonet case final startup?) {
      if (!app.monetEnabled) {
        ++_systemColorRequest;
        _finishStartupMonet();
        _systemMonet = null;
      } else if (!startup.isCompleted) {
        ++_systemColorRequest;
        _systemMonet = decodeGalleryMonetColors(_cachedMonet);
      } else {
        unawaited(_cacheSystemMonet(app, _systemMonet));
      }
      _startupMonet = null;
    }
    _liveRead = _GalleryLiveRead(
      app,
      controller,
      widget.now,
      _preferences,
      (brand) => _precacheBrand(context, brand),
    );
    return controller;
  }

  void _onMonetChanged() {
    final enabled = widget.liveApp!.monetEnabled;
    if (_monetEnabled == enabled) return;
    _monetEnabled = enabled;
    if (enabled) {
      _refreshSystemMonet();
    } else {
      ++_systemColorRequest;
      _finishStartupMonet();
    }
  }

  void _finishStartupMonet() {
    final startup = _startupMonet;
    if (startup != null && !startup.isCompleted) startup.complete();
  }

  Future<void> _readStartupPalette(
    AppDependencies app,
    Completer<void> startup,
  ) async {
    try {
      final store = app.settings.store;
      const key = SettingsKeys.galleryMonetPalette;
      final saved = store is FileSettingsStore
          ? store.startupValues(const [key])
          : null;
      final raw = saved == null ? await store.read(key) : saved[key];
      if (mounted && identical(startup, _startupMonet)) _cachedMonet = raw;
    } catch (_) {
      // An unavailable cache never delays or repaints the first visible frame.
    }
  }

  /// Persist the palette for the next cold start. Only a real change is
  /// written, so unrelated settings writes keep their existing count.
  Future<void> _cacheSystemMonet(
    AppDependencies app,
    GalleryMonetColors? monet,
  ) async {
    if (!app.monetEnabled) return;
    var encoded = monet == null ? '' : encodeGalleryMonetColors(monet);
    if (_writingMonet) {
      // Keep only the latest request, even if it restores the previous color.
      _pendingMonet = encoded;
      return;
    }
    while (encoded != (_cachedMonet ?? '')) {
      _writingMonet = true;
      try {
        await app.settings.store.write(
          SettingsKeys.galleryMonetPalette,
          encoded,
        );
        _cachedMonet = encoded;
      } catch (_) {
        // The next refresh can retry the same palette without blocking paint.
      } finally {
        _writingMonet = false;
      }
      final next = _pendingMonet;
      _pendingMonet = null;
      if (next == null || !mounted || !app.monetEnabled) return;
      encoded = next;
    }
  }

  void _refreshSystemMonet({Future<GalleryMonetColors?>? initial}) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final request = ++_systemColorRequest;
    (initial ?? readGallerySystemMonet()).then((monet) {
      if (!mounted || request != _systemColorRequest) return;
      if (_startupMonet != null) {
        _systemMonet = monet;
        _finishStartupMonet();
        return;
      }
      if (monet != _systemMonet) setState(() => _systemMonet = monet);
      if (widget.liveApp case final app?) {
        unawaited(_cacheSystemMonet(app, monet));
      }
    });
  }

  @override
  void dispose() {
    _systemColorLifecycle.dispose();
    widget.liveApp?.settings.removeListener(_onMonetChanged);
    _finishStartupMonet();
    _appearance.dispose();
    _liveRead?.dispose();
    _owned?.dispose();
    if (widget.preferences == null) _preferences.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<GalleryController>(
    future: _ready,
    builder: (context, snapshot) {
      final c = snapshot.data;
      if (c == null) {
        if (widget.liveApp != null && !snapshot.hasError) {
          return StartupPlaceholder(
            background: LegalConsentGate.transitionCanvasOf(context),
          );
        }
        return MaterialApp(
          home: Scaffold(
            body: Center(
              child: snapshot.hasError
                  ? const Text('界面加载失败，请重新打开应用')
                  : const CircularProgressIndicator(),
            ),
          ),
        );
      }
      return _GalleryRailLineCatalogScope(
        catalog: widget.railLineCatalog,
        child: AnimatedBuilder(
          animation: _appearance,
          builder: (context, _) {
            final monet = c.monet ? _systemMonet : null;
            final home = _GalleryLiveScope(
              notifier: _liveRead,
              child: _GalleryNavigator(
                key: ValueKey(c.generation),
                controller: c,
                preferences: _preferences,
                rootBackStack: _rootBackStack,
                loadKnowledge: _loadKnowledge,
                openWebLink: widget.openWebLink,
                openEmail: widget.openEmail,
              ),
            );
            final updates = widget.liveApp?.updates;
            final claimStartupUpdate = widget.claimStartupUpdatePrompt;
            return MaterialApp(
              navigatorObservers: _rootObservers,
              title: 'TrafArch',
              debugShowCheckedModeBanner: false,
              locale: const Locale('zh', 'CN'),
              supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              themeMode: c.themeMode,
              themeAnimationDuration: Duration.zero,
              themeAnimationCurve: GalleryMotion.standard,
              theme: _appearance.theme(context, c, monet),
              builder: (context, child) => GalleryThemeTransition(
                builder: (tokens, child) =>
                    AnnotatedRegion<SystemUiOverlayStyle>(
                      value: gallerySystemBars(
                        tokens.canvas,
                        navigationSurface: c.docked && c.isMainPage
                            ? tokens.dockedNavigationSurface
                            : tokens.canvas,
                      ),
                      child: ColoredBox(
                        color: tokens.canvas,
                        child: GalleryWindow(
                          child: GalleryFeedbackHost(
                            key: ValueKey(c.generation),
                            mainPage: c.isMainPage,
                            docked: c.docked,
                            child: child,
                          ),
                        ),
                      ),
                    ),
                child: _AppearanceScope(
                  notifier: _preferences.appearance,
                  child: child!,
                ),
              ),
              home: updates != null && claimStartupUpdate != null
                  ? UpdatePrompt(
                      service: updates,
                      resolver: widget.liveApp?.updateChannel,
                      controller: widget.liveApp?.appUpdate,
                      readiness: Listenable.merge([
                        c,
                        _liveRead,
                        widget.liveApp,
                      ]),
                      canPresent: () => _liveRead?.canPresentUpdate == true,
                      presenter: _liveRead?.presentUpdate,
                      shouldShow: claimStartupUpdate,
                      referenceUpdates: widget.liveApp?.referenceUpdates,
                      checkReferenceUpdates: widget.checkReferenceUpdates,
                      child: home,
                    )
                  : home,
            );
          },
        ),
      );
    },
  );
}

/// Only root-level changes rebuild MaterialApp. The navigator, individual
/// routes and update prompt listen to their own data and navigation changes.
class _GalleryAppearance extends ChangeNotifier {
  (String, GalleryMonetColors?)? _source;
  late final GalleryAppearancePreferences _surfaces;
  bool get _tinted => _surfaces.material != GalleryMaterial.none;
  final _themes = <(bool, bool, bool), ThemeData>{};
  VoidCallback? _unwatch;

  void watch(GalleryController c, GalleryAppearancePreferences surfaces) {
    _surfaces = surfaces;
    // Only crossing between plain and tinted surfaces changes text roles.
    // Dragging opacity or switching finish must not rebuild the navigator.
    (int, ThemeMode, bool, String, bool, bool, bool) current() => (
      c.generation,
      c.themeMode,
      c.monet,
      c.palette,
      c.docked,
      c.isMainPage,
      _tinted,
    );
    var previous = current();
    void changed() {
      final next = current();
      if (next == previous) return;
      previous = next;
      notifyListeners();
    }

    final changes = Listenable.merge([c, surfaces]);
    changes.addListener(changed);
    _unwatch = () => changes.removeListener(changed);
  }

  @override
  void dispose() {
    _unwatch?.call();
    super.dispose();
  }

  // Construct only the active variant. MediaQuery rebuilds the root when a
  // system setting changes, and returning to a variant reuses its tokens.
  ThemeData theme(
    BuildContext context,
    GalleryController controller,
    GalleryMonetColors? monet,
  ) {
    final dark =
        controller.themeMode == ThemeMode.dark ||
        controller.themeMode == ThemeMode.system &&
            MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    final palette = controller.monet
        ? GalleryThemeSpec.indigo.id
        : controller.palette;
    final source = (palette, monet);
    if (source != _source) {
      _themes.clear();
      _source = source;
    }
    final tinted = _tinted && !highContrast;
    return _themes.putIfAbsent(
      (dark, highContrast, tinted),
      () => GalleryTokens.forPalette(
        palette,
        dark: dark,
        monet: monet,
        highContrast: highContrast,
        tintedSurfaces: tinted,
      ).theme(),
    );
  }
}

class _GalleryView extends StatefulWidget {
  const _GalleryView({
    super.key,
    required this.controller,
    required this.entry,
    required this.preferences,
    required this.navigationRevision,
    required this.anchors,
    required this.loadKnowledge,
    required this.visible,
    this.openWebLink,
    this.openEmail,
  });
  final GalleryController controller;
  final GalleryRouteEntry entry;
  final GalleryPreferences preferences;
  final (int, int) Function() navigationRevision;
  final _GalleryAnchorRegistry anchors;
  final Future<GalleryKnowledgeIndex> Function() loadKnowledge;
  final bool visible;
  final Future<void> Function(Uri)? openWebLink;
  final Future<bool> Function(String)? openEmail;
  @override
  State<_GalleryView> createState() => _GalleryViewState();
}

class _GalleryViewState extends State<_GalleryView>
    with TickerProviderStateMixin {
  GalleryController get c => widget.controller;
  GalleryTokens get t => Theme.of(context).extension<GalleryTokens>()!;
  GalleryRouteEntry get _entry => widget.entry;
  GalleryPage get _viewPage =>
      _buildingMainPage ??
      (_entry.kind == GalleryRouteKind.main ? c.mainPage : _entry.page);
  GalleryPage? _buildingMainPage;
  GalleryNavigationLayout get _navLayout => GalleryNavigationLayout.of(
    context,
    docked: c.docked,
    sideRail: _GalleryRailScope.activeOf(context),
  );

  Widget _mainPage(GalleryPage page) {
    if (page != GalleryPage.cards) _previousWalletCards = null;
    _buildingMainPage = page;
    try {
      return _page(page);
    } finally {
      _buildingMainPage = null;
    }
  }

  void _selectionClick() {
    if (c.hapticEnabled) HapticFeedback.selectionClick();
  }

  bool get _isMain => _entry.kind == GalleryRouteKind.main;
  // These routes consume the top inset in their list or pinned sliver, not
  // outside the viewport. Main tabs and fixed search bars keep their SafeArea.
  bool get _edgeHeader =>
      !_isMain &&
      switch (_viewPage) {
        GalleryPage.settings ||
        GalleryPage.overdraftSettings ||
        GalleryPage.feedback ||
        GalleryPage.acknowledgements ||
        GalleryPage.licenses ||
        GalleryPage.qr ||
        GalleryPage.detail => true,
        _ => false,
      };

  double get _listTop =>
      6 + (_edgeHeader ? MediaQuery.paddingOf(context).top : 0);

  Widget _protectStatusBar(Widget list) {
    final top = MediaQuery.paddingOf(context).top;
    if (top == 0) return list;
    return Stack(
      fit: StackFit.expand,
      children: [
        list,
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: top * 1.35,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    t.canvas.withValues(alpha: .96),
                    t.canvas.withValues(alpha: .84),
                    t.canvas.withValues(alpha: 0),
                  ],
                  stops: const [0, .68, 1],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  GalleryCard get _selectedCard => c.cards.firstWhere(
    (card) => card.id == _entry.cardId,
    orElse: () => c.current,
  );
  GalleryPreferences get _preferences => widget.preferences;
  GalleryPage? _faceReadPage;
  var _faceReadAttempts = Expando<int>();

  void _restorePageFace(GalleryCard card, GalleryPage page) {
    if (page == _faceReadPage) {
      // A re-read may still have a temporary id. Use the same saved source
      // as _prepareFace so this pass cannot clear the image it just loaded.
      unawaited(
        _preferences.restoreFaceImage(
          card,
          attempts: _faceReadAttempts,
          sourceId: card.saved
              ? null
              : _GalleryLiveScope.of(context)?._faceSources[card],
        ),
      );
    }
  }

  PageStorageBucket _bucket = PageStorageBucket();
  final GlobalKey _walletHeaderKey = GlobalKey();
  int _generation = -1;
  final _menuRoot = GlobalKey();
  Size _bodySize = Size.zero;
  bool get _compactHeight => _bodySize.height < 480;
  String? _openingLink;
  String? _linkError;
  bool _pickingFaceImage = false;
  bool _pickingBackground = false;
  String? _backgroundImageError;
  String? _draftFace;
  bool _invalidFaceColor = false;
  int _paletteRevision = 0;
  bool _checkingLiveSave = false;
  bool _confirmingCardDeletion = false;
  String? _faceImageError;
  Widget? _cachedLayout;
  GalleryTokens? _layoutTokens;
  List<GalleryCard>? _previousWalletCards;
  String? _walletArrival;
  final _walletDepartures = <String, _WalletDeparture>{};
  GallerySpendingSelection _spendingSelection =
      const GallerySpendingSelection.all();
  bool _followCurrentSpendingPeriod = false;
  final _archiveSpending = GalleryArchiveSpendingCache();
  Future<GalleryKnowledgeIndex>? _liveKnowledgeBrowse;
  KnowledgeBase? _browsedKnowledge;
  (String, String, String)? _replacementCityKey;
  Future<GalleryKnowledgeCityView?>? _replacementCity;

  /// 城市详情页滚动：线路卡按需构建，从搜索定位到指定线路时靠它逐屏
  /// 滚动到目标卡片（滚动位置仍由 PageStorageKey 保存恢复）。
  final ScrollController _knowledgeScroll = ScrollController();
  int _knowledgeRevealToken = -1;
  GlobalKey? _knowledgeRevealKey;
  GlobalKey? _knowledgeStationRevealKey;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_followCurrentSpendingPeriod) return;
    final today = _GalleryLiveScope.of(context)?._today;
    if (today != null && !_spendingSelection.contains(today)) {
      _spendingSelection = GallerySpendingSelection.forPeriod(
        _spendingSelection.period,
        today,
      );
    }
  }

  @override
  void dispose() {
    _clearWalletDepartures();
    _knowledgeScroll.dispose();
    super.dispose();
  }

  void _finishWalletDeparture(_WalletDeparture departure) {
    final id = departure.card.id;
    if (!mounted || !identical(_walletDepartures[id], departure)) return;
    setState(() => _walletDepartures.remove(id));
    departure.dispose();
  }

  void _updateDetail(VoidCallback update) => setState(update);

  Future<void> _pickFaceImage() async {
    if (_pickingFaceImage) return;
    final card = _activeFaceTarget;
    if (card == null) return;
    final generation = c.generation;
    // The editor, palette and picker share a route. Keep the user's
    // latest choice even if copying or decoding a previous image finishes late.
    final edit = c.faceEditRevision;

    bool active() =>
        mounted &&
        c.faceEditRevision == edit &&
        c.generation == generation &&
        _activeFaceTarget?.id == card.id;
    setState(() {
      _pickingFaceImage = true;
      _faceImageError = null;
    });
    try {
      final photo = await _pickLocalPhoto(active, longestEdge: 1200);
      if (photo == null || !active()) return;
      _draftFace = null;
      _invalidFaceColor = false;
      _paletteRevision++;
      // The image stays in the crop session until the outer sheet commits it.
      c.beginFaceCrop(card.id, photo.bytes, photo.size);
    } catch (error) {
      if (active()) {
        setState(
          () => _faceImageError = imagePickerFailureMessage(
            error,
            maxMiB: _photoLimitMiB,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _pickingFaceImage = false);
    }
  }

  Future<List<LicenseEntry>>? _licenses;

  bool _importingRecords = false;

  bool _ownsPageAction((int, int) revision) =>
      mounted &&
      c.navigationStack.last.id == _entry.id &&
      widget.navigationRevision() == revision;

  Future<void> _copyText(String value, String label) async {
    final revision = widget.navigationRevision();
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      if (_ownsPageAction(revision)) {
        _toast('$label复制失败，请重试。', type: GalleryFeedbackType.error);
      }
      return;
    }
    if (_ownsPageAction(revision)) {
      _toast('$label已复制到剪贴板', title: '操作成功');
    }
  }

  /// 样例模式只预览文件名和卡片数量。
  Future<void> _importCardRecords() async {
    if (_importingRecords) return;
    final revision = widget.navigationRevision();
    setState(() => _importingRecords = true);
    try {
      final document = await const MethodChannelArchiveDocumentStore()
          .openJson();
      if (document == null || !_ownsPageAction(revision)) return;
      String summary;
      try {
        final decoded = jsonDecode(document.content);
        final cards = decoded is Map ? decoded['cards'] : null;
        summary = cards is List ? '识别到 ${cards.length} 张卡片记录' : '未识别到卡片记录字段';
      } catch (_) {
        summary = '文件不是有效的 JSON';
      }
      c.update(() {
        c.exportTitle = '导入预览';
        c.exportText = '${document.name}\n$summary';
      }, '预览导入文件');
      c.showOverlay(GalleryOverlay.importPreview);
    } catch (error) {
      if (!_ownsPageAction(revision)) return;
      final message = switch (error) {
        MissingPluginException() => '当前平台不支持文件选择，请在 Android 上导入',
        PlatformException() => error.message ?? '无法读取所选文件，请重试',
        _ => '无法读取所选文件，请重试',
      };
      _toast(message, type: GalleryFeedbackType.error);
    } finally {
      if (mounted) setState(() => _importingRecords = false);
    }
  }

  Future<void> _openContact(String value, {bool email = false}) async {
    if (_openingLink != null) return;
    final revision = widget.navigationRevision();
    setState(() {
      _openingLink = value;
      _linkError = null;
    });
    try {
      if (email) {
        final opened = await widget.openEmail?.call(value) ?? false;
        if (!opened) throw StateError('email unavailable');
      } else if (value == AppSupport.qqJoin) {
        // 优先唤起 QQ 加群卡片，失败再打开邀请页。
        if (!await _openQqGroup(revision)) {
          throw const FeedbackBrowserException('无法打开 QQ 或加群页，请安装 QQ 后重试。');
        }
      } else {
        final open = widget.openWebLink;
        if (open == null) throw StateError('browser unavailable');
        await open(Uri.parse(value));
      }
    } on FeedbackBrowserException catch (error) {
      if (_ownsPageAction(revision)) {
        if (error.copiedToClipboard) {
          // 无可用浏览器时以气泡提示链接已复制。
          _toast(error.message, type: GalleryFeedbackType.info);
        } else {
          _showContactError(error.message);
        }
      }
    } catch (_) {
      if (_ownsPageAction(revision)) {
        _showContactError(
          email ? '无法打开邮件应用，请安装或启用邮件应用。' : '无法打开页面，请安装或启用浏览器后重试。',
        );
      }
    } finally {
      if (mounted) setState(() => _openingLink = null);
    }
  }

  void _showContactError(String message) {
    // Contact pages have an inline error panel. Sheets own a separate route
    // and cannot display an error written to the page behind them.
    if (_entry.overlay != null) {
      _toast(message, type: GalleryFeedbackType.error);
    } else {
      setState(() => _linkError = message);
    }
  }

  Future<bool> _openQqGroup((int, int) revision) async {
    final qqUrl = Uri(
      scheme: 'mqqapi',
      host: 'card',
      path: '/show_pslcard',
      queryParameters: {
        'src_type': 'internal',
        'version': '1',
        'uin': AppSupport.qqGroup,
        'card_type': 'group',
        'source': 'qrcode',
      },
    );
    for (final url in [qqUrl, Uri.parse(AppSupport.qqJoin)]) {
      if (!_ownsPageAction(revision)) return false;
      try {
        if (await launchUrl(url, mode: LaunchMode.externalApplication)) {
          return true;
        }
      } catch (_) {
        // 未安装 QQ 或无法唤起时继续尝试邀请页。
      }
    }
    return false;
  }

  void _reloadLicenses() => setState(() {
    _licenses = null;
    c.licenseParagraphs.clear();
  });

  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  Widget _fade(Object identity, Widget child) => _GalleryFade(
    identity: identity,
    reduceMotion: _reduceMotion,
    child: child,
  );

  Widget _collapse(bool open, WidgetBuilder builder) => _GalleryCollapse(
    open: open,
    builder: builder,
    reduceMotion: _reduceMotion,
  );

  Widget _expandArrow(bool open) => AnimatedRotation(
    turns: open ? .5 : 0,
    duration: GalleryMotion.duration(context, GalleryMotion.arrow),
    curve: GalleryMotion.standard,
    child: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = t;
    final page = widget.visible ? _viewPage : null;
    if (page != _faceReadPage) {
      _faceReadPage = page;
      _faceReadAttempts = Expando<int>();
    }
    // A covered route can be painted again during predictive back before the
    // controller marks it visible. Keep its cached layout on the current theme.
    if (!widget.visible &&
        identical(_layoutTokens, tokens) &&
        _cachedLayout != null) {
      return _GalleryScrollEndHaptic(
        enabled: c.hapticEnabled,
        child: _cachedLayout!,
      );
    }
    _layoutTokens = tokens;
    _cachedLayout = _buildLayout(context);
    return _GalleryScrollEndHaptic(
      enabled: c.hapticEnabled,
      child: _cachedLayout!,
    );
  }

  Widget _buildLayout(BuildContext context) {
    if (_generation != c.generation) {
      _generation = c.generation;
      _bucket = PageStorageBucket();
      _previousWalletCards = null;
      _walletArrival = null;
      _clearWalletDepartures();
    }
    widget.anchors.scheduleMeasure();
    if (widget.visible &&
        (_entry.overlay == GalleryOverlay.face ||
            _viewPage == GalleryPage.detail)) {
      final card = _selectedCard;
      if (card.id == _entry.cardId) {
        _restorePageFace(card, _viewPage);
      }
    }
    if (_entry.overlay != null) {
      // Only the bottom sheet paints over a system bar. Leave the other
      // samples to the animated barrier (or the page for transparent menus).
      final sheet = _GalleryModalLayout.resolve(
        context,
        _entry.overlay!,
      ).isSheet;
      final content = Stack(
        key: _menuRoot,
        fit: StackFit.expand,
        children: _overlay(),
      );
      return Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          bottom: false,
          child: sheet
              ? AnnotatedRegion<SystemUiOverlayStyle>(
                  value: gallerySystemBars(t.raised),
                  child: content,
                )
              : content,
        ),
      );
    }
    // Subscribe at the cached page boundary, so route-status changes do not
    // rebuild the covered main content through its LayoutBuilder.
    final navigationRoute = _isMain ? ModalRoute.of<void>(context) : null;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: gallerySystemBars(
        t.canvas,
        navigationSurface:
            c.docked && _isMain && !_GalleryRailScope.activeOf(context)
            ? t.dockedNavigationSurface
            : t.canvas,
      ),
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
        },
        child: Actions(
          actions: {
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) {
                c.back();
                return null;
              },
            ),
          },
          child: _GalleryPageScaffold(
            body: SafeArea(
              top: !_edgeHeader,
              left: !_isMain,
              right: !_isMain,
              bottom: false,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  _bodySize = constraints.biggest;
                  if (c.live case final _GalleryLiveRead live when _isMain) {
                    live._walletPreparation.layoutChanged(_bodySize.height);
                  }
                  return NotificationListener<ScrollNotification>(
                    onNotification: (event) {
                      final live = c.live;
                      if (_viewPage == GalleryPage.home &&
                          live is _GalleryLiveRead) {
                        if (event is ScrollStartNotification) {
                          live._walletPreload.homeScroll(true);
                        } else if (event is ScrollEndNotification) {
                          live._walletPreload.homeScroll(false);
                        }
                      }
                      widget.anchors.scheduleMeasure();
                      return false;
                    },
                    child: Stack(
                      key: _menuRoot,
                      fit: StackFit.expand,
                      children: [
                        if (_entry.overlay != null)
                          ..._overlay()
                        else ...[
                          SafeArea(
                            top: false,
                            bottom: false,
                            child: GalleryReadingSurface(
                              child: PageStorage(
                                bucket: _bucket,
                                child: _isMain
                                    ? Column(
                                        children: [
                                          ConstrainedBox(
                                            constraints: BoxConstraints(
                                              maxHeight: math.max(
                                                0.0,
                                                _bodySize.height -
                                                    _navLayout.occupiedHeight -
                                                    72,
                                              ),
                                            ),
                                            child: SingleChildScrollView(
                                              key: const PageStorageKey(
                                                'gallery-main-header-scroll',
                                              ),
                                              primary: false,
                                              child: _mainHeader(),
                                            ),
                                          ),
                                          Expanded(
                                            child: _GalleryMainTransition(
                                              page: _viewPage,
                                              reduceMotion: _reduceMotion,
                                              builder: _mainPage,
                                            ),
                                          ),
                                        ],
                                      )
                                    : KeyedSubtree(
                                        key: ValueKey(_viewPage),
                                        child: _page(_viewPage),
                                      ),
                              ),
                            ),
                          ),
                          if (c.live case final _GalleryLiveRead live
                              when _isMain) ...[
                            _prepareCardLayout(live._walletPreparation),
                            _prepareCardLayout(live._homePreparation),
                          ],
                          if (_isMain && !_GalleryRailScope.activeOf(context))
                            _GalleryNavSink(
                              route: navigationRoute,
                              distance:
                                  _navLayout.occupiedHeight +
                                  GalleryMotion.distance,
                              animate: !c.docked,
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                child: RepaintBoundary(
                                  key: const ValueKey('gallery-navigation'),
                                  child: _navigation(),
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _menuAnchor(String id, Widget child) =>
      _GalleryMenuAnchor(registry: widget.anchors, id: id, child: child);

  Rect? _measureMenuBounds(String id) {
    final root = _menuRoot.currentContext?.findRenderObject();
    final rect = widget.anchors.boundsOf(id);
    if (rect != null && root is RenderBox && root.attached) {
      return root.globalToLocal(rect.topLeft) & rect.size;
    }
    return null;
  }

  Rect _menuBounds(String id) =>
      _measureMenuBounds(id) ?? const Rect.fromLTWH(16, 64, 36, 36);

  void _openDropdown(GalleryOverlay type, String anchor, {GalleryCard? card}) {
    final rect = _measureMenuBounds(anchor);
    c.showOverlay(type, card: card, anchor: rect, anchorId: anchor);
  }

  Widget _page(GalleryPage page) {
    final live = _GalleryLiveScope.of(context);
    return switch (page) {
      GalleryPage.home => _home(),
      GalleryPage.trips => _trips(),
      GalleryPage.expert => _expert(),
      GalleryPage.cards => _cards(),
      GalleryPage.footprints => _footprints(),
      GalleryPage.detail => _detail(),
      GalleryPage.settings => _settings(),
      GalleryPage.overdraftSettings => _overdraftSettings(),
      GalleryPage.knowledge => _knowledge(),
      GalleryPage.knowledgeSearch => _GalleryKnowledgeSearch(
        load: widget.loadKnowledge,
        onBack: c.back,
        onResult: c.openKnowledgeResult,
        packages: live == null
            ? null
            : live.app.knowledgeBase?.packagePaths ?? const {},
      ),
      GalleryPage.knowledgeCity => _knowledgeCityPage(live?.app),
      GalleryPage.qr => _qr(),
      GalleryPage.feedback => _feedback(),
      GalleryPage.acknowledgements => _acknowledgements(),
      GalleryPage.licenses => _protectStatusBar(_licensePage()),
      GalleryPage.annual ||
      GalleryPage.annualRanks ||
      GalleryPage.annualList => _annualPage(),
    };
  }

  Widget _list(
    List<Widget> children, {
    String? id,
    String? positionId,
    Widget? leadingSliver,
  }) {
    final key = PageStorageKey(
      'gallery-${c.generation}-${id ?? '${_viewPage.name}-${_entry.qrView}'}',
    );
    final padding = EdgeInsets.fromLTRB(
      16,
      _listTop,
      16,
      _isMain
          ? _navLayout.listBottom
          : 30 + MediaQuery.paddingOf(context).bottom,
    );
    if (positionId != null) {
      return _GalleryTabbedList(
        key: ValueKey('tabbed-${key.value}'),
        listKey: key,
        positionId: positionId,
        padding: padding,
        leadingSliver: leadingSliver,
        children: children,
      );
    }
    final list = ListView(key: key, padding: padding, children: children);
    return _edgeHeader ? _protectStatusBar(list) : list;
  }

  void _toast(
    String text, {
    GalleryFeedbackType type = GalleryFeedbackType.success,
    String? title,
  }) => GalleryFeedbackHost.show(context, text, type: type, title: title);
}
