import 'package:flutter/material.dart';

import 'gallery_color_engine.dart';
import 'gallery_motion.dart';

enum GalleryElevation { flat, card, floating, modal }

abstract final class GalleryDialogMotion {
  static const enter = GalleryMotion.menu;
  static const exit = GalleryMotion.menuBack;
  static const initialScale = GalleryMotion.menuScale;
}

abstract final class GalleryGeometry {
  static const buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(14)),
  );
}

abstract final class GalleryTypography {
  static const feedback = TextStyle(
    fontSize: 14,
    height: 20 / 14,
    fontWeight: FontWeight.w500,
  );
  static const amount = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 20,
    height: 26 / 20,
    fontWeight: FontWeight.w600,
  );
  static const hero = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 36,
    height: 44 / 36,
    fontWeight: FontWeight.w600,
  );
  // 卡片详情展开态余额（spec 2.2 §12：display-balance 30px Semibold）。
  static const balance = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 30,
    height: 38 / 30,
    fontWeight: FontWeight.w600,
  );
  static const stat = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 24,
    height: 30 / 24,
    fontWeight: FontWeight.w600,
  );
  static const lead = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 16,
    height: 24 / 16,
    fontWeight: FontWeight.w500,
  );
  static const page = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 26,
    height: 32 / 26,
    fontWeight: FontWeight.w600,
  );
  static const section = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 18,
    height: 26 / 18,
    fontWeight: FontWeight.w600,
  );
  static const card = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 17,
    height: 24 / 17,
    fontWeight: FontWeight.w600,
  );
  static const body = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 15,
    height: 23 / 15,
    fontWeight: FontWeight.w400,
  );
  static const field = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 14,
    height: 21 / 14,
    fontWeight: FontWeight.w400,
  );
  static const label = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 13,
    height: 18 / 13,
    fontWeight: FontWeight.w500,
  );
  static const caption = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 12,
    height: 18 / 12,
    fontWeight: FontWeight.w400,
  );
  static const button = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 15,
    height: 22 / 15,
    fontWeight: FontWeight.w500,
  );
  static const navigation = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 12,
    height: 16 / 12,
    fontWeight: FontWeight.w600,
  );
  static const theme = TextTheme(
    displaySmall: hero,
    headlineMedium: page,
    titleLarge: section,
    titleMedium: card,
    titleSmall: label,
    bodyLarge: body,
    bodyMedium: body,
    bodySmall: caption,
    labelLarge: button,
    labelMedium: label,
    labelSmall: caption,
  );
}

/// Journey tickets follow the user's reference rather than the general type scale.
abstract final class GalleryJourneyTypography {
  // 日期分组标题与设置页区块标题同字号同字重（GalleryTypography.section）。
  static const date = GalleryTypography.section;
  static const time = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 14,
    height: 20 / 14,
    fontWeight: FontWeight.w400,
  );
  // 单向公交仅记录上车，时间与常规时间同为三号 14dp 且不加粗。
  static const oneWayTime = time;
  static const station = GalleryTypography.section;
  static const mode = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 16,
    height: 22 / 16,
    fontWeight: FontWeight.w400,
  );
  static const city = time;
  static const amount = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 18,
    height: 24 / 18,
    fontWeight: FontWeight.w400,
  );
  static const line = TextStyle(
    fontFamily: 'sans-serif',
    fontSize: 13,
    height: 18 / 13,
    fontWeight: FontWeight.w400,
  );
}

@immutable
class GalleryPalette {
  const GalleryPalette(this.id, this.name);
  final String id, name;
  static final values = [
    for (final spec in GalleryThemeSpec.values)
      GalleryPalette(spec.id, spec.name),
  ];
  static GalleryPalette byId(String id) =>
      values.firstWhere((p) => p.id == id, orElse: () => values.first);
  GalleryThemeSpec get spec => GalleryThemeSpec.byId(id);
  GallerySchemeTokens tokens(bool dark) => spec.tokens(dark);
  ColorScheme scheme(bool dark) => tokens(dark).scheme;
}

@immutable
class GalleryCardFace {
  const GalleryCardFace(this.id, this.name, this.start, this.end);
  final String id, name;
  final Color start, end;
  static const imageForeground = Colors.white;
  static const imageSecondaryForeground = Color.from(
    alpha: .82,
    red: 1,
    green: 1,
    blue: 1,
  );
  static const imageDarkForeground = Color(0xff1c1b1f);
  static const imageDarkSecondary = Color.from(
    alpha: .78,
    red: 28 / 255,
    green: 27 / 255,
    blue: 31 / 255,
  );
  bool get isCustom => id.startsWith('#');
  Color get foreground => isCustom
      ? GalleryColorEngine.readable(
          start.computeLuminance() < .18
              ? Colors.white
              : const Color(0xff18263a),
          start,
        )
      : const Color(0xff18263a);
  Color get secondaryForeground => isCustom
      ? GalleryColorEngine.readable(
          start.computeLuminance() < .18
              ? const Color(0xffeef2f6)
              : const Color(0xff304057),
          start,
        )
      : const Color(0xff304057);

  static final _hex = RegExp(r'^#?([a-fA-F0-9]{6})$');
  static Color? parseHex(String value) {
    final digits = _hex.firstMatch(value.trim())?.group(1);
    return digits == null
        ? null
        : Color(0xff000000 | int.parse(digits, radix: 16));
  }

  static String hex(Color color) =>
      '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

  // Older .face files and the default faces still use these gradient IDs.
  static const values = [
    GalleryCardFace('blue', '海蓝', Color(0xffc4dff7), Color(0xff8fb8e1)),
    GalleryCardFace('teal', '青玉', Color(0xffb9e5d9), Color(0xff82c7bd)),
    GalleryCardFace('graphite', '鸢紫', Color(0xffdccff0), Color(0xffb7a2d6)),
    GalleryCardFace('amber', '暖铜', Color(0xfff2d7b5), Color(0xffd9ad83)),
  ];
  static GalleryCardFace byId(String id) {
    if (id.startsWith('#')) {
      final color = parseHex(id);
      if (color != null) {
        return GalleryCardFace(hex(color), '自定义', color, color);
      }
    }
    return values.firstWhere((p) => p.id == id, orElse: () => values.first);
  }
}
