import 'dart:math' as math;
import 'dart:ui' show ColorSpace;

import 'package:flutter/material.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

import 'gallery_chart_palette.dart';
import 'gallery_color_space.dart';

typedef GalleryMonetColors = ({
  Color primary,
  Color? secondary,
  Color? tertiary,
});

/// Adapt the tones actually supplied by Android. A missing accent is generated
/// from primary by the engine. An unavailable primary uses the Indigo fallback.
GalleryMonetColors? galleryMonetColors(
  TonalPalette primary,
  TonalPalette secondary,
  TonalPalette tertiary,
) {
  final palettes = [primary, secondary, tertiary];
  return _monetAnchors((band, tone) => palettes[band].get(tone));
}

/// Android dynamic_color 1.9.x supplies three accents then two neutrals in
/// Material's common tone order. Keep the original ARGB values. Deriving five
/// HCT key colours and an error palette is unnecessary for these anchors.
GalleryMonetColors? galleryMonetColorsFromList(List<int> colors) {
  const tones = TonalPalette.commonTones;
  if (colors.length != 5 * tones.length) return null;
  return _monetAnchors((band, tone) {
    final index = tones.indexOf(tone);
    return index < 0 ? 0 : colors[band * tones.length + index];
  });
}

GalleryMonetColors? _monetAnchors(int Function(int band, int tone) read) {
  Color? anchor(int band) {
    for (final tone in const [40, 80, 60, 30, 50, 70]) {
      final argb = read(band, tone);
      if ((argb & 0xff000000) == 0xff000000) return Color(argb);
    }
    return null;
  }

  final seed = anchor(0);
  return seed == null
      ? null
      : (primary: seed, secondary: anchor(1), tertiary: anchor(2));
}

/// Round-trip the resolved wallpaper palette through the settings store.
String encodeGalleryMonetColors(GalleryMonetColors colors) => [
  colors.primary.toARGB32().toRadixString(16),
  colors.secondary?.toARGB32().toRadixString(16) ?? '',
  colors.tertiary?.toARGB32().toRadixString(16) ?? '',
].join(',');

GalleryMonetColors? decodeGalleryMonetColors(String? value) {
  if (value == null || value.isEmpty) return null;
  final parts = value.split(',');
  if (parts.length != 3) return null;
  Color? parse(String text) {
    if (text.isEmpty) return null;
    final argb = int.tryParse(text, radix: 16);
    // Older entries without alpha would render fully transparent surfaces.
    return argb == null || (argb & 0xff000000) != 0xff000000
        ? null
        : Color(argb);
  }

  final primary = parse(parts[0]);
  if (primary == null) return null;
  return (
    primary: primary,
    secondary: parse(parts[1]),
    tertiary: parse(parts[2]),
  );
}

typedef _ThemeKey = ({
  String id,
  Color sourceSeed,
  GalleryMonetColors? monet,
  Brightness brightness,
  bool highContrast,
  int version,
  ColorSpace gamut,
});

class _ThemeColorContext {
  _ThemeColorContext(this.key) : seed = GalleryColorSpace.toHct(key.sourceSeed);

  final _ThemeKey key;
  final Hct seed;
  bool get highContrast => key.highContrast;
  double get chroma => seed.chroma < 5 ? 0 : seed.chroma;
}

/// Gallery only needs fixed tones. TonalPalette.of also searches for a key
/// colour, which none of these roles use. Keep the original hue and chroma
/// until HCT maps each requested tone into sRGB.
class _Tones {
  _Tones(this.hue, this.chroma);

  factory _Tones.fromColor(Color color) {
    final seed = GalleryColorSpace.toHct(color);
    return _Tones(seed.hue, seed.chroma);
  }

  final double hue, chroma;
  final _cache = <int, Color>{};

  Color at(int tone) => _cache[tone] ??= GalleryColorSpace.fromHct(
    Hct.from(hue, chroma, tone.toDouble()),
  );
}

class _HctPalette {
  _HctPalette(_ThemeColorContext context)
    : primary = _Tones(context.seed.hue, context.chroma),
      secondary = _accent(
        context.key.monet?.secondary,
        context.seed.hue,
        context.chroma * .55,
      ),
      tertiary = _accent(
        context.key.monet?.tertiary,
        context.seed.hue + 60,
        context.chroma * .70,
      ),
      neutral = _Tones(context.seed.hue, math.min(4, context.chroma * .14)),
      neutralVariant = _Tones(
        context.seed.hue,
        math.min(9, context.chroma * .30),
      );

  final _Tones primary, secondary, tertiary, neutral, neutralVariant;
  static final error = _Tones.fromColor(GallerySemantic.error);

  static _Tones _accent(Color? source, double hue, double chroma) =>
      source == null ? _Tones(hue % 360, chroma) : _Tones.fromColor(source);
}

typedef _AccentColors = ({
  Color fill,
  Color onFill,
  Color container,
  Color onContainer,
});

typedef _SurfaceColors = ({
  Color canvas,
  Color surface,
  Color low,
  Color container,
  Color high,
  Color elevated,
  Color outlineSoft,
  Color outline,
  Color outlineStrong,
});

/// Gallery surfaces and Material roles are generated together. The adapter at
/// the UI boundary keeps the existing component vocabulary for these roles.
@immutable
class GallerySchemeTokens {
  const GallerySchemeTokens(this.scheme, this.canvas, this.outline);

  factory GallerySchemeTokens.fromScheme(ColorScheme scheme) =>
      GallerySchemeTokens(
        scheme,
        scheme.surfaceContainerLowest,
        scheme.outline,
      );

  final ColorScheme scheme;
  final Color canvas, outline;

  Color get surface => scheme.surface;
  Color get surfaceContainerLow => scheme.surfaceContainerLow;
  Color get surfaceContainer => scheme.surfaceContainer;
  Color get surfaceContainerHigh => scheme.surfaceContainerHigh;
  Color get surfaceElevated => scheme.surfaceBright;
  Color get textSurface =>
      _textSurface(canvas, surfaceContainerHigh, surfaceElevated);
  Color get outlineSoft => scheme.outlineVariant;
  Color get outlineStrong => scheme.outline;
  Color get primary => scheme.primary;
  Color get onPrimary => scheme.onPrimary;
  Color get primaryContainer => scheme.primaryContainer;
  Color get onPrimaryContainer => scheme.onPrimaryContainer;
  Color get onSurface => scheme.onSurface;
  Color get onSurfaceVariant => scheme.onSurfaceVariant;

  @override
  bool operator ==(Object other) =>
      other is GallerySchemeTokens &&
      scheme == other.scheme &&
      canvas == other.canvas &&
      outline == other.outline;

  @override
  int get hashCode => Object.hash(scheme, canvas, outline);

  static GallerySchemeTokens lerp(
    GallerySchemeTokens a,
    GallerySchemeTokens b,
    double t,
  ) {
    Color color(Color a, Color b) => GalleryColorSpace.lerp(a, b, t);
    final x = a.scheme;
    final y = b.scheme;
    final canvas = color(a.canvas, b.canvas);
    final surface = color(x.surface, y.surface);
    final high = color(x.surfaceContainerHigh, y.surfaceContainerHigh);
    final elevated = color(x.surfaceBright, y.surfaceBright);
    final primary = color(x.primary, y.primary);
    final secondary = color(x.secondary, y.secondary);
    final tertiary = color(x.tertiary, y.tertiary);
    final primaryContainer = color(x.primaryContainer, y.primaryContainer);
    final secondaryContainer = color(
      x.secondaryContainer,
      y.secondaryContainer,
    );
    final tertiaryContainer = color(x.tertiaryContainer, y.tertiaryContainer);
    final error = color(x.error, y.error);
    final errorContainer = color(x.errorContainer, y.errorContainer);
    final foregroundSurface = _textSurface(canvas, high, elevated);
    Color on(Color a, Color b, Color background) =>
        GalleryColorSpace.readable(color(a, b), background);

    return GallerySchemeTokens(
      ColorScheme.lerp(x, y, t).copyWith(
        primary: primary,
        onPrimary: on(x.onPrimary, y.onPrimary, primary),
        primaryContainer: primaryContainer,
        onPrimaryContainer: on(
          x.onPrimaryContainer,
          y.onPrimaryContainer,
          primaryContainer,
        ),
        secondary: secondary,
        onSecondary: on(x.onSecondary, y.onSecondary, secondary),
        secondaryContainer: secondaryContainer,
        onSecondaryContainer: on(
          x.onSecondaryContainer,
          y.onSecondaryContainer,
          secondaryContainer,
        ),
        tertiary: tertiary,
        onTertiary: on(x.onTertiary, y.onTertiary, tertiary),
        tertiaryContainer: tertiaryContainer,
        onTertiaryContainer: on(
          x.onTertiaryContainer,
          y.onTertiaryContainer,
          tertiaryContainer,
        ),
        error: error,
        onError: on(x.onError, y.onError, error),
        errorContainer: errorContainer,
        onErrorContainer: on(
          x.onErrorContainer,
          y.onErrorContainer,
          errorContainer,
        ),
        surface: surface,
        onSurface: on(x.onSurface, y.onSurface, foregroundSurface),
        onSurfaceVariant: on(
          x.onSurfaceVariant,
          y.onSurfaceVariant,
          foregroundSurface,
        ),
        surfaceDim: color(x.surfaceDim, y.surfaceDim),
        surfaceBright: elevated,
        surfaceContainerLowest: canvas,
        surfaceContainerLow: color(
          x.surfaceContainerLow,
          y.surfaceContainerLow,
        ),
        surfaceContainer: color(x.surfaceContainer, y.surfaceContainer),
        surfaceContainerHigh: high,
        surfaceContainerHighest: color(
          x.surfaceContainerHighest,
          y.surfaceContainerHighest,
        ),
        outline: color(x.outline, y.outline),
        outlineVariant: color(x.outlineVariant, y.outlineVariant),
        surfaceTint: primary,
      ),
      canvas,
      color(a.outline, b.outline),
    );
  }
}

/// The darkest light surface / lightest dark surface bounds ordinary text.
Color _textSurface(Color canvas, Color high, Color elevated) {
  final dark = canvas.computeLuminance() < .18;
  final higher = elevated.computeLuminance() > high.computeLuminance();
  return dark == higher ? elevated : high;
}

typedef GalleryGeneratedColors = ({
  GallerySchemeTokens roles,
  Color success,
  Color warning,
  Color info,
  GalleryChartPalette cardChart,
  GalleryChartPalette canvasChart,
  GalleryChartContext chartContext,
});

abstract final class GalleryColorEngine {
  static const _version = 14;
  static final _cache = <_ThemeKey, GalleryGeneratedColors>{};
  static final _success = _Tones.fromColor(GallerySemantic.success);
  static final _warning = _Tones.fromColor(GallerySemantic.warning);
  static final _info = _Tones.fromColor(GallerySemantic.info);

  static OklchColor oklch(Color color) => GalleryColorSpace.toOklch(color);
  static Color readable(Color base, Color surface, {double target = 4.5}) =>
      GalleryColorSpace.readable(base, surface, target: target);

  static GallerySchemeTokens tokens(Color seed, {required bool dark}) =>
      generate(
        GalleryThemeSpec.indigo,
        dark: dark,
        monet: (primary: seed, secondary: null, tertiary: null),
      ).roles;

  static GalleryGeneratedColors generate(
    GalleryThemeSpec preset, {
    required bool dark,
    GalleryMonetColors? monet,
    bool highContrast = false,
  }) {
    final key = (
      id: preset.id,
      sourceSeed: monet?.primary ?? preset.seed,
      monet: monet,
      brightness: dark ? Brightness.dark : Brightness.light,
      highContrast: highContrast,
      version: _version,
      gamut: ColorSpace.sRGB,
    );
    final cached = _cache[key];
    if (cached != null) return cached;

    final context = _ThemeColorContext(key);
    final palette = _HctPalette(context);
    final classic = dark ? _DarkPalette(key.sourceSeed) : null;
    final surfaces =
        classic?.surfaces(highContrast: highContrast) ??
        _lightSurfaces(context, palette);
    final foregroundSurface = _textSurface(
      surfaces.canvas,
      surfaces.high,
      surfaces.elevated,
    );
    final textContrast = highContrast ? 7.0 : 4.5;
    Color foreground(_Tones palette, int value, Color background) =>
        readable(palette.at(value), background, target: textContrast);

    final containerTone = dark ? 29 : 92;
    final onContainerTone = dark ? 92 : 23;
    _AccentColors accent(_Tones palette) {
      final fill = palette.at(
        dark ? (highContrast ? 86 : 80) : (highContrast ? 32 : 40),
      );
      final container = palette.at(containerTone);
      return (
        fill: fill,
        onFill: foreground(palette, dark ? 12 : 100, fill),
        container: container,
        onContainer: foreground(palette, onContainerTone, container),
      );
    }

    final primary =
        classic?.primary(foregroundSurface, textContrast) ??
        accent(palette.primary);
    final secondary = accent(palette.secondary);
    final tertiary = accent(palette.tertiary);
    final errorContainer = _HctPalette.error.at(containerTone);
    Color status(_Tones palette) =>
        foreground(palette, dark ? 77 : 36, foregroundSurface);
    final errorText = status(_HctPalette.error);
    final scheme = ColorScheme(
      brightness: key.brightness,
      primary: primary.fill,
      onPrimary: primary.onFill,
      primaryContainer: primary.container,
      onPrimaryContainer: primary.onContainer,
      secondary: secondary.fill,
      onSecondary: secondary.onFill,
      secondaryContainer: secondary.container,
      onSecondaryContainer: secondary.onContainer,
      tertiary: tertiary.fill,
      onTertiary: tertiary.onFill,
      tertiaryContainer: tertiary.container,
      onTertiaryContainer: tertiary.onContainer,
      error: errorText,
      onError: foreground(_HctPalette.error, dark ? 10 : 100, errorText),
      errorContainer: errorContainer,
      onErrorContainer: foreground(
        _HctPalette.error,
        onContainerTone,
        errorContainer,
      ),
      surface: surfaces.surface,
      onSurface: dark
          ? readable(
              const Color(0xffeef2f6),
              foregroundSurface,
              target: textContrast,
            )
          : foreground(palette.neutral, 17, foregroundSurface),
      onSurfaceVariant: dark
          ? readable(
              const Color(0xffb1bcc7),
              foregroundSurface,
              target: textContrast,
            )
          : foreground(palette.neutralVariant, 40, foregroundSurface),
      surfaceDim: dark ? surfaces.canvas : surfaces.high,
      surfaceBright: surfaces.elevated,
      surfaceContainerLowest: surfaces.canvas,
      surfaceContainerLow: surfaces.low,
      surfaceContainer: surfaces.container,
      surfaceContainerHigh: surfaces.high,
      surfaceContainerHighest: surfaces.high,
      outline: surfaces.outlineStrong,
      outlineVariant: surfaces.outlineSoft,
      inverseSurface: palette.neutral.at(dark ? 90 : 20),
      onInverseSurface: palette.neutral.at(dark ? 15 : 95),
      inversePrimary: palette.primary.at(dark ? 38 : 82),
      surfaceTint: primary.fill,
    );
    final chartContext = (
      hue: context.seed.hue,
      chroma: context.chroma,
      surface: surfaces.surface,
      tooltipSurface: surfaces.elevated,
      highContrast: highContrast,
    );
    final result = (
      roles: GallerySchemeTokens(scheme, surfaces.canvas, surfaces.outline),
      success: status(_success),
      warning: status(_warning),
      info: status(_info),
      cardChart: GalleryChartPaletteGenerator.generate(chartContext),
      canvasChart: GalleryChartPaletteGenerator.generate((
        hue: chartContext.hue,
        chroma: chartContext.chroma,
        surface: surfaces.canvas,
        tooltipSurface: chartContext.tooltipSurface,
        highContrast: highContrast,
      )),
      chartContext: chartContext,
    );
    if (_cache.length >= 48) _cache.remove(_cache.keys.first);
    return _cache[key] = result;
  }

  static _SurfaceColors _lightSurfaces(
    _ThemeColorContext context,
    _HctPalette palette,
  ) {
    final accent = oklch(palette.primary.at(40));
    final neutral = context.chroma == 0;
    Color role(double l, double c) =>
        GalleryColorSpace.fromOklch((l: l, c: neutral ? 0 : c, h: accent.h));
    final tint = (accent.c * .15).clamp(.008, .018);
    return (
      canvas: role(.972, tint),
      surface: Colors.white,
      low: role(.985, tint * .30),
      container: role(.949, tint * .85),
      high: role(.919, tint * 1.20),
      elevated: role(.996, .002),
      outlineSoft: role(.911, tint * .55),
      outline: role(.863, tint * .75),
      outlineStrong: role(context.highContrast ? .50 : .69, tint),
    );
  }
}

/// Monet 1.4 restores the 1.1 dark surfaces and primary from the original
/// wallpaper/preset seed, not a re-toned HCT swatch. Other accents stay HCT.
class _DarkPalette {
  _DarkPalette(Color source) : seed = GalleryColorSpace.toOklch(source);

  final OklchColor seed;

  Color _color(double lightness, double chroma) => GalleryColorSpace.fromOklch((
    l: lightness,
    c: seed.c < .008 ? 0 : chroma,
    h: seed.h,
  ));

  _SurfaceColors surfaces({required bool highContrast}) {
    Color role(double l, double factor, double min, double max) =>
        _color(l, (seed.c * factor).clamp(min, max));
    final surface = role(.23, .08, .008, .018);
    final container = role(.26, .12, .010, .020);
    return (
      canvas: role(.19, .08, .006, .015),
      surface: surface,
      low: Color.lerp(surface, container, .25)!,
      container: container,
      high: role(.30, .14, .010, .022),
      // Dialogs and sheets use the card colour; the scrim separates them.
      elevated: surface,
      outlineSoft: role(.355, .08, .006, .014),
      outline: role(.40, .10, .008, .018),
      outlineStrong: role(highContrast ? .76 : .48, .12, .010, .020),
    );
  }

  _AccentColors primary(Color background, double target) {
    // Primary is also used as text (e.g. Cancel) on dark surfaces.
    final fill = GalleryColorSpace.readable(
      _color(.72, (seed.c * .55).clamp(.035, .10)),
      background,
      target: target,
    );
    final container = _color(.30, math.min(seed.c, .05));
    return (
      fill: fill,
      onFill: GalleryColorSpace.readable(
        const Color(0xff18212b),
        fill,
        target: target,
      ),
      container: container,
      onContainer: GalleryColorSpace.readable(
        _color(.85, seed.c * .60),
        container,
        target: target,
      ),
    );
  }
}

/// Persisted IDs and the approved preset seeds.
@immutable
class GalleryThemeSpec {
  const GalleryThemeSpec(this.id, this.name, this.seed);

  final String id, name;
  final Color seed;

  GallerySchemeTokens tokens(bool dark) =>
      GalleryColorEngine.generate(this, dark: dark).roles;

  static const indigo = GalleryThemeSpec('blue', '靛蓝', Color(0xff4e7098));

  static const values = [
    indigo,
    GalleryThemeSpec('teal', '青绿', Color(0xff568276)),
    GalleryThemeSpec('violet', '藤紫', Color(0xff806c98)),
    GalleryThemeSpec('rose', '蔷薇', Color(0xffa96878)),
    GalleryThemeSpec('amber', '麦金', Color(0xffa18450)),
    GalleryThemeSpec('mist', '雾灰', Color(0xff687887)),
  ];

  static GalleryThemeSpec byId(String id) =>
      values.firstWhere((spec) => spec.id == id, orElse: () => indigo);
}

abstract final class GallerySemantic {
  static const success = Color(0xff347864);
  static const warning = Color(0xff9a6a25);
  static const error = Color(0xffb45353);
  static const info = Color(0xff4f7098);
}
