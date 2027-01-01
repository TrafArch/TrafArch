part of 'gallery_app.dart';

bool _isBusinessTicket(GalleryRecord row) =>
    row['kind'] == 'rail' &&
    row['entryOnly'] != true &&
    row['seatLabel'] == daxingBusinessSeat;

/// A dedicated ticket palette keeps the gold and ivory ink legible on the
/// same dark stock in both system themes. Route badges retain their own art.
abstract final class _BusinessInk {
  static const station = Color(0xFFFFF7E5);
  static const gold = Color(0xFFFFE1A1);
  static const secondary = Color(0xFFE4D6BF);
  static const edge = Color(0xFFB29761);
  static const black = Color(0xFF211A0E);
  static const smoke = Color(0xFF36322B);
}

/// Wrap the fare like the other labels, then align only the fare to the
/// trailing edge of its own row. The badges always stay next to the city.
class _BusinessFareLine extends Wrap {
  const _BusinessFareLine({required super.spacing, required super.children})
    : super(runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center);

  @override
  RenderWrap createRenderObject(BuildContext context) {
    final render = _RenderBusinessFareLine();
    updateRenderObject(context, render);
    return render;
  }
}

class _RenderBusinessFareLine extends RenderWrap {
  @override
  void performLayout() {
    super.performLayout();
    final fare = lastChild;
    if (fare == null) return;
    final data = fare.parentData! as WrapParentData;
    final x = textDirection == TextDirection.rtl
        ? 0.0
        : size.width - fare.size.width;
    data.offset = Offset(x, data.offset.dy);
  }
}

class _BusinessTicket extends StatelessWidget {
  static const standalone = BorderRadius.all(Radius.circular(20));

  const _BusinessTicket({
    required super.key,
    required this.corners,
    required this.heading,
    required this.fareBelow,
    required this.route,
    required this.highContrast,
    this.onTap,
  });

  final BorderRadius corners;
  final Widget heading;
  final Widget? fareBelow;
  final Widget route;
  final bool highContrast;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final radius = corners == standalone
        ? standalone
        : BorderRadius.lerp(
            corners,
            standalone,
            _BusinessFlightScope.of(context)?.progress ?? 0,
          )!;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF332E24),
            Color(0xFF191A1C),
            Color(0xFF101115),
            Color(0xFF25211B),
          ],
          stops: [0, .34, .73, 1],
        ),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: CustomPaint(
          painter: highContrast ? null : const _FlightLines(),
          foregroundPainter: _TicketEdge(highContrast, radius),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onTap,
              splashColor: const Color(0x24FFE1A1),
              highlightColor: const Color(0x10FFE1A1),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(15, 14, 15, 17),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    heading,
                    if (fareBelow case final fare?) ...[
                      const SizedBox(height: 4),
                      Align(alignment: Alignment.centerRight, child: fare),
                    ],
                    const SizedBox(height: 8),
                    route,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BusinessMarks extends StatelessWidget {
  const _BusinessMarks({required this.foreignMark});

  final Widget? foreignMark;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.centerLeft,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const _BusinessSeatMark(),
        if (foreignMark != null) ...[const SizedBox(width: 6), foreignMark!],
      ],
    ),
  );
}

class _BusinessSeatMark extends StatelessWidget {
  const _BusinessSeatMark();

  @override
  Widget build(BuildContext context) => Semantics(
    label: daxingBusinessSeat,
    excludeSemantics: true,
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFE3C185), Color(0xFFFFE9B8), Color(0xFFD4AE69)],
        ),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            const Icon(
              Icons.flight_takeoff_rounded,
              color: _BusinessInk.black,
              size: 15,
            ),
            Text(
              daxingBusinessSeat,
              style: GalleryTypography.label.copyWith(
                color: _BusinessInk.black,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Fine engraved curves stay at the edge of the ticket, behind the ink.
class _FlightLines extends CustomPainter {
  const _FlightLines();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .85
      ..color = const Color(0x22EBC37D);
    for (var i = 0; i < 13; i++) {
      final t = i / 12;
      canvas.drawPath(
        Path()
          ..moveTo(w * (.36 + .42 * t), h + 2)
          ..cubicTo(
            w * (.89 + .11 * t),
            h * .91,
            w * (.67 + .28 * t),
            h * (.35 + .19 * t),
            w + 2,
            h * (.12 + .58 * t),
          ),
        ink,
      );
    }
  }

  @override
  bool shouldRepaint(_FlightLines oldDelegate) => false;
}

class _TicketEdge extends CustomPainter {
  const _TicketEdge(this.highContrast, this.radius);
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
    canvas.drawRRect(
      frame.deflate(width / 2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = highContrast ? _BusinessInk.gold : _BusinessInk.edge,
    );
  }

  @override
  bool shouldRepaint(_TicketEdge oldDelegate) =>
      oldDelegate.highContrast != highContrast || oldDelegate.radius != radius;
}
