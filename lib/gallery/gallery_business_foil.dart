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
/// Only painters listen, so moving the reflection never rebuilds trip data.
class _BusinessGold extends ChangeNotifier {
  _BusinessGold(TickerProvider vsync)
    : _sweep = AnimationController(
        vsync: vsync,
        duration: GalleryMotion.businessGoldSweep,
      ) {
    _sweep.addListener(notifyListeners);
    _sweep.addStatusListener(_onStatus);
  }

  final AnimationController _sweep;
  Timer? _rest;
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

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !hasListeners || !_resumed) {
      return;
    }
    _rest?.cancel();
    _rest = Timer(GalleryMotion.businessGoldRest, play);
  }

  void play() {
    if (!_resumed || !hasListeners || _sweep.isAnimating) return;
    _rest?.cancel();
    _rest = null;
    _sweep.forward(from: _sweep.isCompleted ? 0 : null);
  }

  void _stop() {
    _rest?.cancel();
    _rest = null;
    _sweep.stop();
  }

  void setResumed(bool resumed) {
    _resumed = resumed;
    if (resumed) {
      play();
    } else {
      _stop();
    }
  }

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first) play();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) _stop();
  }

  @override
  void dispose() {
    _rest?.cancel();
    _sweep.dispose();
    super.dispose();
  }
}

// A slanted band travels beyond both edges. The resting and end frames
// match, and the same reflection catches the paper, foil and fine border.
ui.Shader _goldReflection(
  Size size,
  double progress,
  List<Color> colors,
  List<double> stops,
) {
  final reach = size.width * .31 + size.height * .22;
  final center = Offset(
    lerpDouble(-reach, size.width + reach, progress)!,
    size.height / 2,
  );
  final half = const Offset(1, .36) * (size.width * .26);
  return ui.Gradient.linear(center - half, center + half, colors, stops);
}

class _SeatGlint extends CustomPainter {
  _SeatGlint(this.gold) : super(repaint: gold);
  final _BusinessGold gold;

  @override
  void paint(Canvas canvas, Size size) {
    final u = (gold.progress - .395) / .265;
    if (u <= 0 || u >= 1 || size.isEmpty) return;
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(7)),
      Paint()
        ..shader = _goldReflection(
          size,
          u,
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

/// Fine engraved curves stay at the edge of the ticket, behind the ink.
class _FlightLines extends CustomPainter {
  _FlightLines(this.gold) : super(repaint: gold);
  final _BusinessGold? gold;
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
    if (_size != size) _layout(size);
    const bronze = Color(0x22EBC37D);
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .85
      ..color = bronze;
    final u = gold?.progress ?? 0;
    canvas.drawPath(_inner, ink);
    if (u <= 0 || u >= 1) {
      canvas.drawPath(_rim, ink);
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
          const [0, .22, .42, .48, .56, .63, 1],
        ),
    );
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
  bool shouldRepaint(_FlightLines oldDelegate) => oldDelegate.gold != gold;
}

class _TicketEdge extends CustomPainter {
  _TicketEdge(this.highContrast, this.radius, this.gold) : super(repaint: gold);
  final _BusinessGold? gold;
  final bool highContrast;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    final width = highContrast ? 2.0 : 1.0;
    // At an internal join the group already paints an inset separator.
    // Extend that end of the stroke outside the clip until its corners open.
    double outset(Radius corner) =>
        width * (1 - (corner.x / 20).clamp(0.0, 1.0));
    final frame = radius.toRRect(
      Rect.fromLTRB(
        0,
        -outset(radius.topLeft),
        size.width,
        size.height + outset(radius.bottomLeft),
      ),
    );
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = highContrast ? _BusinessInk.gold : _BusinessInk.edge;
    final u = gold?.progress ?? 0;
    if (u > 0 && u < 1 && !size.isEmpty) {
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
      oldDelegate.highContrast != highContrast ||
      oldDelegate.radius != radius ||
      oldDelegate.gold != gold;
}
