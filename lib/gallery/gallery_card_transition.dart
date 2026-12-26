part of 'gallery_app.dart';

/// Do not ask Flutter to lay out unrelated routes offstage to find heroes.
class _GalleryCardHeroController extends HeroController {
  bool _isWalletPair(Route<dynamic>? first, Route<dynamic>? second) =>
      first is _GalleryPageRoute &&
      second is _GalleryPageRoute &&
      !first.configuration.reduceMotion &&
      !second.configuration.reduceMotion &&
      (first.configuration.cardTransition && second.isFirst ||
          second.configuration.cardTransition && first.isFirst);

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    if (_isWalletPair(topRoute, previousTopRoute)) {
      super.didChangeTop(topRoute, previousTopRoute);
    }
  }

  @override
  void didStartUserGesture(
    Route<dynamic> route,
    Route<dynamic>? previousRoute,
  ) {
    if (_isWalletPair(route, previousRoute)) {
      super.didStartUserGesture(route, previousRoute);
    }
  }
}

enum _CardFlightField { title, balance, brand, extra }

/// Fields retain their own layout and text metrics while the card changes size.
class _CardFlightPart extends StatelessWidget {
  const _CardFlightPart(this.field, {required this.child, this.flightChild});
  final _CardFlightField field;
  final Widget child;
  final Widget? flightChild;

  @override
  Widget build(BuildContext context) => child;
}

class _CardFlightScope extends InheritedWidget {
  const _CardFlightScope({
    required this.sources,
    required this.openCard,
    required super.child,
  });
  final Map<String, BuildContext> sources;
  final void Function(GalleryCard card) openCard;

  static _CardFlightScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_CardFlightScope>();

  @override
  bool updateShouldNotify(_CardFlightScope oldWidget) =>
      !identical(sources, oldWidget.sources);
}

Rect? _visibleCardBounds(BuildContext? context) {
  if (context == null || !context.mounted) return null;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize || box.size.isEmpty) {
    return null;
  }
  final rect = box.localToGlobal(Offset.zero) & box.size;
  if (!rect.isFinite) return null;
  final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
  if (viewport is RenderBox && viewport.hasSize) {
    final visible = viewport.localToGlobal(Offset.zero) & viewport.size;
    // Partially clipped cards use the ordinary route instead of jumping out
    // of a pinned header or the navigation bar at the beginning of the flight.
    if (!visible.contains(rect.topLeft) ||
        !visible.contains(rect.bottomRight - const Offset(.1, .1))) {
      return null;
    }
  }
  final view = context.findAncestorStateOfType<_GalleryViewState>();
  final headerObject = view?._walletHeaderKey.currentContext
      ?.findRenderObject();
  if (headerObject is RenderBox &&
      headerObject.attached &&
      headerObject.hasSize) {
    final header = headerObject.localToGlobal(Offset.zero) & headerObject.size;
    if (header.overlaps(rect) && rect.top < header.bottom) return null;
  }
  return rect;
}

class _GalleryCardHero extends StatefulWidget {
  const _GalleryCardHero({
    required this.card,
    required this.detail,
    required this.child,
  });
  final GalleryCard card;
  final bool detail;
  final Widget child;

  @override
  State<_GalleryCardHero> createState() => _GalleryCardHeroState();
}

class _GalleryCardHeroState extends State<_GalleryCardHero> {
  Map<String, BuildContext>? _sources;
  String? _registered;
  _CardFlightSnapshot? _snapshot;
  bool _captureScheduled = false;

  void _scheduleCapture() {
    if (_captureScheduled) return;
    _captureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is RenderBox &&
          box.attached &&
          box.hasSize &&
          !box.size.isEmpty) {
        _snapshot = _CardFlightSnapshot.capture(this);
      }
    });
  }

  void _unregister() {
    if (identical(_sources?[_registered], context)) {
      _sources?.remove(_registered);
    }
    _registered = null;
  }

  @override
  void deactivate() {
    _unregister();
    _snapshot = null;
    super.deactivate();
  }

  @override
  void didUpdateWidget(_GalleryCardHero oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.card.id != widget.card.id ||
        !identical(oldWidget.card.image, widget.card.image) ||
        oldWidget.detail != widget.detail) {
      _snapshot = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    _scheduleCapture();
    _unregister();
    _sources = _CardFlightScope.of(context)?.sources;
    final route = ModalRoute.of(context);
    final enabled =
        !MediaQuery.disableAnimationsOf(context) &&
        (!widget.detail ||
            route is _GalleryPageRoute && route.configuration.cardTransition);
    if (enabled && !widget.detail) {
      _registered = widget.card.id;
      _sources?[widget.card.id] = context;
    }
    return HeroMode(
      enabled: enabled,
      child: Hero(
        tag: ('wallet-card', widget.card.id),
        transitionOnUserGestures: true,
        curve: GalleryMotion.linear,
        reverseCurve: GalleryMotion.linear,
        createRectTween: (begin, end) => RectTween(begin: begin, end: end),
        flightShuttleBuilder: (flightContext, animation, direction, from, to) {
          final a = from.findAncestorStateOfType<_GalleryCardHeroState>();
          final b = to.findAncestorStateOfType<_GalleryCardHeroState>();
          final source = a?._snapshot ?? b?._snapshot;
          final target = b?._snapshot ?? a?._snapshot;
          if (source == null || target == null) {
            return const SizedBox.shrink();
          }
          return ExcludeSemantics(
            child: _GalleryCardFlight(
              animation: animation,
              from: source,
              to: target,
              returning: direction == HeroFlightDirection.pop,
            ),
          );
        },
        child: widget.child,
      ),
    );
  }
}

class _CardFlightSnapshot {
  _CardFlightSnapshot(this.card, this.detail, this.size, this.tokens);
  final GalleryCard card;
  final bool detail;
  final Size size;
  final GalleryTokens tokens;
  final parts = <_CardFlightField, ({Rect rect, Widget child})>{};
  double exposure = 0;

  static _CardFlightSnapshot capture(_GalleryCardHeroState state) {
    final box = state.context.findRenderObject()! as RenderBox;
    final original = state.widget.card;
    final card = GalleryCard.preview(
      original,
      image: original.image,
      imageSize: original.imageSize,
      detailCrop: original.detailCrop,
      listCrop: original.listCrop,
    );
    final result = _CardFlightSnapshot(
      card,
      state.widget.detail,
      box.size,
      Theme.of(state.context).extension<GalleryTokens>()!,
    );
    void visit(Element element) {
      if (element.widget case _CardFlightPart part) {
        final childBox = element.findRenderObject();
        if (childBox is RenderBox && childBox.hasSize) {
          result.parts[part.field] = (
            rect:
                childBox.localToGlobal(Offset.zero, ancestor: box) &
                childBox.size,
            child: part.flightChild ?? part.child,
          );
        }
        return;
      }
      if (element is StatefulElement && element.state is _AdaptiveFaceState) {
        result.exposure =
            (element.state as _AdaptiveFaceState)._ink?.exposure ?? 0;
      }
      element.visitChildren(visit);
    }

    state.context.visitChildElements(visit);
    return result;
  }
}

/// The Navigator owns the flight and its placeholders, including reversals.
/// The card travels as one surface. Its two endpoint layouts are kept intact
/// and handed off together, rather than flying individual labels.
class _GalleryCardFlight extends StatelessWidget {
  const _GalleryCardFlight({
    required this.animation,
    required this.from,
    required this.to,
    required this.returning,
  });
  final Animation<double> animation;
  final _CardFlightSnapshot from, to;
  final bool returning;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: animation,
    builder: (context, _) {
      final p = (returning ? 1 - animation.value : animation.value).clamp(
        0.0,
        1.0,
      );
      final opened = returning ? 1 - p : p;
      final detailReveal = GalleryMotion.sharedDetailReveal(opened);
      final sourceOpacity = returning ? detailReveal : 1 - detailReveal;
      final sourceFace = GalleryCardFace.byId(from.card.face);
      final targetFace = GalleryCardFace.byId(to.card.face);
      final a = from.detail
          ? [sourceFace.start, sourceFace.end]
          : [from.tokens.cardSurface, from.tokens.cardSurface];
      final b = to.detail
          ? [targetFace.start, targetFace.end]
          : [to.tokens.cardSurface, to.tokens.cardSurface];
      final cropA = from.detail ? from.card.detailCrop : from.card.listCrop;
      final cropB = to.detail ? to.card.detailCrop : to.card.listCrop;
      final sameImage = identical(from.card.image, to.card.image);
      final crop = GalleryFaceCrop(
        scale: lerpDouble(cropA.scale, cropB.scale, p)!,
        offsetX: lerpDouble(cropA.offsetX, cropB.offsetX, p)!,
        offsetY: lerpDouble(cropA.offsetY, cropB.offsetY, p)!,
      );
      return Material(
        key: ValueKey('wallet-card-flight-${from.card.id}'),
        type: MaterialType.transparency,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(
            lerpDouble(from.detail ? 22 : 24, to.detail ? 22 : 24, p)!,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(a[0], b[0], p)!,
                  Color.lerp(a[1], b[1], p)!,
                ],
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (sameImage && from.card.image != null)
                  _FaceCropImage(
                    card: from.card,
                    crop: crop,
                    ink: _FaceInk(
                      {},
                      false,
                      false,
                      lerpDouble(from.exposure, to.exposure, p)!,
                    ),
                  ),
                if (!sameImage) ...[
                  if (from.card.image != null)
                    Opacity(
                      opacity: 1 - p,
                      child: _FaceCropImage(
                        card: from.card,
                        crop: cropA,
                        ink: _FaceInk({}, false, false, from.exposure),
                      ),
                    ),
                  if (to.card.image != null)
                    Opacity(
                      opacity: p,
                      child: _FaceCropImage(
                        card: to.card,
                        crop: cropB,
                        ink: _FaceInk({}, false, false, to.exposure),
                      ),
                    ),
                ],
                if (identical(from, to))
                  _faceContents(from, 1)
                else ...[
                  _faceContents(from, sourceOpacity),
                  _faceContents(to, 1 - sourceOpacity),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _faceContents(_CardFlightSnapshot face, double opacity) => Opacity(
    key: ValueKey(face.detail ? 'wallet-flight-detail' : 'wallet-flight-row'),
    opacity: opacity,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.topLeft,
      child: SizedBox.fromSize(
        size: face.size,
        child: Stack(
          children: [
            for (final part in face.parts.values)
              Positioned.fromRect(rect: part.rect, child: part.child),
          ],
        ),
      ),
    ),
  );
}
