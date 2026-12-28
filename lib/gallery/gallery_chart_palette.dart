import 'dart:math' as math;
import 'dart:ui';

import 'package:material_color_utilities/material_color_utilities.dart';

import 'gallery_color_space.dart';

/// The registry order is independent of amounts, filters and chart ordering.
enum GalleryChartCategory {
  railTransit(0),
  publicTransit(-55),
  other(160);

  const GalleryChartCategory(this.hueOffset);
  final double hueOffset;
}

typedef GalleryChartContext = ({
  double hue,
  double chroma,
  Color surface,
  Color tooltipSurface,
  bool highContrast,
});

typedef _ChartColors = ({
  List<Color> categorical,
  List<Color> sequential,
  List<Color> diverging,
  Color surface,
  Color axis,
  Color grid,
  Color label,
  Color track,
  Color tooltipSurface,
  Color tooltipText,
});

class GalleryChartPalette {
  GalleryChartPalette._(this._resolve);

  // Themes carry both palettes, but most screens never paint a chart.
  // Resolve the requested surface once, including on intermediate frames.
  final _ChartColors Function() _resolve;
  late final _ChartColors _colors = _resolve();

  List<Color> get categorical => _colors.categorical;
  List<Color> get sequential => _colors.sequential;
  List<Color> get diverging => _colors.diverging;
  Color get surface => _colors.surface;
  Color get axis => _colors.axis;
  Color get grid => _colors.grid;
  Color get label => _colors.label;
  Color get track => _colors.track;
  Color get tooltipSurface => _colors.tooltipSurface;
  Color get tooltipText => _colors.tooltipText;

  Color category(GalleryChartCategory category) => categorical[category.index];

  Color sequence(double fraction) {
    final position = fraction.clamp(0.0, 1.0) * (sequential.length - 1);
    return GalleryColorSpace.lerp(
      sequential[position.floor()],
      sequential[position.ceil()],
      position % 1,
    );
  }

  static GalleryChartPalette lerp(
    GalleryChartPalette a,
    GalleryChartPalette b,
    double t,
  ) => GalleryChartPalette._(() => _lerp(a, b, t));

  static _ChartColors _lerp(
    GalleryChartPalette a,
    GalleryChartPalette b,
    double t,
  ) {
    final surface = GalleryColorSpace.lerp(a.surface, b.surface, t);
    final tooltip = GalleryColorSpace.lerp(
      a.tooltipSurface,
      b.tooltipSurface,
      t,
    );
    Color foreground(Color a, Color b, Color background, double target) =>
        GalleryColorSpace.readable(
          GalleryColorSpace.lerp(a, b, t),
          background,
          target: target,
        );
    List<Color> series(List<Color> a, List<Color> b) => List.unmodifiable([
      for (var i = 0; i < a.length; i++) foreground(a[i], b[i], surface, 3),
    ]);

    return (
      categorical: series(a.categorical, b.categorical),
      sequential: series(a.sequential, b.sequential),
      diverging: series(a.diverging, b.diverging),
      surface: surface,
      axis: foreground(a.axis, b.axis, surface, 4.5),
      grid: GalleryColorSpace.lerp(a.grid, b.grid, t),
      label: foreground(a.label, b.label, surface, 4.5),
      track: GalleryColorSpace.lerp(a.track, b.track, t),
      tooltipSurface: tooltip,
      tooltipText: foreground(a.tooltipText, b.tooltipText, tooltip, 4.5),
    );
  }
}

abstract final class GalleryChartPaletteGenerator {
  static final _cache = <GalleryChartContext, GalleryChartPalette>{};

  static GalleryChartPalette generate(GalleryChartContext context) {
    final cached = _cache[context];
    if (cached != null) return cached;
    if (_cache.length >= 64) _cache.remove(_cache.keys.first);
    return _cache[context] = GalleryChartPalette._(() => _generate(context));
  }

  static _ChartColors _generate(GalleryChartContext context) {
    final surface = context.surface;
    final darkSurface = surface.computeLuminance() < .18;
    final markContrast = context.highContrast ? 4.5 : 3.0;
    final textContrast = context.highContrast ? 7.0 : 4.5;
    Color hct(double hue, double chroma, double tone) =>
        GalleryColorSpace.fromHct(Hct.from(hue % 360, chroma, tone));
    Color mark(double hue, double chroma, double tone) =>
        GalleryColorSpace.readable(
          hct(hue, chroma, tone),
          surface,
          target: markContrast,
        );

    final hue = context.hue;
    final chroma = context.chroma.clamp(36.0, 58.0);
    final categorical = <Color>[];
    for (final category in GalleryChartCategory.values) {
      final target = hue + category.hueOffset;
      final tone = (darkSurface
          ? [76.0, 66.0, 81.0]
          : [43.0, 52.0, 47.0])[category.index];
      var color = mark(target, chroma, tone);
      if (categorical.any((previous) => _distance(previous, color) < .10)) {
        // Compare the rendered colours after gamut mapping. Try nearby hues
        // in a fixed order so each category owns a stable swatch.
        var distance = categorical
            .map((c) => _distance(c, color))
            .reduce(math.min);
        for (final offset in [-20, 20, -35, 35]) {
          final candidate = mark(target + offset, chroma, tone);
          final separation = categorical
              .map((c) => _distance(c, candidate))
              .reduce(math.min);
          if (separation > distance) {
            color = candidate;
            distance = separation;
          }
          if (distance >= .10) break;
        }
      }
      categorical.add(color);
    }

    final text = darkSurface
        ? const Color(0xffeef2f6)
        : const Color(0xff202a35);
    final label = GalleryColorSpace.readable(
      text,
      surface,
      target: textContrast,
    );
    final axis = GalleryColorSpace.readable(
      GalleryColorSpace.lerp(surface, label, .72),
      surface,
      target: textContrast,
    );
    final sequentialTones = darkSurface
        ? (context.highContrast
              ? [58.0, 67.0, 77.0, 87.0, 96.0]
              : [53.0, 62.0, 72.0, 82.0, 93.0])
        : (context.highContrast
              ? [45.0, 37.0, 29.0, 20.0, 12.0]
              : [58.0, 48.0, 38.0, 28.0, 18.0]);
    return (
      categorical: List.unmodifiable(categorical),
      sequential: List.unmodifiable([
        for (final tone in sequentialTones) mark(hue, chroma, tone),
      ]),
      diverging: List.unmodifiable([
        mark(hue + 160, chroma, darkSurface ? 78 : 42),
        mark(hue, 0, darkSurface ? 60 : 54),
        mark(hue, chroma, darkSurface ? 78 : 42),
      ]),
      surface: surface,
      axis: axis,
      grid: GalleryColorSpace.lerp(
        surface,
        axis,
        context.highContrast ? .32 : .18,
      ),
      label: label,
      track: GalleryColorSpace.lerp(surface, axis, .14),
      tooltipSurface: context.tooltipSurface,
      tooltipText: GalleryColorSpace.readable(
        text,
        context.tooltipSurface,
        target: textContrast,
      ),
    );
  }

  /// Euclidean distance in OKLab for realised category colours.
  static double _distance(Color a, Color b) {
    final x = GalleryColorSpace.toOklch(a);
    final y = GalleryColorSpace.toOklch(b);
    final cosine = math.cos((x.h - y.h) * math.pi / 180);
    final dl = x.l - y.l;
    return math.sqrt(dl * dl + x.c * x.c + y.c * y.c - 2 * x.c * y.c * cosine);
  }
}
