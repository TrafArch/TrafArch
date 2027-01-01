part of 'gallery_app.dart';

/// Slivers cache nearby rows and the detail scroll view retains its summary.
/// Recheck at rest, without measuring all the tickets on every drag frame.
class _BusinessFoilViewport extends StatefulWidget {
  const _BusinessFoilViewport({required this.child});
  final Widget child;

  @override
  State<_BusinessFoilViewport> createState() => _BusinessFoilViewportState();
}

class _BusinessFoilViewportState extends State<_BusinessFoilViewport> {
  ScrollPosition? _scroll;
  bool _visible = true;
  bool _pending = false;

  void _attach(ScrollPosition? next) {
    if (identical(next, _scroll)) return;
    _scroll?.removeListener(_schedule);
    _scroll?.isScrollingNotifier.removeListener(_schedule);
    _scroll = next;
    next?.addListener(_schedule);
    next?.isScrollingNotifier.addListener(_schedule);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.sizeOf(context);
    _attach(Scrollable.maybeOf(context, axis: Axis.vertical)?.position);
    _schedule();
  }

  void _schedule() {
    if (_pending || _scroll?.isScrollingNotifier.value == true) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final RenderObject? viewport = RenderAbstractViewport.maybeOf(box);
      final visible =
          viewport is! RenderBox ||
          !viewport.hasSize ||
          (Offset.zero & viewport.size).overlaps(
            box.localToGlobal(Offset.zero, ancestor: viewport) & box.size,
          );
      if (visible != _visible) setState(() => _visible = visible);
    });
  }

  @override
  void dispose() {
    _attach(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      TickerMode(enabled: _visible, child: widget.child);
}

/// The source, moving ticket and summary all subscribe to the same light.
/// Only the decorative layer listens. Trip data stays out of the animation.
class _BusinessGold extends ChangeNotifier {
  _BusinessGold(TickerProvider vsync)
    : _sweep = AnimationController(
        vsync: vsync,
        duration: GalleryMotion.businessGoldSweep,
      ) {
    _sweep.addListener(notifyListeners);
  }

  final AnimationController _sweep;
  bool _resumed =
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  double get progress => _sweep.value;

  static _BusinessGold? of(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.highContrastOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      return null;
    }
    final flight = context
        .getInheritedWidgetOfExactType<_BusinessFlightScope>();
    if ((flight == null || flight.progress == 1) &&
        ModalRoute.isCurrentOf(context) == false) {
      return null;
    }
    return context
        .findAncestorStateOfType<_GalleryNavigatorState>()
        ?.businessGold;
  }

  void _sync() {
    if (!_resumed || !hasListeners) {
      _sweep.stop();
    } else if (!_sweep.isAnimating) {
      _sweep.repeat();
    }
  }

  void setResumed(bool resumed) {
    _resumed = resumed;
    _sync();
  }

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first) _sync();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) _sync();
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }
}

// The projection of the ticket diagonal spans exactly one period. The next
// reflection enters on the left while the previous one is still on the right.
ui.Shader _goldReflection(
  Size size,
  double progress,
  List<Color> colors,
  List<double> stops, {
  Offset origin = Offset.zero,
}) {
  const direction = Offset(1, .36);
  final period =
      direction *
      ((size.width + size.height * direction.dy) / direction.distanceSquared);
  final start = period * (progress - .5) - origin;
  return ui.Gradient.linear(
    start,
    start + period,
    colors,
    stops,
    TileMode.repeated,
  );
}

class _SeatGlint extends CustomPainter {
  _SeatGlint(this.gold) : super(repaint: gold);
  final _BusinessGold gold;

  @override
  void paint(Canvas canvas, Size size) {
    final u = (gold.progress - .395) / .265;
    if (u <= 0 || u >= 1 || size.isEmpty) return;
    final center = Offset(size.width * (u * 1.8 - .4), size.height / 2);
    final half = const Offset(1, .36) * (size.width * .26);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(7)),
      Paint()
        ..shader = ui.Gradient.linear(
          center - half,
          center + half,
          const [
            Color(0x00FFF6D8),
            Color(0x24D49325),
            Color(0xB4FFFBE9),
            Color(0x36FFFFF1),
            Color(0x00FFF6D8),
          ],
          const [0, .25, .50, .66, 1],
        ),
    );
  }

  @override
  bool shouldRepaint(_SeatGlint oldDelegate) => oldDelegate.gold != gold;
}

/// The watermark uses the same verified system mark as the transport icon.
/// No city artwork is bundled. Keep the engraved lines for offline installs
/// that have not yet received the visual pack.
class _BusinessFoil extends StatelessWidget {
  const _BusinessFoil({required this.highContrast, required this.gold});
  final bool highContrast;
  final _BusinessGold? gold;

  @override
  Widget build(BuildContext context) {
    if (highContrast) {
      return CustomPaint(foregroundPainter: _TicketEdge(true, null));
    }
    return ValueListenableBuilder<DownloadedVisualPack?>(
      valueListenable: downloadedVisualSnapshot,
      builder: (context, pack, _) {
        final mark = pack?.systemSvg('北京');
        final hasMark = mark != null && mark.isNotEmpty;
        return CustomPaint(
          painter: _FlightLines(gold, engrave: !hasMark),
          foregroundPainter: _TicketEdge(false, gold),
          child: hasMark ? _SilkEmblem(mark: mark, gold: gold) : null,
        );
      },
    );
  }
}

class _SilkEmblem extends StatelessWidget {
  const _SilkEmblem({required this.mark, required this.gold});
  final Uint8List mark;
  final _BusinessGold? gold;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final size = bounds.biggest;
      if (size.isEmpty || !size.isFinite) return const SizedBox.shrink();
      final side = math.min(size.height * .94, size.width * .36);
      final origin = Offset(size.width - side - 6, (size.height - side) / 2);
      return Stack(
        children: [
          Positioned(
            left: origin.dx,
            top: origin.dy,
            width: side,
            height: side,
            child: AnimatedBuilder(
              animation: gold ?? kAlwaysDismissedAnimation,
              child: RepaintBoundary(
                // The upper right and lower left sit under the fare and
                // arrival station. Keep those strokes quieter at peak light.
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) => ui.Gradient.linear(
                    rect.bottomLeft,
                    rect.topRight,
                    const [
                      Color(0x3DFFFFFF),
                      Color(0x54FFFFFF),
                      Color(0xBFFFFFFF),
                      Color(0xBFFFFFFF),
                      Color(0x49FFFFFF),
                      Color(0x62FFFFFF),
                    ],
                    const [0, .25, .4, .52, .69, 1],
                  ),
                  child: ClipPath(
                    clipper: const _SilkCuts(),
                    child: SvgPicture.memory(
                      mark,
                      key: ObjectKey(mark),
                      fit: BoxFit.contain,
                      excludeFromSemantics: true,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
              builder: (_, child) => ShaderMask(
                key: const ValueKey('business-foil-emblem'),
                blendMode: BlendMode.srcIn,
                shaderCallback: (_) => _goldReflection(
                  size,
                  gold?.progress ?? .25,
                  const [
                    Color(0x52D6A963),
                    Color(0x67E5AC56),
                    Color(0xA5FFE098),
                    Color(0x77DCA74D),
                    Color(0xC6FFF2BE),
                    Color(0x7CE8B45E),
                    Color(0x93FFDB87),
                    Color(0x52D6A963),
                  ],
                  const [0, .39, .45, .47, .49, .51, .55, .70],
                  origin: origin,
                ),
                child: child,
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// Each ribbon is a narrow curved cut through the original silhouette.
/// Keep this mask static while the reflection runs across it.
class _SilkCuts extends CustomClipper<Path> {
  const _SilkCuts();

  @override
  Path getClip(Size size) {
    final w = size.width;
    final rise = w * .36;
    final step = (w / 39).clamp(2.4, 4.0);
    final cuts = Path();
    for (var i = 0; i * step < size.height + rise; i++) {
      final y = step * i;
      final thickness = step * (i % 5 == 0 ? .56 : .41);
      final a = y - rise * .05;
      final b = y - rise * .53;
      cuts
        ..moveTo(0, y)
        ..cubicTo(w * .36, a, w * .68, b, w, y - rise)
        ..relativeLineTo(0, thickness)
        ..cubicTo(
          w * .68,
          b + thickness,
          w * .36,
          a + thickness,
          0,
          y + thickness,
        )
        ..close();
    }
    return cuts;
  }

  @override
  bool shouldReclip(_SilkCuts oldClipper) => false;
}

class _FlightLines extends CustomPainter {
  _FlightLines(this.gold, {required this.engrave}) : super(repaint: gold);
  final _BusinessGold? gold;
  final bool engrave;
  Size? _size;
  late Path _inner;
  late Path _rim;
  List<ui.PathMetric>? _arcs;

  void _layout(Size size) {
    _size = size;
    final w = size.width;
    final h = size.height;
    _inner = Path();
    _rim = Path();
    _arcs = null;
    for (var i = 0; i < 13; i++) {
      final t = i / 12;
      // Leave the fine lines behind the fare and station names in shadow.
      final path = i < 6 ? _inner : _rim;
      path
        ..moveTo(w * (.36 + .42 * t), h + 2)
        ..cubicTo(
          w * (.89 + .11 * t),
          h * .91,
          w * (.67 + .28 * t),
          h * (.35 + .19 * t),
          w + 2,
          h * (.12 + .58 * t),
        );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    if (engrave && _size != size) _layout(size);
    const bronze = Color(0x22EBC37D);
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .85
      ..color = bronze;
    final u = gold?.progress ?? 0;
    if (engrave) canvas.drawPath(_inner, ink);
    if (gold == null) {
      if (engrave) canvas.drawPath(_rim, ink);
      return;
    }
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = _goldReflection(
          size,
          u,
          const [
            Color(0x00D89834),
            Color(0x0EB77928),
            Color(0x25F3B955),
            Color(0x3CFFDF9C),
            Color(0x13EBA738),
            Color(0x25FAD391),
            Color(0x00D19438),
          ],
          const [.17, .32, .45, .49, .54, .59, .83],
        ),
    );
    if (!engrave) return;
    ink
      ..color = Colors.white
      ..shader = _goldReflection(
        size,
        u,
        const [
          bronze,
          Color(0x72E3A541),
          Color(0xD5FFE7A5),
          Color(0x66D8A744),
          Color(0x9CFFDB80),
          bronze,
        ],
        const [0, .32, .49, .56, .64, 1],
      );
    canvas.drawPath(_rim, ink);
    if (u <= .35 || u >= .98) return;
    final arcs = _arcs ??= _rim.computeMetrics().toList(growable: false);
    // A few bright edges follow the engraving instead of crossing the text.
    for (final i in const [0, 3, 6]) {
      final t = (u - .35 - i * .022) / .49;
      if (t <= 0 || t >= 1) continue;
      final arc = arcs[i];
      final d = arc.length * t;
      final point = arc.getTangentForOffset(d)?.position;
      if (point == null) continue;
      final intensity = math.sin(t * math.pi);
      final glint = ui.Gradient.radial(
        point,
        28,
        [
          const Color(0xFFFFF5CA).withValues(alpha: intensity),
          const Color(0xFFFAC45F).withValues(alpha: .64 * intensity),
          const Color(0x00C68628),
        ],
        const [0, .32, 1],
      );
      canvas.drawPath(
        arc.extractPath(d - 28, d + 24),
        ink
          ..strokeWidth = 1.45
          ..shader = glint,
      );
      canvas.drawCircle(
        point,
        9,
        Paint()
          ..shader = ui.Gradient.radial(point, 9, [
            const Color(0xFFFFDF93).withValues(alpha: .48 * intensity),
            const Color(0x00FFC646),
          ]),
      );
      canvas.drawCircle(
        point,
        1.25,
        Paint()..color = const Color(0xFFFFF9CF).withValues(alpha: intensity),
      );
    }
  }

  @override
  bool shouldRepaint(_FlightLines oldDelegate) =>
      oldDelegate.gold != gold || oldDelegate.engrave != engrave;
}

class _TicketEdge extends CustomPainter {
  _TicketEdge(this.highContrast, this.gold) : super(repaint: gold);
  final _BusinessGold? gold;
  final bool highContrast;

  @override
  void paint(Canvas canvas, Size size) {
    final width = highContrast ? 2.0 : 1.0;
    final frame = _BusinessTicket.standalone.toRRect(Offset.zero & size);
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = highContrast ? _BusinessInk.gold : _BusinessInk.edge;
    final u = gold?.progress ?? 0;
    if (gold != null && !size.isEmpty) {
      ink.shader = _goldReflection(
        size,
        u,
        const [
          _BusinessInk.edge,
          Color(0xFFE6BF73),
          Color(0xFFFFF8D4),
          Color(0xFFF9D484),
          _BusinessInk.edge,
        ],
        const [0, .37, .50, .62, 1],
      );
    }
    canvas.drawRRect(frame.deflate(width / 2), ink);
  }

  @override
  bool shouldRepaint(_TicketEdge oldDelegate) =>
      oldDelegate.highContrast != highContrast || oldDelegate.gold != gold;
}
