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
  bool flying = false;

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
    flying = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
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
            (flying ||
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
/// its clip and content translation move. Text is never scaled.
class _GalleryTripSurface extends StatefulWidget {
  const _GalleryTripSurface({required this.child});
  final Widget child;

  @override
  State<_GalleryTripSurface> createState() => _GalleryTripSurfaceState();
}

class _GalleryTripSurfaceState extends State<_GalleryTripSurface> {
  _GalleryTripSourceState? _source;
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
    final source = _registry?.tripSources[route.configuration.entry.anchorId];
    if (_source == null && source != null) {
      _source = source;
      _snapshot = source.widget.child;
      source.flying = true;
    }
  }

  @override
  void dispose() {
    _source?.restore();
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
        final reveal = const Interval(.12, .7).transform(progress);
        return _GalleryTripPaintSurface(
          key: const ValueKey('gallery-trip-transform'),
          anchor: _lastAnchor!,
          progress: progress,
          drawer: drawer,
          color: Color.lerp(tokens.canvas, tokens.raised, progress)!,
          border: tokens.line.withValues(alpha: progress),
          child: Stack(
            clipBehavior: Clip.none,
            fit: StackFit.passthrough,
            children: [
              Opacity(opacity: reveal, child: widget.child),
              if (_snapshot != null)
                Positioned(
                  left: 0,
                  top: 0,
                  width: _lastAnchor!.width,
                  height: _lastAnchor!.height,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: Opacity(
                        opacity: 1 - reveal,
                        child: Material(
                          type: MaterialType.transparency,
                          child: _GalleryTripSnapshot(
                            progress: progress,
                            child: _snapshot!,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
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

class _GalleryTripSummaryTarget extends SingleChildRenderObjectWidget {
  const _GalleryTripSummaryTarget({required super.child});
  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _GalleryTripSummaryRenderTarget();
}

class _GalleryTripSummaryRenderTarget extends RenderProxyBox {}

class _GalleryTripSnapshot extends SingleChildRenderObjectWidget {
  const _GalleryTripSnapshot({required this.progress, required super.child});
  final double progress;
  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _GalleryTripRenderSnapshot(progress);
  @override
  void updateRenderObject(
    BuildContext context,
    _GalleryTripRenderSnapshot renderObject,
  ) {
    renderObject.progress = progress;
    renderObject.markNeedsPaint();
  }
}

class _GalleryTripRenderSnapshot extends RenderProxyBox {
  _GalleryTripRenderSnapshot(this.progress);
  double progress;

  Offset get _destination {
    RenderObject? surface = parent;
    while (surface != null && surface is! _GalleryTripRenderSurface) {
      surface = surface.parent;
    }
    if (surface == null) return Offset.zero;
    _GalleryTripSummaryRenderTarget? target;
    void visit(RenderObject node) {
      if (node is _GalleryTripSummaryRenderTarget) {
        target = node;
      } else {
        node.visitChildren(visit);
      }
    }

    surface.visitChildren(visit);
    if (target == null) return Offset.zero;
    // Measure within the final layout, excluding the outer flight translation.
    final matrix = target!.getTransformTo(surface);
    return MatrixUtils.transformPoint(matrix, Offset.zero);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    context.paintChild(child!, offset + _destination * progress);
  }
}

class _GalleryTripFieldsReveal extends StatelessWidget {
  const _GalleryTripFieldsReveal({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route is! _GalleryPopupRoute ||
        route.configuration.entry.anchor == null ||
        route.configuration.reduceMotion) {
      return child;
    }
    return AnimatedBuilder(
      animation: route.animation!,
      child: child,
      builder: (context, child) => Opacity(
        opacity: const Interval(
          .2,
          .85,
        ).transform(route.motionProgress(route.animation!).clamp(0.0, 1.0)),
        child: child,
      ),
    );
  }
}
