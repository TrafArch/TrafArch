part of 'gallery_app.dart';

/// PopupRoutes cannot participate in Hero flights. Retain the ticket's layout
/// and source widget while the popup paints its own shared summary.
class _GalleryTripSource extends StatefulWidget {
  const _GalleryTripSource({
    super.key,
    required this.registry,
    required this.controller,
    required this.id,
    required this.child,
  });
  final _GalleryAnchorRegistry registry;
  final GalleryController controller;
  final String id;
  final Widget child;

  @override
  State<_GalleryTripSource> createState() => _GalleryTripSourceState();
}

class _GalleryTripSourceState extends State<_GalleryTripSource> {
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
        return ExcludeSemantics(
          excluding: hidden,
          child: ExcludeFocus(
            excluding: hidden,
            child: IgnorePointer(
              ignoring: hidden,
              child: Opacity(opacity: hidden ? 0 : 1, child: child),
            ),
          ),
        );
      },
    ),
  );
}

/// Layout is unchanged throughout the flight. Only the background rectangle,
/// its clip and proportional content scale move; text never reflows mid-flight.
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
    _snapshot =
        registry.tripSources[id]?.widget.child ??
        registry.tripFlights[id]?._snapshot;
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
        final reveal = GalleryMotion.sharedDetailReveal(progress);
        return _GalleryTripPaintSurface(
          key: const ValueKey('gallery-trip-transform'),
          anchor: _lastAnchor!,
          progress: progress,
          drawer: drawer,
          color: Color.lerp(tokens.surface, tokens.raised, reveal)!,
          border: tokens.line,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final anchorWidth = _lastAnchor!.width;
              final currentWidth = lerpDouble(anchorWidth, width, progress)!;
              return Stack(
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
                      child: widget.child,
                    ),
                  ),
                  if (_snapshot != null && reveal < 1)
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
            },
          ),
        );
      },
    );
  }
}

class _GalleryTripPaintSurface extends SingleChildRenderObjectWidget {
  const _GalleryTripPaintSurface({
    super.key,
    required this.anchor,
    required this.progress,
    required this.drawer,
    required this.color,
    required this.border,
    required super.child,
  });
  final Rect anchor;
  final double progress;
  final bool drawer;
  final Color color, border;

  @override
  _GalleryTripRenderSurface createRenderObject(BuildContext context) =>
      _GalleryTripRenderSurface(anchor, progress, drawer, color, border);

  @override
  void updateRenderObject(
    BuildContext context,
    _GalleryTripRenderSurface renderObject,
  ) => renderObject.update(anchor, progress, drawer, color, border);
}

class _GalleryTripRenderSurface extends RenderProxyBox {
  _GalleryTripRenderSurface(
    this.anchor,
    this.progress,
    this.drawer,
    this.color,
    this.border,
  );
  Rect anchor;
  double progress;
  bool drawer;
  Color color, border;

  void update(
    Rect anchor,
    double progress,
    bool drawer,
    Color color,
    Color border,
  ) {
    this.anchor = anchor;
    this.progress = progress;
    this.drawer = drawer;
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
    final shape = RRect.fromRectAndCorners(
      Offset.zero & rect.size,
      topLeft: Radius.circular(lerpDouble(18, 24, progress)!),
      topRight: Radius.circular(
        drawer ? lerpDouble(18, 0, progress)! : lerpDouble(18, 24, progress)!,
      ),
      bottomLeft: Radius.circular(
        drawer ? lerpDouble(18, 24, progress)! : lerpDouble(18, 0, progress)!,
      ),
      bottomRight: Radius.circular(lerpDouble(18, 0, progress)!),
    );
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
