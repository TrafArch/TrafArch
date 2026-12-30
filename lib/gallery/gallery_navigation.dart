part of 'gallery_app.dart';

/// Route-independent anchors, measured after layout and after scroll/metrics.
/// Positions are global logical coordinates until the popup converts them to
/// its own SafeArea; captured rectangles are only for fixture-only menus.
class _GalleryAnchorRegistry extends ChangeNotifier {
  final Map<String, BuildContext> _contexts = {};
  final Map<String, Rect?> _measured = {};
  final tripSources = <String, _GalleryTripSourceState>{};
  final tripFlights = <String, _GalleryTripSurfaceState>{};
  bool _scheduled = false;
  bool _disposed = false;
  String? _activeId;

  void track(String? id) {
    if (_activeId == id) return;
    _activeId = id;
    _contexts.removeWhere((_, context) => !context.mounted);
    _measured.clear();
    scheduleMeasure();
  }

  void register(String id, BuildContext context) {
    _contexts[id] = context;
    scheduleMeasure();
  }

  void unregister(String id, BuildContext context) {
    if (!identical(_contexts[id], context)) return;
    _contexts.remove(id);
    scheduleMeasure();
  }

  Rect? boundsOf(String id) {
    final context = _contexts[id];
    if (context == null || !context.mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
      final visible = viewport.localToGlobal(Offset.zero) & viewport.size;
      if (!visible.overlaps(rect)) return null;
    }
    return rect;
  }

  void scheduleMeasure() {
    if (_scheduled || _disposed || _activeId == null) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_disposed || _activeId == null) return;
      var changed = false;
      for (final id in [_activeId!]) {
        final rect = boundsOf(id);
        if (_measured[id] != rect) {
          _measured[id] = rect;
          changed = true;
        }
        if (_contexts[id]?.mounted == false) _contexts.remove(id);
      }
      if (changed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _contexts.clear();
    _measured.clear();
    tripSources.clear();
    tripFlights.clear();
    super.dispose();
  }
}

/// Retire contexts on deactivation, before an outgoing route is disposed.
class _GalleryMenuAnchor extends StatefulWidget {
  const _GalleryMenuAnchor({
    required this.registry,
    required this.id,
    required this.child,
  });
  final _GalleryAnchorRegistry registry;
  final String id;
  final Widget child;

  @override
  State<_GalleryMenuAnchor> createState() => _GalleryMenuAnchorState();
}

class _GalleryMenuAnchorState extends State<_GalleryMenuAnchor> {
  @override
  void deactivate() {
    widget.registry.unregister(widget.id, context);
    super.deactivate();
  }

  @override
  void didUpdateWidget(_GalleryMenuAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.registry != widget.registry) {
      oldWidget.registry.unregister(oldWidget.id, context);
    }
  }

  @override
  Widget build(BuildContext context) {
    widget.registry.register(widget.id, context);
    return widget.child;
  }
}

typedef _GalleryMotion = GalleryMotion;

/// A snapshot detects even a push followed by a pop back to the same route
/// during a gesture. Only the navigator that owned its start may consume it.
class _GalleryBackStack extends NavigatorObserver {
  Route<dynamic>? top;
  int revision = 0;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    top = topRoute;
    revision++;
  }
}

class _GalleryBackGesture {
  const _GalleryBackGesture({
    required this.target,
    required this.rootRevision,
    this.innerRevision,
    this.entryId,
    this.crop,
    this.editing = false,
    this.preview,
    this.rootPreview,
  });

  final Route<dynamic> target;
  final int rootRevision;
  final int? innerRevision;
  final String? entryId;
  final GalleryFaceCropSession? crop;
  final bool editing;
  final _GalleryPredictiveRoute? preview;
  final ModalRoute<dynamic>? rootPreview;
}

class _GalleryNavigator extends StatefulWidget {
  const _GalleryNavigator({
    super.key,
    required this.controller,
    required this.preferences,
    required this.rootBackStack,
    required this.loadKnowledge,
    this.openWebLink,
    this.openEmail,
  });
  final GalleryController controller;
  final GalleryPreferences preferences;
  final _GalleryBackStack rootBackStack;
  final Future<GalleryKnowledgeIndex> Function() loadKnowledge;
  final Future<void> Function(Uri)? openWebLink;
  final Future<bool> Function(String)? openEmail;

  @override
  State<_GalleryNavigator> createState() => _GalleryNavigatorState();
}

class _GalleryNavigatorState extends State<_GalleryNavigator>
    with WidgetsBindingObserver {
  final _navigator = GlobalKey<NavigatorState>();
  final _innerBackStack = _GalleryBackStack();
  final _cardFlightEntries = <String, _WalletOrigin>{};
  final _annualFlightEntries = <String, _AnnualOrigin>{};
  late final _innerObservers = <NavigatorObserver>[_innerBackStack];
  final _anchors = _GalleryAnchorRegistry();
  final Map<String, ModalRoute<void>> _routes = {};
  ModalRoute<dynamic>? _hostRoute;
  _GalleryBackGesture? _gesture;
  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);
  bool get _predictiveMotion =>
      widget.preferences.enabled &&
      !widget.preferences.loading &&
      !_reduceMotion;

  void _openWalletCard(
    GalleryCard card,
    BuildContext source,
    Widget Function(GalleryCard) preview,
  ) {
    final controller = widget.controller;
    final bounds = !_reduceMotion && controller.page == GalleryPage.cards
        ? _WalletOrigin.measure(source)
        : null;
    controller.openCard(card);
    final entry = controller.navigationStack.last;
    if (bounds != null &&
        entry.page == GalleryPage.detail &&
        entry.cardId == card.id) {
      _cardFlightEntries[entry.id] = _WalletOrigin(
        bounds,
        source,
        card,
        preview,
      );
    }
  }

  void _openAnnual(BuildContext source, Widget preview) {
    _openAnnualFrom(
      source,
      'annual-entry',
      preview,
      () => widget.controller.navigate(GalleryPage.annual),
      GalleryPage.annual,
    );
  }

  void _openAnnualFrom(
    BuildContext source,
    String originId,
    Widget preview,
    VoidCallback navigate,
    GalleryPage destination,
  ) {
    final controller = widget.controller;
    final bounds = !_reduceMotion ? _AnnualOrigin.measure(source) : null;
    final before = controller.navigationStack.last.id;
    navigate();
    final entry = controller.navigationStack.last;
    if (bounds != null && entry.page == destination && entry.id != before) {
      _annualFlightEntries[entry.id] = _AnnualOrigin(
        originId,
        bounds,
        source,
        preview,
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hostRoute = ModalRoute.of(context);
    final live = widget.controller.live;
    if (live is _GalleryLiveRead) {
      live._host = context;
      live._hostVisible = _hostRoute?.isCurrent == true;
      live._scheduleListening();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_navigationChanged);
    widget.preferences.addListener(_navigationChanged);
    _anchors.addListener(_anchorChanged);
    _anchors.track(widget.controller.navigationStack.last.anchorId);
  }

  void _anchorChanged() {
    final entry = widget.controller.navigationStack.last;
    // A ticket may leave the list while its frozen detail is still open.
    if (entry.overlay == GalleryOverlay.trip) return;
    final id = entry.anchorId;
    if (id != null && _anchors.boundsOf(id) == null) widget.controller.back();
  }

  @override
  void didChangeMetrics() => _anchors.scheduleMeasure();

  void _navigationChanged() {
    _anchors.track(widget.controller.navigationStack.last.anchorId);
    final gesture = _gesture;
    if (gesture != null &&
        (!_isGestureCurrent(gesture) ||
            (gesture.preview != null || gesture.rootPreview != null) &&
                !_predictiveMotion)) {
      handleCancelBackGesture();
    }
  }

  bool _isGestureCurrent(_GalleryBackGesture gesture) {
    if (gesture.rootRevision != widget.rootBackStack.revision ||
        !gesture.target.isCurrent) {
      return false;
    }
    if (gesture.innerRevision == null) return true;
    final controller = widget.controller;
    return _hostRoute?.isCurrent == true &&
        gesture.innerRevision == _innerBackStack.revision &&
        gesture.entryId == controller.navigationStack.last.id &&
        identical(gesture.crop, controller.faceCrop) &&
        gesture.editing == (controller.faceCrop?.editing == true);
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent event) {
    if (!mounted ||
        event.isButtonEvent ||
        Theme.of(context).platform != TargetPlatform.android) {
      return false;
    }
    handleCancelBackGesture();
    final root = widget.rootBackStack;
    if (_hostRoute?.isCurrent != true) {
      // Root popups sit above Gallery. Pin the gesture to that popup so a
      // disappearing dialog cannot retarget the inner page. Drive the popup
      // route itself when predictive motion is on, matching inner overlays.
      final route = root.top;
      if (route is! PopupRoute<dynamic> || !route.isCurrent) return false;
      final previewRoot =
          _predictiveMotion &&
          route is GalleryDialogRoute &&
          route.popGestureEnabled &&
          !route.popGestureInProgress;
      _gesture = _GalleryBackGesture(
        target: route,
        rootRevision: root.revision,
        rootPreview: previewRoot ? route : null,
      );
      if (previewRoot) {
        route.handleStartBackGesture(
          progress: 1 - event.progress.clamp(0.0, 1.0),
        );
      }
      return true;
    }

    final route = _innerBackStack.top;
    if (route == null ||
        !route.isCurrent ||
        route.popDisposition == RoutePopDisposition.bubble) {
      return false;
    }
    final controller = widget.controller;
    final entry = controller.navigationStack.last;
    final crop = controller.faceCrop;
    final preview =
        _predictiveMotion &&
            identical(route, _routes[entry.id]) &&
            route is _GalleryPredictiveRoute &&
            route.popGestureEnabled &&
            !route.popGestureInProgress
        ? route
        : null;
    _gesture = _GalleryBackGesture(
      target: route,
      rootRevision: root.revision,
      innerRevision: _innerBackStack.revision,
      entryId: entry.id,
      crop: crop,
      editing: crop?.editing == true,
      preview: preview,
    );
    preview?.handleStartBackGesture(progress: 1 - event.progress.clamp(0, 1));
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) {
    final gesture = _gesture;
    if (gesture == null) return;
    if (!_isGestureCurrent(gesture)) {
      handleCancelBackGesture();
      return;
    }
    final progress = 1 - event.progress.clamp(0.0, 1.0);
    gesture.preview?.handleUpdateBackGestureProgress(progress: progress);
    gesture.rootPreview?.handleUpdateBackGestureProgress(progress: progress);
  }

  @override
  void handleCancelBackGesture() {
    final gesture = _gesture;
    _gesture = null;
    gesture?.preview?.handleCancelBackGesture();
    gesture?.rootPreview?.handleCancelBackGesture();
  }

  @override
  void handleCommitBackGesture() {
    final gesture = _gesture;
    _gesture = null;
    if (gesture == null) return;
    final preview = gesture.preview;
    final rootPreview = gesture.rootPreview;
    if (!_isGestureCurrent(gesture)) {
      preview?.handleCancelBackGesture();
      rootPreview?.handleCancelBackGesture();
      return;
    }
    if (preview != null) {
      // Do not use the animation's direct pop if policy changed mid-gesture.
      if (!_predictiveMotion ||
          preview.popDisposition != RoutePopDisposition.pop ||
          preview.willHandlePopInternally) {
        preview.handleCancelBackGesture();
        return;
      }
      preview.handleCommitBackGesture();
    } else if (rootPreview != null) {
      if (!_predictiveMotion ||
          rootPreview.popDisposition != RoutePopDisposition.pop ||
          rootPreview.willHandlePopInternally) {
        rootPreview.handleCancelBackGesture();
        return;
      }
      rootPreview.handleCommitBackGesture();
    } else if (gesture.innerRevision != null) {
      _popGalleryTop();
    } else {
      unawaited(gesture.target.navigator?.maybePop());
    }
  }

  /// Ordinary back arrives here through the host's NavigatorPopHandler, only
  /// after Flutter has given the root navigator's top route first refusal.
  void _popGalleryTop() {
    final route = _innerBackStack.top;
    if (_hostRoute?.isCurrent != true || route == null || !route.isCurrent) {
      return;
    }
    final controller = widget.controller;
    final entry = controller.navigationStack.last;
    if (identical(route, _routes[entry.id]) &&
        entry.overlay == GalleryOverlay.face &&
        controller.faceCrop?.editing == true &&
        route.popDisposition == RoutePopDisposition.pop &&
        !route.willHandlePopInternally) {
      controller.exitFaceCrop();
      return;
    }
    if (identical(route, _routes[entry.id]) &&
        entry.overlay == GalleryOverlay.annualLetter &&
        (controller.annualLetterCardMode ||
            controller.annualLetterNicknameEditing) &&
        route.popDisposition == RoutePopDisposition.pop &&
        !route.willHandlePopInternally) {
      controller.back();
      return;
    }
    unawaited(route.navigator?.maybePop());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_navigationChanged);
    widget.preferences.removeListener(_navigationChanged);
    _gesture = null;
    _anchors.dispose();
    _cardFlightEntries.clear();
    _annualFlightEntries.clear();
    super.dispose();
  }

  /// Opaque routes hide everything below them, so a covered page (or a page
  /// that is already leaving after its route was popped) keeps its last build
  /// instead of rebuilding an off-screen tree on every notification.
  bool _isVisible(GalleryRouteEntry entry) {
    final stack = widget.controller.navigationStack;
    final index = stack.indexWhere((e) => e.id == entry.id);
    if (index < 0) return false;
    final lastOpaque = stack.lastIndexWhere(
      (e) => e.kind != GalleryRouteKind.overlay,
    );
    return index >= lastOpaque;
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([widget.controller, widget.preferences]),
    builder: (context, _) {
      final gesture = _gesture;
      if (_reduceMotion && gesture?.preview != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(_gesture, gesture)) {
            handleCancelBackGesture();
          }
        });
      }
      return NavigatorPopHandler<void>(
        onPopWithResult: (_) => _popGalleryTop(),
        child: _GalleryAdaptiveNavigation(
          controller: widget.controller,
          preferences: widget.preferences,
          child: Navigator(
            key: _navigator,
            observers: _innerObservers,
            onDidRemovePage: (page) => widget.controller.didPopRoute(
              (page as _GalleryRoutePage).entry.id,
            ),
            pages: [
              for (final entry in widget.controller.navigationStack)
                _GalleryRoutePage(
                  entry: entry,
                  controller: widget.controller,
                  cardOrigin: _cardFlightEntries[entry.id],
                  annualOrigin: _annualFlightEntries[entry.id],
                  reduceMotion: _reduceMotion,
                  onCreated: (route) => _routes[entry.id] = route,
                  onDisposed: () {
                    _routes.remove(entry.id);
                    _cardFlightEntries.remove(entry.id);
                    _annualFlightEntries.remove(entry.id);
                  },
                  child: AnimatedBuilder(
                    animation: Listenable.merge([
                      widget.controller,
                      widget.preferences,
                      if (entry.overlay != null) _anchors,
                    ]),
                    builder: (context, _) => _GalleryView(
                      key: ValueKey('route-${entry.id}'),
                      entry: entry,
                      controller: widget.controller,
                      preferences: widget.preferences,
                      navigationRevision: () => (
                        widget.rootBackStack.revision,
                        _innerBackStack.revision,
                      ),
                      loadKnowledge: widget.loadKnowledge,
                      anchors: _anchors,
                      visible: _isVisible(entry),
                      openWebLink: widget.openWebLink,
                      openEmail: widget.openEmail,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _GalleryRoutePage extends Page<void> {
  _GalleryRoutePage({
    required this.entry,
    required this.controller,
    required this.child,
    required this.reduceMotion,
    required this.onCreated,
    required this.onDisposed,
    this.cardOrigin,
    this.annualOrigin,
  }) : super(
         key: ValueKey(entry.id),
         name: entry.overlay?.name ?? entry.page.name,
       );

  final GalleryRouteEntry entry;
  final GalleryController controller;
  final Widget child;
  final bool reduceMotion;
  final _WalletOrigin? cardOrigin;
  final _AnnualOrigin? annualOrigin;
  final ValueChanged<ModalRoute<void>> onCreated;
  final VoidCallback onDisposed;

  @override
  Route<void> createRoute(BuildContext context) {
    final ModalRoute<void> route = entry.overlay == null
        ? _GalleryPageRoute(this)
        : _GalleryPopupRoute(this);
    onCreated(route);
    return route;
  }
}

/// Keep the route controller at the gesture's actual progress when committing.
/// TransitionRoute's default commit restarts its reverse animation at 1.0.
mixin _GalleryPredictiveRoute on ModalRoute<void> {
  bool _tracking = false;
  AnimationStatusListener? _settleListener;
  final Map<Animation<double>, CurvedAnimation> _curves = {};
  _GalleryRoutePage get configuration => settings as _GalleryRoutePage;
  Curve get _reverseMotionCurve => GalleryMotion.accelerate.flipped;

  double motionProgress(Animation<double> parent) {
    final eased = _curves.putIfAbsent(
      parent,
      () => CurvedAnimation(
        parent: parent,
        curve: _GalleryMotion.curve,
        reverseCurve: _reverseMotionCurve,
      ),
    );
    return popGestureInProgress ? parent.value : eased.value;
  }

  @override
  void handleStartBackGesture({double progress = 1}) {
    _tracking = true;
    super.handleStartBackGesture(progress: progress);
  }

  void _settleGesture() {
    if (!_tracking) return;
    void stop() {
      if (!_tracking) return;
      _tracking = false;
      if (_settleListener != null) {
        controller?.removeStatusListener(_settleListener!);
      }
      _settleListener = null;
      navigator?.didStopUserGesture();
    }

    if (controller?.isAnimating ?? false) {
      _settleListener = (status) {
        if (status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) {
          stop();
        }
      };
      controller!.addStatusListener(_settleListener!);
    } else {
      stop();
    }
  }

  @override
  void handleCommitBackGesture() {
    if (!_tracking) return;
    if (isCurrent) {
      final progress = controller!.value;
      navigator?.pop();
      if (progress > 0) {
        controller?.animateBack(
          0,
          duration: reverseTransitionDuration * progress,
          curve: _GalleryMotion.curve,
        );
      }
    }
    _settleGesture();
  }

  @override
  void handleCancelBackGesture() {
    if (!_tracking) return;
    // A newly pushed route can cover this one while its preview is partway
    // through. Restore an active route, but do not revive a popped one.
    if (isActive) {
      controller?.animateTo(
        1,
        duration: transitionDuration * (1 - controller!.value),
        curve: _GalleryMotion.curve,
      );
    }
    _settleGesture();
  }

  Widget interactive(Widget child) => AnimatedBuilder(
    animation: animation!,
    builder: (context, _) => IgnorePointer(
      ignoring: !isCurrent || animation!.status == AnimationStatus.reverse,
      child: ExcludeFocus(
        excluding: !isCurrent || animation!.status == AnimationStatus.reverse,
        child: ExcludeSemantics(excluding: !isCurrent, child: child),
      ),
    ),
  );

  @override
  void dispose() {
    if (_settleListener != null) {
      controller?.removeStatusListener(_settleListener!);
    }
    if (_tracking) navigator?.didStopUserGesture();
    for (final curve in _curves.values) {
      curve.dispose();
    }
    configuration.onDisposed();
    super.dispose();
  }
}

class _GalleryPageRoute extends PageRoute<void> with _GalleryPredictiveRoute {
  _GalleryPageRoute(_GalleryRoutePage page) : super(settings: page);
  bool _coveredByFlight = false;

  @override
  void didChangeNext(Route<dynamic>? nextRoute) {
    _coveredByFlight =
        nextRoute is _GalleryPageRoute &&
        (nextRoute.configuration.cardOrigin != null ||
            nextRoute.configuration.annualOrigin != null);
    super.didChangeNext(nextRoute);
  }

  @override
  bool get maintainState => true;
  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  Duration get transitionDuration =>
      configuration.reduceMotion ? Duration.zero : _GalleryMotion.page;
  @override
  Duration get reverseTransitionDuration =>
      configuration.reduceMotion ? Duration.zero : _GalleryMotion.back;
  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => configuration.child;
  @override
  bool canTransitionTo(TransitionRoute<dynamic> nextRoute) =>
      nextRoute is _GalleryPageRoute;
  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (configuration.reduceMotion) return interactive(child);
    final primary = motionProgress(animation);
    final secondary = motionProgress(secondaryAnimation);
    if (configuration.cardOrigin case final origin?) {
      return _WalletPageExpansion(
        origin: origin,
        progress: primary,
        returning:
            animation.status == AnimationStatus.reverse || popGestureInProgress,
        cardId: configuration.entry.cardId,
        child: interactive(child),
      );
    }
    if (configuration.annualOrigin case final origin?) {
      return _AnnualPageExpansion(
        origin: origin,
        progress: primary,
        returning:
            animation.status == AnimationStatus.reverse || popGestureInProgress,
        child: interactive(child),
      );
    }
    return FractionalTranslation(
      translation: Offset(
        (isFirst ? 0 : 1 - primary) - (_coveredByFlight ? 0 : .06 * secondary),
        0,
      ),
      child: RepaintBoundary(child: interactive(child)),
    );
  }
}

class _GalleryPopupRoute extends PopupRoute<void>
    with _GalleryPredictiveRoute
    implements GalleryPopupMotionRoute {
  _GalleryPopupRoute(_GalleryRoutePage page) : super(settings: page);
  final _dragVisibility = ValueNotifier(1.0);
  VoidCallback? _releaseTripSource;
  bool _menuEntered = false;
  bool get _menu => [
    GalleryOverlay.cardMenu,
    GalleryOverlay.source,
    GalleryOverlay.mode,
    GalleryOverlay.annualYear,
  ].contains(configuration.entry.overlay);
  bool get _sheet => configuration.entry.overlay?.isBottomSheet ?? false;
  bool get _popup => !_menu && !_sheet;
  bool get _hasTripFlight =>
      configuration.entry.overlay == GalleryOverlay.trip &&
      configuration.entry.anchor != null;

  @override
  Curve get _reverseMotionCurve =>
      _hasTripFlight ? GalleryMotion.standard : super._reverseMotionCurve;

  @override
  bool didPop(void result) {
    final popped = super.didPop(result);
    // Predictive back can reach the endpoint before the route actually pops.
    if (popped && animation!.isDismissed) _releaseTripSource?.call();
    return popped;
  }

  @override
  bool get reducePopupMotion => configuration.reduceMotion;
  bool get _fadeOnly =>
      configuration.reduceMotion &&
      _usesAdaptiveModalShell(configuration.entry.overlay!);
  @override
  bool get barrierDismissible => true;
  @override
  Color get barrierColor => _menu
      ? Colors.transparent
      : configuration.entry.overlay == GalleryOverlay.annualLetter
      ? _letterScrim
      : _sheet
      ? GalleryMotion.sheetScrim
      : const Color(0x99000000);

  Color _resolvedBarrierColor(BuildContext context) =>
      configuration.entry.overlay == GalleryOverlay.annualLetter &&
          Theme.of(context).brightness == Brightness.dark
      ? _letterScrimDark
      : barrierColor;
  @override
  String get barrierLabel => _menu ? '关闭菜单' : '关闭弹层';
  @override
  Curve get barrierCurve => _GalleryMotion.curve;
  @override
  Widget buildModalBarrier() => AnimatedBuilder(
    animation: Listenable.merge([animation!, _dragVisibility]),
    builder: (context, _) {
      final scrim = Color.lerp(
        Colors.transparent,
        _resolvedBarrierColor(context),
        _dragVisibility.value *
            (configuration.reduceMotion && !_fadeOnly
                ? 1
                : _popup
                ? galleryPopupScrimProgress(animation!, this)
                : motionProgress(animation!)),
      )!;
      final barrier = ModalBarrier(
        color: scrim,
        dismissible: barrierDismissible,
        onDismiss: () {
          if (_faceCropping) {
            configuration.controller.exitFaceCrop();
          } else {
            navigator?.maybePop();
          }
        },
        semanticsLabel: barrierLabel,
        barrierSemanticsDismissible: true,
      );
      if (scrim.a == 0) return barrier;
      final tokens = Theme.of(context).extension<GalleryTokens>()!;
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: gallerySystemBars(Color.alphaBlend(scrim, tokens.canvas)),
        child: barrier,
      );
    },
  );
  @override
  Duration get transitionDuration => configuration.reduceMotion
      ? _fadeOnly
            ? GalleryMotion.instant
            : Duration.zero
      : _menu
      ? _GalleryMotion.menu
      : _sheet
      ? _GalleryMotion.sheet
      : GalleryMotion.popupEnter;
  @override
  Duration get reverseTransitionDuration => configuration.reduceMotion
      ? _fadeOnly
            ? GalleryMotion.instant
            : Duration.zero
      : _menu
      ? _GalleryMotion.menuBack
      : _sheet
      ? _GalleryMotion.sheetBack
      : GalleryMotion.popupExit;
  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => configuration.child;
  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final value = configuration.reduceMotion && !_fadeOnly
        ? 1.0
        : motionProgress(animation);
    final content = interactive(child);
    if (_hasTripFlight) return content;
    final layout = _GalleryModalLayout.resolve(
      context,
      configuration.entry.overlay!,
    );
    if (_sheet) {
      // While the cropper is open the route stays put: the predictive gesture
      // crossfades cropper → face sheet inside the page instead of sliding.
      if (_cropGesture || _faceCropping) return content;
      // Keep the sheet's painted content reusable while it tracks the gesture
      // or slides away, matching the page route's boundary placement.
      return ClipRect(
        child: Transform.translate(
          offset: Offset(_fadeOnly ? 0 : layout.drawerWidth * (1 - value), 0),
          child: FractionalTranslation(
            translation: Offset(
              0,
              layout.isDrawer || _fadeOnly ? 0 : 1 - value,
            ),
            child: Opacity(
              opacity: _fadeOnly
                  ? value
                  : const Interval(0, .35).transform(value),
              child: RepaintBoundary(child: content),
            ),
          ),
        ),
      );
    }
    return _menu || configuration.reduceMotion
        ? content
        : buildGalleryPopupTransition(this, animation, content);
  }

  bool get _faceCropping =>
      configuration.entry.overlay == GalleryOverlay.face &&
      configuration.controller.faceCrop?.editing == true;

  bool get _letterInner =>
      configuration.entry.overlay == GalleryOverlay.annualLetter &&
      (configuration.controller.annualLetterCardMode ||
          configuration.controller.annualLetterNicknameEditing);

  /// True from the start of a predictive gesture that began in crop mode
  /// until the route animation settles, so committing the gesture (which
  /// exits crop mode) never switches mid-flight to the sheet slide.
  bool _cropGesture = false;
  bool _letterGesture = false;

  void _cropGestureSettled(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _cropGesture = false;
      controller?.removeStatusListener(_cropGestureSettled);
    }
  }

  @override
  void handleStartBackGesture({double progress = 1}) {
    if (_faceCropping) {
      _cropGesture = true;
      controller?.addStatusListener(_cropGestureSettled);
    }
    if (_letterInner) {
      _letterGesture = true;
    }
    super.handleStartBackGesture(progress: progress);
  }

  @override
  void handleCommitBackGesture() {
    if (_letterGesture && _letterInner) {
      configuration.controller.back();
    } else if (_cropGesture && _faceCropping) {
      configuration.controller.exitFaceCrop();
    } else {
      super.handleCommitBackGesture();
      return;
    }
    if (isCurrent) {
      controller?.animateTo(
        1,
        duration: transitionDuration * (1 - controller!.value),
        curve: _GalleryMotion.curve,
      );
    }
    _settleGesture();
  }

  @override
  void dispose() {
    controller?.removeStatusListener(_cropGestureSettled);
    super.dispose();
    _dragVisibility.dispose();
  }
}

/// Sink the floating navigation while a subpage page route covers the main
/// entry.
///
/// [_GalleryPageRoute] drives [ModalRoute.secondaryAnimation] for the route
/// below and its `canTransitionTo` ignores popup routes, so the bar follows
/// only main → subpage transitions, in both directions and during predictive
/// back. Sibling tabs do not push routes, so they leave the bar in place.
class _GalleryNavSink extends StatelessWidget {
  const _GalleryNavSink({
    required this.route,
    required this.distance,
    required this.animate,
    required this.child,
  });

  final ModalRoute<void>? route;
  final double distance;
  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!animate) return child;
    final route = this.route;
    final progressAnimation = route?.secondaryAnimation;
    if (progressAnimation == null) return child;
    return AnimatedBuilder(
      animation: progressAnimation,
      child: child,
      builder: (context, child) {
        // Share the page's easing and its linear predictive-back progress.
        // No independent controller can restart when the route reverses.
        final double progress;
        if (MediaQuery.disableAnimationsOf(context)) {
          progress = switch (progressAnimation.status) {
            AnimationStatus.dismissed || AnimationStatus.reverse => 0,
            AnimationStatus.forward || AnimationStatus.completed => 1,
          };
        } else {
          progress =
              (route is _GalleryPageRoute
                      ? route.motionProgress(progressAnimation)
                      : progressAnimation.value)
                  .clamp(0.0, 1.0);
        }
        final hidden = progress > 0;
        // Keep the layout slot; only the painted bar leaves the screen, and
        // once it has started it stops taking taps, focus or semantics.
        return ExcludeSemantics(
          excluding: hidden,
          child: ExcludeFocus(
            excluding: hidden,
            child: IgnorePointer(
              ignoring: hidden,
              child: Transform.translate(
                offset: Offset(0, progress * distance),
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _GalleryMainTransition extends StatefulWidget {
  const _GalleryMainTransition({
    required this.page,
    required this.builder,
    required this.reduceMotion,
  });
  final GalleryPage page;
  final Widget Function(GalleryPage) builder;
  final bool reduceMotion;
  @override
  State<_GalleryMainTransition> createState() => _GalleryMainTransitionState();
}

class _GalleryMainSlot {
  _GalleryMainSlot(this.child, {this.begin = 1, this.offsetBegin = 0});
  Widget child;
  double begin, end = 1;
  double offsetBegin, offsetEnd = 0;
  double position(double progress) => begin + (end - begin) * progress;
  double offset(double progress) =>
      offsetBegin + (offsetEnd - offsetBegin) * progress;
}

class _GalleryMainTransitionState extends State<_GalleryMainTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation =
      AnimationController(
        vsync: this,
        duration: _GalleryMotion.main,
        value: 1,
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _slots.removeWhere((page, _) => page != widget.page));
        }
      });
  final Map<GalleryPage, _GalleryMainSlot> _slots = {};
  ScrollableState? _scrolling;

  bool _trackScroll(ScrollNotification event) {
    if (event.depth != 0 || event.metrics.axis != Axis.vertical) return false;
    if (event is ScrollStartNotification && event.context != null) {
      _scrolling = Scrollable.maybeOf(event.context!);
    } else if (event is ScrollEndNotification) {
      _scrolling = null;
    }
    return false;
  }

  double get _value => _GalleryMotion.curve.transform(_animation.value);

  @override
  void initState() {
    super.initState();
    _slots[widget.page] = _GalleryMainSlot(widget.builder(widget.page));
  }

  @override
  void didUpdateWidget(_GalleryMainTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.page != oldWidget.page) {
      // End the fling before TickerMode suspends it. This also lets the
      // scrollable save its live offset before the outgoing slot is removed.
      final scroll = _scrolling;
      _scrolling = null;
      if (scroll != null && scroll.mounted) {
        final position = scroll.position;
        if (position.isScrollingNotifier.value) {
          position.jumpTo(position.pixels);
        }
      }
    }
    if (widget.reduceMotion) {
      _animation.stop();
      _slots.clear();
      _slots[widget.page] = _GalleryMainSlot(widget.builder(widget.page));
      _animation.value = 1;
    } else if (widget.page != oldWidget.page) {
      final progress = _value;
      final pages = GalleryController.visibleMainPages;
      final targetIndex = pages.indexOf(widget.page);
      final direction = targetIndex > pages.indexOf(oldWidget.page)
          ? 1.0
          : -1.0;
      final activeOffset = _slots[oldWidget.page]?.offset(progress) ?? 0;
      // Only a new page joins the active page's edge. A third tap can bring
      // back a page that is still visible but no longer adjacent to it.
      final incoming = _slots[widget.page];
      final incomingOffset =
          incoming?.offset(progress) ?? activeOffset + direction;
      _animation.stop();
      for (final item in _slots.entries) {
        item.value.begin = item.value.position(progress);
        final offset = item.value.offset(progress);
        item.value.offsetBegin = offset;
        item.value.end = item.key == widget.page ? 1 : 0;
        // Exit on the side we already occupy to keep the viewport covered.
        final exitsLeft = offset == incomingOffset
            ? pages.indexOf(item.key) < targetIndex
            : offset < incomingOffset;
        item.value.offsetEnd = item.key == widget.page
            ? 0
            : (exitsLeft ? -1 : 1);
      }
      final child = widget.builder(widget.page);
      if (incoming == null) {
        _slots[widget.page] = _GalleryMainSlot(
          child,
          begin: 0,
          offsetBegin: incomingOffset,
        );
      } else {
        incoming.child = child;
      }
      _animation.forward(from: 0);
    } else {
      // A departing tab keeps the content it left with. Selecting it again
      // always builds the latest content before the first frame back.
      _slots[widget.page]!.child = widget.builder(widget.page);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Page builders resolve colours and layout in the parent view's context.
    // Keep visible departures in sync with theme and window changes too.
    MediaQuery.of(context);
    final live = context
        .getInheritedWidgetOfExactType<_GalleryLiveScope>()
        ?.notifier;
    for (final item in _slots.entries) {
      if (item.key == widget.page) continue;
      // Leaving the live wallet releases its index immediately. Its existing
      // layout still has the departing rows, but a new build would lose them.
      if (item.key == GalleryPage.cards && live?._watchingWallet == false) {
        continue;
      }
      item.value.child = widget.builder(item.key);
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  Widget _body(Widget child, Color background, {required bool active}) =>
      IgnorePointer(
        ignoring: !active,
        child: ExcludeFocus(
          excluding: !active,
          child: ExcludeSemantics(
            excluding: !active,
            child: TickerMode(
              enabled: active,
              child: RepaintBoundary(
                child: ColoredBox(
                  color: background,
                  child: NotificationListener<ScrollNotification>(
                    onNotification: active ? _trackScroll : null,
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final background = Theme.of(context).scaffoldBackgroundColor;
    // Only translation and opacity change on animation ticks.
    final layers = [
      for (final item in _slots.entries)
        (
          key: ValueKey(item.key),
          slot: item.value,
          body: _body(
            item.value.child,
            background,
            active: item.key == widget.page,
          ),
        ),
    ];
    return ClipRect(
      child: AnimatedBuilder(
        animation: _animation,
        builder: (context, _) {
          final progress = _value;
          return Stack(
            fit: StackFit.expand,
            children: [
              for (final layer in layers)
                Opacity(
                  key: layer.key,
                  opacity: layer.slot.position(progress),
                  child: FractionalTranslation(
                    translation: Offset(layer.slot.offset(progress), 0),
                    child: layer.body,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _GalleryFade extends StatelessWidget {
  const _GalleryFade({
    required this.identity,
    required this.child,
    required this.reduceMotion,
  });
  final Object identity;
  final Widget child;
  final bool reduceMotion;
  @override
  Widget build(BuildContext context) => reduceMotion
      ? child
      : AnimatedSwitcher(
          duration: reduceMotion ? Duration.zero : _GalleryMotion.content,
          switchInCurve: _GalleryMotion.curve,
          switchOutCurve: _GalleryMotion.curve,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: IgnorePointer(
              ignoring: child.key != ValueKey(identity),
              child: ExcludeFocus(
                excluding: child.key != ValueKey(identity),
                child: ExcludeSemantics(
                  excluding: child.key != ValueKey(identity),
                  child: child,
                ),
              ),
            ),
          ),
          child: KeyedSubtree(key: ValueKey(identity), child: child),
        );
}

class _GalleryCollapse extends StatefulWidget {
  const _GalleryCollapse({
    required this.open,
    required this.builder,
    required this.reduceMotion,
  });
  final bool open, reduceMotion;
  final WidgetBuilder builder;
  @override
  State<_GalleryCollapse> createState() => _GalleryCollapseState();
}

class _GalleryCollapseState extends State<_GalleryCollapse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation =
      AnimationController(
        vsync: this,
        duration: _GalleryMotion.expand,
        value: 1,
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed && !widget.open && mounted) {
          setState(() => _content = null);
        }
      });
  Widget? _content;
  late double _from = widget.open ? 1 : 0;
  late double _to = _from;
  double _offsetFrom = 0;
  double _offsetTo = 0;
  Curve _curve = GalleryMotion.decelerate;
  double get _progress => _curve.transform(_animation.value);
  double get _reveal => lerpDouble(_from, _to, _progress)!;
  double get _offset => lerpDouble(_offsetFrom, _offsetTo, _progress)!;

  @override
  void initState() {
    super.initState();
    // Initialize against the initial open state, before didUpdateWidget can
    // receive the first expansion.
    _animation;
    _to;
  }

  @override
  void didUpdateWidget(_GalleryCollapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reduceMotion) {
      _to = widget.open ? 1 : 0;
      _offsetTo = 0;
      _animation.value = 1;
    } else if (widget.open != oldWidget.open) {
      final offset = _offset;
      _from = _reveal;
      _to = widget.open ? 1 : 0;
      _offsetFrom = widget.open && _from == 0
          ? GalleryMotion.expandDistance
          : offset;
      _offsetTo = widget.open ? 0 : -GalleryMotion.micro;
      _curve = widget.open
          ? GalleryMotion.decelerate
          : GalleryMotion.accelerate;
      _animation.duration =
          (widget.open ? GalleryMotion.expand : GalleryMotion.collapse) *
          (_to - _from).abs();
      _animation.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.open) _content = widget.builder(context);
    if (_content == null || !widget.open && _reveal == 0) {
      return const SizedBox.shrink();
    }
    return ClipRect(
      child: AnimatedBuilder(
        animation: _animation,
        builder: (context, child) => Align(
          alignment: Alignment.topCenter,
          heightFactor: _reveal,
          child: Opacity(
            opacity: _reveal,
            child: Transform.translate(
              offset: Offset(0, _offset),
              child: child,
            ),
          ),
        ),
        child: IgnorePointer(
          ignoring: !widget.open,
          child: ExcludeFocus(
            excluding: !widget.open,
            child: ExcludeSemantics(
              excluding: !widget.open,
              child: RepaintBoundary(child: _content!),
            ),
          ),
        ),
      ),
    );
  }
}
