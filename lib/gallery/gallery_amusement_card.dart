part of 'gallery_app.dart';

// The user may rename a card or choose an image. Only the verified issuer
// selects its artwork, never the title, RF identifier or Access Code.
enum _AicBrand {
  aime('Aime', 'aic-aime.png', 0xfff1fcff, 0xff89e5eb, 0xff063957),
  bana('Banapass', 'aic-banapass.svg', 0xfffff7e7, 0xffffce7a, 0xff552906),
  eam('e-amusement', 'aic-e-amusement.png', 0xff11152f, 0xff39317f, 0xfffaf9ff),
  nesica('NESiCA', 'aic-nesica.png', 0xff17191f, 0xff39313d, 0xfffffaf8);

  const _AicBrand(this.issuer, this.asset, this.start, this.end, this.text);
  final String issuer, asset;
  final int start, end, text;
  static const presetId = 'aic';

  static _AicBrand? of(GalleryCard card) {
    final issuer = card.amusementIc?.issuer;
    if (issuer == null) return null;
    return values.where((brand) => brand.issuer == issuer).firstOrNull;
  }

  static _AicBrand? artwork(GalleryCard card) =>
      card.face == presetId && card.image == null ? of(card) : null;

  Color get foreground => Color(text);
  Color get secondary => foreground.withValues(alpha: .83);
  GalleryCardFace get preset =>
      GalleryCardFace(presetId, '品牌', Color(start), Color(end));
}

String _aicTitle(GalleryCard card) {
  final identity = card.amusementIc;
  if (identity == null || card.name != identity.displayName) return card.name;
  return identity.issuer ?? card.name;
}

class _AicLogo extends StatelessWidget {
  const _AicLogo(this.brand);
  final _AicBrand brand;

  @override
  Widget build(BuildContext context) {
    final asset = 'assets/gallery/${brand.asset}';
    final round = brand == _AicBrand.aime;
    return ExcludeSemantics(
      child: Container(
        key: ValueKey('aic-logo-${brand.issuer}'),
        width: 46,
        height: 46,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(round ? 23 : 12),
          color: brand == _AicBrand.nesica ? Colors.black : Colors.white,
        ),
        clipBehavior: Clip.antiAlias,
        alignment: Alignment.center,
        child: brand == _AicBrand.bana
            ? SvgPicture.asset(asset, width: 40, height: 24)
            : Image.asset(
                asset,
                width: round ? 38 : 46,
                height: round ? 38 : 46,
                filterQuality: FilterQuality.medium,
              ),
      ),
    );
  }
}

const _aicNameStyle = TextStyle(
  fontFamily: 'sans-serif',
  fontSize: 23,
  height: 30 / 23,
  fontWeight: FontWeight.w700,
);
const _aicCodeStyle = TextStyle(
  fontFamily: 'monospace',
  fontSize: 19,
  height: 1.25,
  fontWeight: FontWeight.w600,
  fontFeatures: [FontFeature.tabularFigures()],
);

// Home and the expanding detail share both the layout and its measurement.
double _aicFaceHeight(BuildContext context, GalleryCard card, double width) {
  final title = _measureDetailText(
    context,
    _aicTitle(card),
    _aicNameStyle,
    math.max(1.0, width - 40 - 46 - 12),
  );
  final label = _measureDetailText(
    context,
    _accessCodeLabel(card),
    GalleryTypography.label,
    math.max(1.0, width - 40),
  );
  final code = _measureDetailText(context, '0', _aicCodeStyle, width);
  return math.max(
    204.0,
    40 + math.max(46.0, title.height) + 24 + label.height + 5 + code.height,
  );
}

class _AicFace extends StatelessWidget {
  const _AicFace(this.card, this.brand);
  final GalleryCard card;
  final _AicBrand brand;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => Container(
      key: ValueKey('card-face-${card.id}'),
      width: double.infinity,
      height: _aicFaceHeight(context, card, bounds.maxWidth),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(22)),
      child: CustomPaint(
        key: ValueKey('aic-face-${brand.issuer}'),
        painter: _AicArtwork(brand),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _AicLogo(brand),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _aicTitle(card),
                      key: ValueKey('face-title-${card.id}'),
                      style: _aicNameStyle.copyWith(color: brand.foreground),
                    ),
                  ),
                ],
              ),
              const Spacer(),
              Text(
                _accessCodeLabel(card),
                style: GalleryTypography.label.copyWith(color: brand.secondary),
              ),
              const SizedBox(height: 5),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  _faceCardNumberText(card),
                  key: ValueKey('face-card-number-${card.id}'),
                  style: _aicCodeStyle.copyWith(color: brand.foreground),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Brand illustrations are sized from the face itself. The lower strip is
/// quiet enough for the code and for the smaller wallet metadata.
class _AicArtwork extends CustomPainter {
  const _AicArtwork(this.brand, {this.wallet = false});
  final _AicBrand brand;
  final bool wallet;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipRect(rect);
    final w = size.width;
    final h = size.height;
    final paint = Paint();
    canvas.drawRect(
      rect,
      paint
        ..shader = LinearGradient(
          colors: [Color(brand.start), Color(brand.end)],
          stops: const [.08, 1],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ).createShader(rect),
    );
    paint.shader = null;
    // Limit the drawing scale on wide windows and when a long nickname wraps.
    final scale = math.min(w / 360, h / 136);
    canvas.save();
    canvas.translate(w, 0);
    canvas.scale(scale);
    final bottom = h / scale;
    switch (brand) {
      case _AicBrand.aime:
        final center = Offset(wallet ? -87 : -59, bottom * .28);
        final ring = Rect.fromCircle(center: center, radius: 97);
        paint
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 22
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xff17bbb4), Color(0xff007bcf)],
          ).createShader(ring);
        canvas.drawCircle(center, 97, paint);
        canvas.drawArc(
          Rect.fromCircle(center: center + const Offset(1, -6), radius: 57),
          -.15,
          1.58,
          false,
          paint,
        );
        canvas.drawCircle(center, 15, paint..style = PaintingStyle.fill);
        paint.shader = null;
        canvas.drawCircle(
          center,
          121,
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = const Color(0x77ffffff),
        );
        canvas.drawCircle(
          center + const Offset(-106, 58),
          5,
          paint
            ..style = PaintingStyle.fill
            ..color = Colors.white,
        );
      case _AicBrand.bana:
        for (final (x, y, width, color) in const [
          (108.0, 8.0, 38.0, 0xffffb51d),
          (74.0, 37.0, 26.0, 0xffff700c),
          (41.0, 58.0, 16.0, 0xffed4016),
        ]) {
          canvas.drawPath(
            Path()
              ..moveTo(-x, -6)
              ..quadraticBezierTo(-x - 28, bottom * .52, 8, y + 30),
            paint
              ..style = PaintingStyle.stroke
              ..strokeWidth = width
              ..color = Color(color),
          );
        }
        paint
          ..style = PaintingStyle.fill
          ..color = const Color(0xfff3881b);
        for (final p in const [
          Offset(-162, 22),
          Offset(-125, 63),
          Offset(-42, 103),
        ]) {
          canvas.drawRect(
            Rect.fromCenter(center: p, width: 15, height: 5),
            paint,
          );
          canvas.drawRect(
            Rect.fromCenter(center: p, width: 5, height: 15),
            paint,
          );
        }
      case _AicBrand.eam:
        canvas.skew(-.54, 0);
        for (final (x, width, color) in const [
          (-127.0, 2.0, 0xff657dfd),
          (-115.0, 8.0, 0xff584beb),
          (-88.0, 4.0, 0xff74e9ff),
          (-77.0, 20.0, 0xff4361dd),
          (-45.0, 6.0, 0xffc48aff),
          (-30.0, 15.0, 0xffff4f99),
          (-8.0, 4.0, 0xffff95b8),
          (12.0, 10.0, 0xff8a5bff),
        ]) {
          canvas.drawRect(
            Rect.fromLTWH(x, 0, width, bottom),
            paint..color = Color(color),
          );
        }
        for (var i = 0; i < 8; i++) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(-68 + i * 13, 45 + (i % 3) * 14, 9, 5),
              const Radius.circular(1),
            ),
            paint..color = const Color(0xccffffff),
          );
        }
      case _AicBrand.nesica:
        final center = Offset(-72, bottom * .39);
        canvas.drawPath(
          Path()
            ..moveTo(-186, -2)
            ..lineTo(1, -2)
            ..lineTo(1, 185)
            ..close(),
          paint..color = const Color(0xffdc2334),
        );
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = 11;
        final ring = Rect.fromCircle(center: center, radius: 63);
        canvas.drawArc(ring, .785, math.pi, false, paint);
        canvas.drawArc(
          ring,
          math.pi + .785,
          math.pi,
          false,
          paint..color = const Color(0xff17191f),
        );
        canvas.drawCircle(
          center,
          40,
          paint
            ..strokeWidth = 2
            ..color = const Color(0x8affffff),
        );
        canvas.drawCircle(
          center,
          27,
          paint
            ..style = PaintingStyle.fill
            ..color = const Color(0xfffdf6eb),
        );
        canvas.drawLine(
          center - const Offset(59, 59),
          center + const Offset(59, 59),
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = 10
            ..color = const Color(0xff161720),
        );
        canvas.drawCircle(
          center + const Offset(46, -46),
          8,
          paint
            ..style = PaintingStyle.fill
            ..color = Colors.white,
        );
    }
    canvas.restore();
    final base = Color(brand.start);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [
            base,
            base.withValues(alpha: .95),
            base.withValues(alpha: 0),
          ],
          stops: const [0, .52, .88],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [base.withValues(alpha: 0), base.withValues(alpha: .95)],
          stops: wallet ? const [.42, .76] : const [.47, .9],
        ).createShader(rect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AicArtwork oldDelegate) =>
      oldDelegate.brand != brand || oldDelegate.wallet != wallet;
}
