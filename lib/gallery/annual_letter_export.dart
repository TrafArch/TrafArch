import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'annual_letter.dart';

class AnnualLetterArt {
  const AnnualLetterArt({required this.day, required this.night});

  final ui.Picture day;
  final ui.Picture night;

  ui.Picture picture(bool night) => night ? this.night : day;

  void dispose() {
    day.dispose();
    night.dispose();
  }
}

Future<ui.Picture> loadAnnualLetterArt(String asset) async {
  final loader = SvgAssetLoader(asset);
  final info = await vg.loadPicture(loader, null);
  return info.picture;
}

Future<AnnualLetterArt> loadAnnualLetterArtPair() async {
  final day = await loadAnnualLetterArt(annualLetterDayAsset);
  try {
    final night = await loadAnnualLetterArt(annualLetterNightAsset);
    return AnnualLetterArt(day: day, night: night);
  } catch (_) {
    day.dispose();
    rethrow;
  }
}

void paintAnnualLetterCard({
  required Canvas canvas,
  required AnnualLetterCardLayout layout,
  required ui.Picture art,
  required AnnualLetterSnapshot snapshot,
}) {
  final colors = layout.night
      ? AnnualLetterCardColors.night
      : AnnualLetterCardColors.day;
  canvas.drawRect(
    Rect.fromLTWH(0, 0, annualLetterCardWidth, layout.height),
    Paint()..color = colors.canvas,
  );
  canvas.save();
  canvas.drawPicture(art);
  canvas.restore();

  for (final block in layout.blocks) {
    final painter = TextPainter(
      text: TextSpan(
        text: block.spans == null ? block.text : null,
        style: block.style,
        children: block.spans,
      ),
      textAlign: block.align,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: annualLetterCardContentWidth);
    final dx = block.align == TextAlign.right
        ? annualLetterCardInset + annualLetterCardContentWidth - painter.width
        : annualLetterCardInset;
    painter.paint(canvas, Offset(dx, block.top));
    painter.dispose();
  }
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
    snapshot: snapshot,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(
    annualLetterCardWidth.round(),
    layout.height.round(),
  );
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  if (bytes == null) {
    throw StateError('图片生成失败，请重试');
  }
  return bytes.buffer.asUint8List();
}

Future<bool> annualLetterArtAvailable(AssetBundle bundle) async {
  try {
    await bundle.load(annualLetterDayAsset);
    await bundle.load(annualLetterNightAsset);
    return true;
  } catch (_) {
    return false;
  }
}
