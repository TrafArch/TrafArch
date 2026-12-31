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

class _BusinessTicket extends StatelessWidget {
  const _BusinessTicket({
    required super.key,
    required this.heading,
    required this.foreignMark,
    required this.fare,
    required this.route,
    required this.highContrast,
    this.onTap,
  });

  final Widget heading;
  final Widget? foreignMark;
  final Widget fare;
  final Widget route;
  final bool highContrast;
  final VoidCallback? onTap;

  // Keep both badges on the right as a single unit, even when larger type
  // requires a second row.
  Widget _heading() => OverflowBar(
    spacing: 3,
    overflowSpacing: 6,
    alignment: MainAxisAlignment.spaceBetween,
    overflowAlignment: OverflowBarAlignment.end,
    children: [
      heading,
      FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerRight,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _BusinessSeatMark(),
            if (foreignMark != null) ...[
              const SizedBox(width: 6),
              foreignMark!,
            ],
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(20);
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
          foregroundPainter: _TicketEdge(highContrast),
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
                    _heading(),
                    const SizedBox(height: 4),
                    Align(alignment: Alignment.centerRight, child: fare),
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
  const _TicketEdge(this.highContrast);
  final bool highContrast;

  @override
  void paint(Canvas canvas, Size size) {
    final width = highContrast ? 2.0 : 1.0;
    final frame = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(20),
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
      oldDelegate.highContrast != highContrast;
}
