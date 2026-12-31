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
    required this.route,
    required this.highContrast,
    this.onTap,
  });

  final Widget heading;
  final Widget route;
  final bool highContrast;
  final VoidCallback? onTap;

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
                    heading,
                    const SizedBox(height: 5),
                    const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Expanded(child: Divider(color: Color(0x708F7A53))),
                        Flexible(
                          flex: 5,
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: _BusinessSeatMark(),
                          ),
                        ),
                        Expanded(child: Divider(color: Color(0x708F7A53))),
                      ],
                    ),
                    const SizedBox(height: 6),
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
    label: 'VIP 商务座',
    excludeSemantics: true,
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFE3C185), Color(0xFFFFE9B8), Color(0xFFD4AE69)],
        ),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            const Icon(
              Icons.flight_takeoff_rounded,
              color: _BusinessInk.black,
              size: 17,
            ),
            Text(
              'VIP',
              style: GalleryTypography.label.copyWith(
                color: _BusinessInk.black,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.1,
              ),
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
