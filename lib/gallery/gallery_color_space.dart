import 'dart:math' as math;
import 'dart:ui';

import 'package:material_color_utilities/material_color_utilities.dart';

typedef OklchColor = ({double l, double c, double h});

/// D65 OKLCH and Material HCT share an sRGB interchange colour. Both gamut
/// mappers preserve lightness/tone and hue while reducing unattainable chroma.
abstract final class GalleryColorSpace {
  static Hct toHct(Color color) =>
      Hct.fromInt(color.withValues(colorSpace: ColorSpace.sRGB).toARGB32());

  static Color fromHct(Hct color) => Color(color.toInt());

  static double _toLinear(double c) =>
      c <= .04045 ? c / 12.92 : math.pow((c + .055) / 1.055, 2.4).toDouble();

  static double _toSrgb(double c) =>
      c <= .0031308 ? 12.92 * c : 1.055 * math.pow(c, 1 / 2.4) - .055;

  static OklchColor toOklch(Color color) {
    final srgb = color.withValues(colorSpace: ColorSpace.sRGB);
    final r = _toLinear(srgb.r.clamp(0.0, 1.0));
    final g = _toLinear(srgb.g.clamp(0.0, 1.0));
    final b = _toLinear(srgb.b.clamp(0.0, 1.0));
    final l = math.pow(
      .4122214708 * r + .5363325363 * g + .0514459929 * b,
      1 / 3,
    );
    final m = math.pow(
      .2119034982 * r + .6806995451 * g + .1073969566 * b,
      1 / 3,
    );
    final s = math.pow(
      .0883024619 * r + .2817188376 * g + .6299787005 * b,
      1 / 3,
    );
    final a = 1.9779984951 * l - 2.4285922050 * m + .4505937099 * s;
    final bb = .0259040371 * l + .7827717662 * m - .8086757660 * s;
    return (
      l: .2104542553 * l + .7936177850 * m - .0040720468 * s,
      c: math.sqrt(a * a + bb * bb),
      h: (math.atan2(bb, a) * 180 / math.pi) % 360,
    );
  }

  static ({double r, double g, double b}) _linearRgb(
    double l,
    double c,
    double cosHue,
    double sinHue,
  ) {
    final a = c * cosHue;
    final b = c * sinHue;
    final lp = l + .3963377774 * a + .2158037573 * b;
    final mp = l - .1055613458 * a - .0638541728 * b;
    final sp = l - .0894841775 * a - 1.2914855480 * b;
    final ll = lp * lp * lp;
    final mm = mp * mp * mp;
    final ss = sp * sp * sp;
    return (
      r: 4.0767416621 * ll - 3.3077115913 * mm + .2309699292 * ss,
      g: -1.2684380046 * ll + 2.6097574011 * mm - .3413193965 * ss,
      b: -.0041960863 * ll - .7034186147 * mm + 1.7076147010 * ss,
    );
  }

  static bool _inGamut(({double r, double g, double b}) channels) {
    bool valid(double value) => value >= -1e-7 && value <= 1 + 1e-7;
    return valid(channels.r) && valid(channels.g) && valid(channels.b);
  }

  static Color fromOklch(OklchColor color, {double alpha = 1}) {
    final l = color.l.clamp(0.0, 1.0);
    final h = color.h * math.pi / 180;
    final cosHue = math.cos(h);
    final sinHue = math.sin(h);
    var rgb = _linearRgb(l, color.c, cosHue, sinHue);
    if (!_inGamut(rgb)) {
      var low = 0.0;
      var high = color.c;
      rgb = _linearRgb(l, 0, cosHue, sinHue);
      for (var i = 0; i < 16; i++) {
        final mid = (low + high) / 2;
        final candidate = _linearRgb(l, mid, cosHue, sinHue);
        if (_inGamut(candidate)) {
          low = mid;
          rgb = candidate;
        } else {
          high = mid;
        }
      }
    }
    return Color.from(
      alpha: alpha,
      red: _toSrgb(rgb.r).clamp(0.0, 1.0),
      green: _toSrgb(rgb.g).clamp(0.0, 1.0),
      blue: _toSrgb(rgb.b).clamp(0.0, 1.0),
    );
  }

  static Color lerp(Color a, Color b, double t) {
    if (a == b || t <= 0) return a;
    if (t >= 1) return b;
    final from = toOklch(a);
    final to = toOklch(b);
    final fromHue = from.c < .001 ? to.h : from.h;
    final toHue = to.c < .001 ? fromHue : to.h;
    final arc = (toHue - fromHue + 180) % 360 - 180;
    return fromOklch((
      l: lerpDouble(from.l, to.l, t)!,
      c: lerpDouble(from.c, to.c, t)!,
      h: fromHue + arc * t,
    ), alpha: lerpDouble(a.a, b.a, t)!);
  }

  static double _ratio(double a, double b) =>
      (math.max(a, b) + .05) / (math.min(a, b) + .05);

  static double contrast(Color a, Color b) =>
      _ratio(a.computeLuminance(), b.computeLuminance());

  /// Move only as far as needed toward the most legible end of the gamut.
  static Color readable(Color base, Color background, {double target = 4.5}) {
    final luminance = background.computeLuminance();
    double ratio(Color color) => _ratio(color.computeLuminance(), luminance);
    if (ratio(base) >= target) return base;
    const white = Color(0xffffffff);
    const black = Color(0xff000000);
    final whiteRatio = ratio(white);
    final blackRatio = ratio(black);
    final useWhite = whiteRatio > blackRatio;
    final endpoint = useWhite ? white : black;
    if ((useWhite ? whiteRatio : blackRatio) <= target) return endpoint;
    final (l: l, c: c, h: h) = toOklch(base);
    var result = endpoint;
    var low = 0.0;
    var high = 1.0;
    for (var i = 0; i < 12; i++) {
      final mid = (low + high) / 2;
      final color = fromOklch((
        l: lerpDouble(l, useWhite ? 1 : 0, mid)!,
        c: c,
        h: h,
      ));
      if (ratio(color) >= target) {
        result = color;
        high = mid;
      } else {
        low = mid;
      }
    }
    return result;
  }
}
