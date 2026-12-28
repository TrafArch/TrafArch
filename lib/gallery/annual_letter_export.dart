import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'annual_letter.dart';

class AnnualLetterArt {
  const AnnualLetterArt({
    required this.day,
    required this.night,
    required this.icon,
  });

  final ui.Picture day;
  final ui.Picture night;
  final ui.Image icon;

  ui.Picture picture(bool night) => night ? this.night : day;

  void dispose() {
    day.dispose();
    night.dispose();
    icon.dispose();
  }
}

Future<ui.Picture> _loadAnnualLetterArt(String asset) async {
  final loader = SvgAssetLoader(asset);
  final info = await vg.loadPicture(loader, null);
  return info.picture;
}

Future<AnnualLetterArt> loadAnnualLetterArtPair() async {
  final day = await _loadAnnualLetterArt(annualLetterDayAsset);
  ui.Picture? night;
  try {
    night = await _loadAnnualLetterArt(annualLetterNightAsset);
    final bytes = await rootBundle.load(annualLetterIconAsset);
    final icon = await decodeImageFromList(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
    return AnnualLetterArt(day: day, night: night, icon: icon);
  } catch (_) {
    day.dispose();
    night?.dispose();
    rethrow;
  }
}

void paintAnnualLetterCard({
  required Canvas canvas,
  required AnnualLetterCardLayout layout,
  required ui.Picture art,
  required ui.Image icon,
  required AnnualLetterSnapshot snapshot,
  Color cutout = const Color(0xFFFFFFFF),
}) {
  final colors = layout.colors;
  final card = RRect.fromRectAndRadius(
    Rect.fromLTWH(0, 0, annualLetterCardWidth, layout.height),
    const Radius.circular(annualLetterCardRadius),
  );
  canvas.save();
  canvas.clipRRect(card);
  canvas.drawRRect(card, Paint()..color = colors.canvas);

  _paintArt(
    canvas: canvas,
    art: art,
    dest: const Rect.fromLTWH(
      0,
      0,
      annualLetterCardWidth,
      annualLetterArtHeight,
    ),
  );

  _paintContent(canvas, layout, snapshot, colors);
  _paintFooter(canvas, layout, snapshot, colors, icon);
  canvas.restore();

  canvas.drawRRect(
    card.deflate(1.2),
    Paint()
      ..color = colors.border
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4,
  );
  _paintTicketCuts(canvas, layout, colors, cutout);
}

void _paintArt({
  required Canvas canvas,
  required ui.Picture art,
  required Rect dest,
}) {
  // The SVGs share a 1100 × 700 viewport. Frame the scene inside the
  // illustrated transit card before fitting it to the ticket header.
  const scene = Rect.fromLTWH(
    annualLetterArtSourceLeft,
    annualLetterArtSourceTop,
    annualLetterArtSourceWidth,
    annualLetterArtSourceHeight,
  );
  final fitted = applyBoxFit(BoxFit.cover, scene.size, dest.size);
  final source = Alignment.center.inscribe(fitted.source, scene);
  final scale = dest.width / source.width;
  canvas.save();
  canvas.clipRect(dest);
  canvas.translate(dest.left, dest.top);
  canvas.scale(scale);
  canvas.translate(-source.left, -source.top);
  canvas.drawPicture(art);
  canvas.restore();
}

void _paintContent(
  Canvas canvas,
  AnnualLetterCardLayout layout,
  AnnualLetterSnapshot snapshot,
  AnnualLetterCardColors colors,
) {
  var y = annualLetterArtHeight + 35;
  final kicker = _paintText(
    canvas,
    '年度乘车纪念',
    TextStyle(
      color: colors.kicker,
      fontSize: 32,
      height: 1.3,
      fontWeight: FontWeight.w600,
    ),
    Offset(annualLetterCardInset, y),
    annualLetterCardContentWidth,
  );
  final year = _measureSize(
    '${snapshot.year}',
    TextStyle(
      color: colors.muted,
      fontSize: 38,
      height: 1.2,
      letterSpacing: 3,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
    annualLetterCardContentWidth,
  );
  y += kicker.height + 12;
  final titleHeight = _paintText(
    canvas,
    layout.title,
    TextStyle(
      color: colors.text,
      fontSize: 60,
      height: 1.24,
      fontWeight: FontWeight.w600,
      fontFamily: 'serif',
      letterSpacing: -2,
    ),
    Offset(annualLetterCardInset, y),
    annualLetterCardContentWidth - year.width - 24,
  );
  _paintText(
    canvas,
    '${snapshot.year}',
    TextStyle(
      color: colors.muted,
      fontSize: 38,
      height: 1.2,
      letterSpacing: 3,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
    Offset(annualLetterCardInset, y + titleHeight.height - year.height),
    annualLetterCardContentWidth,
    align: TextAlign.right,
  );
  y += math.max(titleHeight.height, year.height) + 29;
  canvas.drawRect(
    Rect.fromLTWH(annualLetterCardInset, y, annualLetterCardContentWidth, 2),
    Paint()..color = colors.rule,
  );
  y += 25;

  final railWidth = annualLetterCardContentWidth / 2;
  _paintStat(
    canvas,
    annualLetterPadCount(snapshot.railCount),
    '次列车',
    Offset(annualLetterCardInset, y),
    railWidth,
    colors,
  );
  canvas.drawRect(
    Rect.fromLTWH(annualLetterCardInset + railWidth, y + 8, 2, 122),
    Paint()..color = colors.rule,
  );
  _paintStat(
    canvas,
    annualLetterPadCount(snapshot.cityCount),
    annualLetterCardCityLabel(snapshot),
    Offset(annualLetterCardInset + railWidth + 88, y),
    railWidth - 88,
    colors,
  );
  y += 138;

  final headingStyle = TextStyle(
    color: colors.muted,
    fontSize: 28,
    height: 1.3,
    fontWeight: FontWeight.w500,
    letterSpacing: 2,
  );
  final cityStyle = TextStyle(
    color: colors.text,
    fontSize: 37,
    height: 1.4,
    fontFamily: 'serif',
  );
  final noteStyle = TextStyle(color: colors.muted, fontSize: 28, height: 1.35);
  var citiesHeight =
      _measureText(
        annualLetterCardCitiesHeading(snapshot),
        headingStyle,
        annualLetterCardContentWidth,
      ) +
      12;
  for (final line in layout.cityLines) {
    citiesHeight += _measureText(line, cityStyle, annualLetterCardContentWidth);
  }
  final note = snapshot.coverageNote;
  if (note != null && note.isNotEmpty) {
    citiesHeight +=
        16 + _measureText(note, noteStyle, annualLetterCardContentWidth);
  }
  y = math.max(y + 20, layout.dividerY - 22 - citiesHeight);

  y += _paintText(
    canvas,
    annualLetterCardCitiesHeading(snapshot),
    headingStyle,
    Offset(annualLetterCardInset, y),
    annualLetterCardContentWidth,
  ).height;
  y += 12;
  for (final line in layout.cityLines) {
    y += _paintText(
      canvas,
      line,
      cityStyle,
      Offset(annualLetterCardInset, y),
      annualLetterCardContentWidth,
    ).height;
  }
  if (note != null && note.isNotEmpty) {
    y += 16;
    _paintText(
      canvas,
      note,
      noteStyle,
      Offset(annualLetterCardInset, y),
      annualLetterCardContentWidth,
    );
  }
}

void _paintStat(
  Canvas canvas,
  String value,
  String label,
  Offset origin,
  double width,
  AnnualLetterCardColors colors,
) {
  final valueHeight = _paintText(
    canvas,
    value,
    TextStyle(
      color: colors.stat,
      fontSize: 137,
      height: 0.95,
      fontWeight: FontWeight.w600,
      letterSpacing: -8,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
    origin,
    width,
  );
  _paintText(
    canvas,
    label,
    TextStyle(color: colors.muted, fontSize: 32, height: 1.3),
    Offset(origin.dx, origin.dy + valueHeight.height + 4),
    width,
  );
}

void _paintFooter(
  Canvas canvas,
  AnnualLetterCardLayout layout,
  AnnualLetterSnapshot snapshot,
  AnnualLetterCardColors colors,
  ui.Image icon,
) {
  final top = layout.dividerY;
  canvas.drawRect(
    Rect.fromLTWH(0, top, annualLetterCardWidth, annualLetterFooterHeight),
    Paint()..color = colors.footer,
  );

  const iconSize = 92.0;
  final iconTop = top + (annualLetterFooterHeight - iconSize) / 2;
  final iconRect = Rect.fromLTWH(
    annualLetterCardInset,
    iconTop,
    iconSize,
    iconSize,
  );
  canvas.save();
  canvas.clipRRect(
    RRect.fromRectAndRadius(iconRect, const Radius.circular(22)),
  );
  paintImage(
    canvas: canvas,
    rect: iconRect,
    image: icon,
    fit: BoxFit.contain,
    filterQuality: FilterQuality.medium,
  );
  canvas.restore();

  final textLeft = annualLetterCardInset + iconSize + 28;
  _paintText(
    canvas,
    'TrafArch 途光',
    TextStyle(
      color: colors.text,
      fontSize: 42,
      height: 1.3,
      fontWeight: FontWeight.w600,
    ),
    Offset(textLeft, iconTop + 8),
    520,
  );
  _paintText(
    canvas,
    '年度乘车足迹',
    TextStyle(color: colors.muted, fontSize: 28, height: 1.3),
    Offset(textLeft, iconTop + 52),
    520,
  );
  _paintText(
    canvas,
    '${snapshot.year}',
    TextStyle(
      color: colors.muted,
      fontSize: 30,
      height: 1.2,
      letterSpacing: 2.4,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
    Offset(annualLetterCardInset, top + 108),
    annualLetterCardContentWidth,
    align: TextAlign.right,
  );
}

void _paintTicketCuts(
  Canvas canvas,
  AnnualLetterCardLayout layout,
  AnnualLetterCardColors colors,
  Color cutout,
) {
  final y = layout.dividerY;
  final dash = Paint()
    ..color = colors.divider
    ..strokeWidth = 2.4
    ..style = PaintingStyle.stroke;
  const dashWidth = 14.0;
  const gap = 12.0;
  var x = 66.0;
  const end = annualLetterCardWidth - 66.0;
  while (x < end) {
    final next = math.min(x + dashWidth, end);
    canvas.drawLine(Offset(x, y), Offset(next, y), dash);
    x += dashWidth + gap;
  }

  final cut = Paint()..color = cutout;
  final ring = Paint()
    ..color = colors.border
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.4;
  for (final cx in [0.0, annualLetterCardWidth]) {
    canvas.drawCircle(Offset(cx, y), annualLetterNotchRadius, cut);
    canvas.drawCircle(Offset(cx, y), annualLetterNotchRadius, ring);
  }
}

Size _measureSize(String text, TextStyle style, double width) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: width);
  final size = Size(painter.width, painter.height);
  painter.dispose();
  return size;
}

double _measureText(String text, TextStyle style, double width) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: width);
  final height = painter.height;
  painter.dispose();
  return height;
}

Size _paintText(
  Canvas canvas,
  String text,
  TextStyle style,
  Offset offset,
  double width, {
  TextAlign align = TextAlign.left,
}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textAlign: align,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: width);
  final dx = align == TextAlign.right
      ? offset.dx + width - painter.width
      : offset.dx;
  painter.paint(canvas, Offset(dx, offset.dy));
  final size = Size(painter.width, painter.height);
  painter.dispose();
  return size;
}

Future<Uint8List> encodeAnnualLetterPng({
  required AnnualLetterSnapshot snapshot,
  required String nickname,
  required bool night,
  required AnnualLetterArt art,
}) async {
  final layout = AnnualLetterCardLayout.measure(
    snapshot: snapshot,
    nickname: nickname,
    night: night,
  );
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  paintAnnualLetterCard(
    canvas: canvas,
    layout: layout,
    art: art.picture(night),
    icon: art.icon,
    snapshot: snapshot,
  );
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(
      annualLetterCardWidth.round(),
      layout.height.round(),
    );
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) {
        throw StateError('图片生成失败，请重试');
      }
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

Future<bool> annualLetterArtAvailable(AssetBundle bundle) async {
  try {
    await bundle.load(annualLetterDayAsset);
    await bundle.load(annualLetterNightAsset);
    await bundle.load(annualLetterIconAsset);
    return true;
  } catch (_) {
    return false;
  }
}
