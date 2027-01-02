part of 'gallery_app.dart';

const _tripDetailGutter = 18.0;

bool _usesRailOperatorVisual(GalleryRecord trip) =>
    trip['kind'] == 'rail' && !_isBusinessTicket(trip);

JourneyTransportVisual _tripVisual(
  GalleryRecord trip,
  DownloadedVisualPack? pack,
) {
  if (pack == null) unawaited(loadDownloadedVisualPack());
  final endpoints = trip['railVisualEndpoints'];
  return JourneyTransportVisual.resolve(
    pack: pack,
    // Gallery freezes dynamic list containers when it snapshots route data.
    // Keep the order and accept only the confirmed record shape at the boundary.
    endpoints: endpoints is Iterable<Object?>
        ? endpoints.whereType<JourneyRailVisualEndpoint>()
        : const [],
    cityLabel: trip['city'] as String?,
    isCrossCity: trip['isCrossCity'] == true,
    explicitLinesOnly:
        trip['scene'] != null &&
        trip['scene'] != TransactionScene.metro.name &&
        trip['scene'] != TransactionScene.bus.name,
  );
}

JourneyTransportVisual? _snapshotTripVisual(GalleryRecord trip) =>
    _usesRailOperatorVisual(trip)
    ? _tripVisual(trip, downloadedVisualSnapshot.value)
    : null;

class _GalleryTripVisualScope extends InheritedWidget {
  const _GalleryTripVisualScope({required this.visual, required super.child});

  final JourneyTransportVisual visual;

  static JourneyTransportVisual? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_GalleryTripVisualScope>()
      ?.visual;

  @override
  bool updateShouldNotify(_GalleryTripVisualScope oldWidget) =>
      !identical(visual, oldWidget.visual);
}

/// PopupRoutes cannot participate in Hero flights. Retain the ticket's layout
/// and source widget while the popup paints its own shared summary.
class _GalleryTripSource extends StatefulWidget {
  const _GalleryTripSource({
    super.key,
    required this.registry,
    required this.controller,
    required this.id,
    required this.child,
    this.trip,
    this.business = false,
  });
  final _GalleryAnchorRegistry registry;
  final GalleryController controller;
  final String id;
  final Widget child;
  final GalleryRecord? trip;
  final bool business;

  @override
  State<_GalleryTripSource> createState() => _GalleryTripSourceState();
}

class _GalleryTripSourceState extends State<_GalleryTripSource> {
  JourneyTransportVisual? visual;

  @override
  void initState() {
    super.initState();
    widget.registry.tripSources[widget.id] = this;
  }

  @override
  void didUpdateWidget(_GalleryTripSource oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.registry != widget.registry) {
      _unregister(oldWidget);
      widget.registry.tripSources[widget.id] = this;
    }
  }

  void _unregister(_GalleryTripSource source) {
    if (identical(source.registry.tripSources[source.id], this)) {
      source.registry.tripSources.remove(source.id);
    }
  }

  void restore() {
    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      // A shell can also be unmounted during build or layout.
      binding.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    _unregister(widget);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _GalleryMenuAnchor(
    registry: widget.registry,
    id: widget.id,
    child: AnimatedBuilder(
      animation: widget.controller,
      child: widget.child,
      builder: (context, child) {
        final hidden =
            !MediaQuery.disableAnimationsOf(context) &&
            (widget.registry.tripFlights.containsKey(widget.id) ||
                widget.controller.navigationStack.any(
                  (entry) =>
                      entry.anchorId == widget.id && entry.anchor != null,
                ));
        final trip = widget.trip;
        final ticket = trip == null
            ? child!
            : ValueListenableBuilder<DownloadedVisualPack?>(
                valueListenable: downloadedVisualSnapshot,
                child: child,
                builder: (context, pack, child) {
                  final route = widget.registry.tripFlights[widget.id]?._route;
                  final pinned =
                      route?.configuration.entry.tripVisual ??
                      widget.controller.navigationStack
                          .where((entry) => entry.anchorId == widget.id)
                          .firstOrNull
                          ?.tripVisual;
                  visual = pinned ?? _tripVisual(trip, pack);
                  return _GalleryTripVisualScope(
                    visual: visual!,
                    child: child!,
                  );
                },
              );
        return ExcludeSemantics(
          excluding: hidden,
          child: ExcludeFocus(
            excluding: hidden,
            child: IgnorePointer(
              ignoring: hidden,
              child: Opacity(opacity: hidden ? 0 : 1, child: ticket),
            ),
          ),
        );
      },
    ),
  );
}

/// The sheet stays at its final layout size. A business ticket travels above
/// the sheet independently, between the list row and the summary slot.
class _GalleryTripSurface extends StatefulWidget {
  const _GalleryTripSurface({required this.child});
  final Widget child;

  @override
  State<_GalleryTripSurface> createState() => _GalleryTripSurfaceState();
}

class _GalleryTripSurfaceState extends State<_GalleryTripSurface> {
  (_GalleryAnchorRegistry, String)? _flight;
  _GalleryPopupRoute? _route;
  Widget? _snapshot;
  _BusinessFlightAnchors? _business;
  Rect? _lastAnchor;

  _GalleryAnchorRegistry? get _registry =>
      context.findAncestorStateOfType<_GalleryViewState>()?.widget.anchors;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is! _GalleryPopupRoute) return;
    _lastAnchor ??= route.configuration.entry.anchor;
    if (_lastAnchor == null || route.configuration.reduceMotion) return;
    final registry = _registry;
    final id = route.configuration.entry.anchorId;
    if (registry == null || id == null || _flight != null) return;
    // A resized list may recycle this row while the detail stays open. Bind
    // the flight to the ticket id and keep its snapshot across shell changes.
    _flight = (registry, id);
    final source = registry.tripSources[id]?.widget;
    final previous = registry.tripFlights[id];
    final child = source?.child;
    final visual = route.configuration.entry.tripVisual;
    _snapshot = child == null
        ? previous?._snapshot
        : visual == null
        ? child
        : _GalleryTripVisualScope(visual: visual, child: child);
    // Annual milestones can open a business trip from a plain list row.
    // Only a real ticket at both ends can take the shared ticket path.
    final trip = route.configuration.entry.trip;
    if ((source?.business ?? (previous?._business != null)) &&
        trip != null &&
        trip['fieldJson'] == null &&
        _isBusinessTicket(trip)) {
      _business = _BusinessFlightAnchors();
    }
    registry.tripFlights[id] = this;
    _route = route;
    route._releaseTripSource = _releaseSource;
    route.animation!.addStatusListener(_handleFlightStatus);
  }

  void _handleFlightStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _route?.isActive == false) {
      // Restore before painting the first frame without the popup.
      _releaseSource();
    }
  }

  void _releaseSource() {
    // A drawer can take over before its old sheet is disposed.
    if (_flight case (final registry, final id)) {
      if (identical(registry.tripFlights[id], this)) {
        registry.tripFlights.remove(id);
        _route?._releaseTripSource = null;
        registry.tripSources[id]?.restore();
      }
    }
  }

  @override
  void dispose() {
    _route?.animation?.removeStatusListener(_handleFlightStatus);
    _releaseSource();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route is! _GalleryPopupRoute || _lastAnchor == null) {
      return widget.child;
    }
    if (route.configuration.reduceMotion) {
      return FadeTransition(opacity: route.animation!, child: widget.child);
    }
    final tokens = Theme.of(context).extension<GalleryTokens>()!;
    final drawer = _GalleryModalLayout.resolve(
      context,
      GalleryOverlay.trip,
    ).isDrawer;
    return AnimatedBuilder(
      animation: route.animation!,
      builder: (context, _) {
        final anchor = _registry?.boundsOf(
          route.configuration.entry.anchorId ?? '',
        );
        if (anchor != null) _lastAnchor = anchor;
        final progress = route.motionProgress(route.animation!).clamp(0.0, 1.0);
        final business = _business;
        final reveal = business == null
            ? GalleryMotion.sharedDetailReveal(progress)
            : GalleryMotion.businessDetail.transform(progress);
        final backdrop = business == null
            ? Color.lerp(tokens.surface, tokens.raised, reveal)!
            : Color.lerp(
                null,
                tokens.raised,
                GalleryMotion.businessBackdrop.transform(progress),
              )!;
        return _GalleryTripPaintSurface(
          key: const ValueKey('gallery-trip-transform'),
          anchor: _lastAnchor!,
          progress: progress,
          corners: BorderRadius.lerp(
            business == null
                ? const BorderRadius.all(Radius.circular(18))
                : _BusinessTicket.standalone,
            drawer
                ? const BorderRadius.horizontal(left: Radius.circular(24))
                : const BorderRadius.vertical(top: Radius.circular(24)),
            progress,
          )!,
          color: backdrop,
          border: business == null
              ? tokens.line
              : Color.lerp(null, tokens.line, reveal)!,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final anchorWidth = _lastAnchor!.width;
              final currentWidth = lerpDouble(anchorWidth, width, progress)!;
              final stack = Stack(
                clipBehavior: Clip.none,
                fit: StackFit.passthrough,
                children: [
                  Opacity(
                    key: const ValueKey('trip-flight-detail'),
                    opacity: reveal,
                    child: Transform.scale(
                      alignment: Alignment.topLeft,
                      scale: width > 0 && width.isFinite
                          ? currentWidth / width
                          : 1,
                      child: business == null
                          ? widget.child
                          : KeyedSubtree(
                              key: business.detail,
                              child: widget.child,
                            ),
                    ),
                  ),
                  if (business != null && progress < 1)
                    Positioned.fill(
                      child: _MovingBusinessTicket(
                        anchors: business,
                        start: _lastAnchor!.size,
                        progress: progress,
                        child: _snapshot!,
                      ),
                    )
                  else if (business == null && _snapshot != null && reveal < 1)
                    Positioned(
                      left: 0,
                      top: 0,
                      width: _lastAnchor!.width,
                      height: _lastAnchor!.height,
                      child: IgnorePointer(
                        child: ExcludeSemantics(
                          child: Opacity(
                            key: const ValueKey('trip-flight-ticket'),
                            opacity: 1 - reveal,
                            child: Material(
                              type: MaterialType.transparency,
                              child: Transform.scale(
                                alignment: Alignment.topLeft,
                                scale: anchorWidth > 0 && width.isFinite
                                    ? currentWidth / anchorWidth
                                    : 1,
                                child: _snapshot!,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
              return business == null
                  ? stack
                  : _BusinessFlightScope(
                      target: business.target,
                      progress: progress,
                      child: stack,
                    );
            },
          ),
        );
      },
    );
  }
}

/// These keys belong to one popup, including during phone/drawer handoff.
/// Measure after layout, in the unscaled sheet's coordinates. This includes
/// the scroll offset but excludes the outer window's animated translation.
class _BusinessFlightAnchors {
  final detail = GlobalKey();
  final target = GlobalKey();

  ({Rect ticket, Rect viewport})? measure() {
    final root = detail.currentContext?.findRenderObject();
    final box = target.currentContext?.findRenderObject();
    if (root is! RenderBox ||
        box is! RenderBox ||
        !root.attached ||
        !box.attached ||
        !root.hasSize ||
        !box.hasSize) {
      return null;
    }
    Rect bounds(RenderBox item) =>
        item.localToGlobal(Offset.zero, ancestor: root) & item.size;
    final RenderObject? scroll = RenderAbstractViewport.maybeOf(box);
    final viewport = scroll is RenderBox
        ? bounds(scroll)
        : Offset.zero & root.size;
    return (ticket: bounds(box), viewport: viewport);
  }
}

class _BusinessFlightScope extends InheritedWidget {
  const _BusinessFlightScope({
    required this.target,
    required this.progress,
    required super.child,
  });

  final GlobalKey target;
  final double progress;

  static _BusinessFlightScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BusinessFlightScope>();

  @override
  bool updateShouldNotify(_BusinessFlightScope oldWidget) =>
      progress != oldWidget.progress || target != oldWidget.target;
}

/// Reserve the actual summary's space without painting a second ticket.
class _BusinessTicketTarget extends StatelessWidget {
  const _BusinessTicketTarget({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = _BusinessFlightScope.of(context);
    if (scope == null) return child;
    return Opacity(
      key: scope.target,
      opacity: scope.progress < 1 ? 0 : 1,
      child: TickerMode(enabled: scope.progress == 1, child: child),
    );
  }
}

/// Only the detail-only station labels unfold. The stations, time and fare
/// stay opaque and are never stretched vertically.
class _BusinessStopReveal extends StatelessWidget {
  const _BusinessStopReveal({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final progress = _BusinessFlightScope.of(context)?.progress ?? 0;
    if (progress == 0) return const SizedBox.shrink();
    return ClipRect(
      child: Align(
        alignment: Alignment.bottomLeft,
        heightFactor: progress,
        child: Opacity(
          opacity: progress,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _MovingBusinessTicket extends StatelessWidget {
  const _MovingBusinessTicket({
    required this.anchors,
    required this.start,
    required this.progress,
    required this.child,
  });
  final _BusinessFlightAnchors anchors;
  final Size start;
  final double progress;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: ClipRect(
        clipper: _BusinessFlightClip(anchors, start, progress),
        child: Flow(
          clipBehavior: Clip.none,
          delegate: _BusinessFlightLayout(anchors, start.width, progress),
          children: [
            Material(
              key: const ValueKey('trip-flight-ticket'),
              type: MaterialType.transparency,
              child: child,
            ),
          ],
        ),
      ),
    ),
  );
}

class _BusinessFlightLayout extends FlowDelegate {
  _BusinessFlightLayout(this.anchors, this.startWidth, this.progress);
  final _BusinessFlightAnchors anchors;
  final double startWidth;
  final double progress;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) {
    final endWidth = math.max(
      0.0,
      constraints.maxWidth - 2 * _tripDetailGutter,
    );
    return BoxConstraints.tightFor(
      width: lerpDouble(startWidth, endWidth, progress),
    );
  }

  @override
  void paintChildren(FlowPaintingContext context) {
    final landing = anchors.measure();
    if (landing == null) {
      context.paintChild(0);
      return;
    }
    final target = landing.ticket;
    // After a long scroll, return from just behind the viewport header.
    // Off-screen scroll distance must not delay the ticket's reappearance.
    final y = math.max(target.top, landing.viewport.top - target.height);
    context.paintChild(
      0,
      transform: Matrix4.translationValues(
        target.left * progress,
        y * progress,
        0,
      ),
    );
  }

  @override
  bool shouldRelayout(_BusinessFlightLayout oldDelegate) =>
      startWidth != oldDelegate.startWidth || progress != oldDelegate.progress;

  @override
  bool shouldRepaint(_BusinessFlightLayout oldDelegate) =>
      anchors != oldDelegate.anchors || shouldRelayout(oldDelegate);
}

class _BusinessFlightClip extends CustomClipper<Rect> {
  _BusinessFlightClip(this.anchors, this.start, this.progress);
  final _BusinessFlightAnchors anchors;
  final Size start;
  final double progress;

  @override
  Rect getClip(Size size) {
    final viewport = anchors.measure()?.viewport ?? Offset.zero & size;
    return Rect.lerp(Offset.zero & start, viewport, progress)!;
  }

  @override
  bool shouldReclip(_BusinessFlightClip oldClipper) =>
      start != oldClipper.start ||
      anchors != oldClipper.anchors ||
      progress != oldClipper.progress;
}

class _GalleryTripPaintSurface extends SingleChildRenderObjectWidget {
  const _GalleryTripPaintSurface({
    super.key,
    required this.anchor,
    required this.progress,
    required this.corners,
    required this.color,
    required this.border,
    required super.child,
  });
  final Rect anchor;
  final double progress;
  final BorderRadius corners;
  final Color color, border;

  @override
  _GalleryTripRenderSurface createRenderObject(BuildContext context) =>
      _GalleryTripRenderSurface(anchor, progress, corners, color, border);

  @override
  void updateRenderObject(
    BuildContext context,
    _GalleryTripRenderSurface renderObject,
  ) => renderObject.update(anchor, progress, corners, color, border);
}

class _GalleryTripRenderSurface extends RenderProxyBox {
  _GalleryTripRenderSurface(
    this.anchor,
    this.progress,
    this.corners,
    this.color,
    this.border,
  );
  Rect anchor;
  double progress;
  BorderRadius corners;
  Color color, border;

  void update(
    Rect anchor,
    double progress,
    BorderRadius corners,
    Color color,
    Color border,
  ) {
    this.anchor = anchor;
    this.progress = progress;
    this.corners = corners;
    this.color = color;
    this.border = border;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  Rect get flightRect {
    if (!hasSize) return Rect.zero;
    final origin = localToGlobal(Offset.zero);
    return Rect.lerp(anchor.shift(-origin), Offset.zero & size, progress)!;
  }

  @override
  Rect get paintBounds => flightRect;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || size.isEmpty) return;
    final rect = flightRect;
    final shape = corners.toRRect(Offset.zero & rect.size);
    final translated = offset + rect.topLeft;
    context.canvas.drawRRect(shape.shift(translated), Paint()..color = color);
    context.pushClipRRect(
      needsCompositing,
      translated,
      shape.outerRect,
      shape,
      (context, offset) => context.paintChild(child!, offset),
    );
    context.canvas.drawRRect(
      shape.shift(translated),
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final offset = flightRect.topLeft;
    transform.translateByDouble(offset.dx, offset.dy, 0, 1);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintOffset(
        offset: flightRect.topLeft,
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );
}
