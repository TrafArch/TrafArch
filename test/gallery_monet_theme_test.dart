import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:transit_card_analyzer/gallery/gallery_chart_palette.dart';
import 'package:transit_card_analyzer/gallery/gallery_color_engine.dart';
import 'package:transit_card_analyzer/gallery/gallery_color_space.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

void main() {
  const presets = [
    ('blue', '靛蓝', 0xff4e7098),
    ('teal', '青绿', 0xff568276),
    ('violet', '藤紫', 0xff806c98),
    ('rose', '蔷薇', 0xffa96878),
    ('amber', '麦金', 0xffa18450),
    ('mist', '雾灰', 0xff687887),
  ];

  test('stored preset IDs and seeds still resolve', () {
    expect(
      GalleryThemeSpec.values.map((p) => (p.id, p.name, p.seed.toARGB32())),
      presets,
    );
    expect(GalleryThemeSpec.byId('unknown'), GalleryThemeSpec.indigo);
  });

  test('contrast search measures its fixed background only once', () {
    var reads = 0;
    final background = _ChartSurface(0xffeeeeee, () => reads++);
    final adjusted = GalleryColorSpace.readable(
      const Color(0xffddccbb),
      background,
      target: 7,
    );
    expect(reads, 1);
    expect(
      GalleryColorSpace.contrast(adjusted, background),
      greaterThanOrEqualTo(7),
    );
  });

  test(
    'derived roles match Material tone lookups for saturated and grey seeds',
    () {
      for (final source in [const Color(0xffff00ff), const Color(0xff808080)]) {
        final seed = GalleryColorSpace.toHct(source);
        final chroma = seed.chroma < 5 ? 0.0 : seed.chroma;
        final primary = TonalPalette.of(seed.hue, chroma);
        final secondary = TonalPalette.of(seed.hue, chroma * .55);
        final tertiary = TonalPalette.of((seed.hue + 60) % 360, chroma * .70);
        for (final dark in [false, true]) {
          for (final highContrast in [false, true]) {
            final scheme = GalleryTokens.forPalette(
              'blue',
              dark: dark,
              highContrast: highContrast,
              monetSeed: source,
            ).scheme;
            final tone = dark
                ? (highContrast ? 86 : 80)
                : (highContrast ? 32 : 40);
            if (!dark) expect(scheme.primary, Color(primary.get(tone)));
            expect(scheme.secondary, Color(secondary.get(tone)));
            expect(scheme.tertiary, Color(tertiary.get(tone)));
            expect(scheme.inversePrimary, Color(primary.get(dark ? 38 : 82)));
          }
        }
      }
    },
  );

  test('chart colours are computed once per used surface, even in a tween', () {
    var cardReads = 0;
    var canvasReads = 0;
    GalleryChartPalette palette(Color surface) =>
        GalleryChartPaletteGenerator.generate((
          hue: 28.5,
          chroma: 47.0,
          surface: surface,
          tooltipSurface: Colors.white,
          highContrast: false,
        ));
    final card = _ChartSurface(0xfffefefe, () => cardReads++);
    final canvas = _ChartSurface(0xffeff1fa, () => canvasReads++);
    final start = GalleryTokens(
      scheme: GalleryThemeSpec.indigo.tokens(false).scheme,
      cardChart: palette(card),
      canvasChart: palette(canvas),
    );
    final end = GalleryTokens.forPalette('amber', dark: true);
    final middle = start.lerp(end, .37);
    middle.theme();
    expect(cardReads, 0);
    expect(canvasReads, 0);

    expect(middle.cardChart.categorical, hasLength(3));
    expect(cardReads, greaterThan(0));
    expect(canvasReads, 0);
    final afterFirstUse = cardReads;
    expect(palette(card), same(start.cardChart));
    expect(middle.cardChart.sequential, hasLength(5));
    expect(cardReads, afterFirstUse);
    expect(
      middle.canvasChart.surface,
      GalleryColorSpace.lerp(canvas, end.canvas, .37),
    );
    expect(canvasReads, greaterThan(0));
  });

  final sources = [
    for (final preset in GalleryThemeSpec.values)
      (preset.id, preset, null as GalleryMonetColors?),
    for (final seed in [
      const Color(0xff1e88e5),
      const Color(0xff2e7d32),
      const Color(0xff7b1fa2),
      const Color(0xffd32f2f),
      const Color(0xfffbc02d),
      const Color(0xff101010),
      const Color(0xfffafafa),
      const Color(0xff808080),
    ])
      (
        'Monet ${seed.toARGB32()}',
        GalleryThemeSpec.indigo,
        (primary: seed, secondary: null as Color?, tertiary: null as Color?),
      ),
  ];

  for (final (name, preset, monet) in sources) {
    test('$name has accessible surfaces and charts in both modes', () {
      for (final dark in [false, true]) {
        for (final highContrast in [false, true]) {
          final result = GalleryColorEngine.generate(
            preset,
            monet: monet,
            dark: dark,
            highContrast: highContrast,
          );
          expect(
            identical(
              result.roles,
              GalleryColorEngine.generate(
                preset,
                monet: monet,
                dark: dark,
                highContrast: highContrast,
              ).roles,
            ),
            isTrue,
          );
          final roles = result.roles;
          final tokens = GalleryTokens.forPalette(
            preset.id,
            monet: monet,
            dark: dark,
            highContrast: highContrast,
          );
          expect(tokens.cardChart, same(result.cardChart));
          expect(tokens.canvasChart, same(result.canvasChart));
          expect(tokens.cardChart.surface, roles.surface);
          expect(tokens.canvasChart.surface, roles.canvas);
          final canvas = GalleryColorSpace.toOklch(roles.canvas);
          final surface = GalleryColorSpace.toOklch(roles.surface);
          if (dark) {
            expect(canvas.l, closeTo(.19, .00001));
            expect(canvas.c, lessThanOrEqualTo(.01501));
            expect(surface.l, closeTo(.23, .00001));
            expect(surface.c, lessThanOrEqualTo(.01801));
            expect(roles.surfaceElevated, roles.surface);
            expect(roles.textSurface, roles.surfaceContainerHigh);
            expect(
              roles.surfaceContainerLow,
              Color.lerp(roles.surface, roles.surfaceContainer, .25),
            );
            for (final (color, lightness, maxChroma) in [
              (roles.surfaceContainer, .26, .020),
              (roles.surfaceContainerHigh, .30, .022),
              (roles.outlineSoft, .355, .014),
              (roles.outline, .40, .018),
              (roles.outlineStrong, highContrast ? .76 : .48, .020),
              (roles.primaryContainer, .30, .05),
            ]) {
              final value = GalleryColorSpace.toOklch(color);
              expect(value.l, closeTo(lightness, .00001));
              expect(value.c, lessThanOrEqualTo(maxChroma + .00001));
            }
            expect(roles.onSurface, const Color(0xffeef2f6));
            expect(roles.onPrimary, const Color(0xff18212b));
            if (!highContrast) {
              expect(roles.onSurfaceVariant, const Color(0xffb1bcc7));
              expect(
                GalleryColorSpace.toOklch(roles.primary).l,
                closeTo(.72, .00001),
              );
            }
          } else {
            expect(canvas.l, inInclusiveRange(.965, .985));
            expect(canvas.c, lessThanOrEqualTo(.01801));
            if (monet == null) expect(canvas.c, greaterThanOrEqualTo(.00799));
            expect(roles.surface, Colors.white);
          }
          final textTarget = highContrast ? 7.0 : 4.5;
          for (final bg in [
            roles.canvas,
            roles.surface,
            roles.surfaceContainerLow,
            roles.surfaceContainer,
            roles.surfaceContainerHigh,
            roles.surfaceElevated,
          ]) {
            for (final fg in [
              roles.onSurface,
              roles.onSurfaceVariant,
              if (dark) roles.primary,
              result.success,
              result.warning,
              result.info,
              roles.scheme.error,
            ]) {
              expect(
                GalleryColorSpace.contrast(fg, bg),
                greaterThanOrEqualTo(textTarget),
              );
            }
          }
          expect(
            GalleryColorSpace.contrast(roles.onPrimary, roles.primary),
            greaterThanOrEqualTo(textTarget),
          );
          expect(
            GalleryColorSpace.contrast(
              roles.onPrimaryContainer,
              roles.primaryContainer,
            ),
            greaterThanOrEqualTo(textTarget),
          );
          for (final palette in [result.cardChart, result.canvasChart]) {
            expect(
              palette.categorical.toSet(),
              hasLength(GalleryChartCategory.values.length),
            );
            expect(
              palette.category(GalleryChartCategory.other),
              palette.categorical.last,
            );
            expect(palette.diverging.toSet(), hasLength(3));
            expect(palette.sequential.toSet(), hasLength(5));
            for (final colors in [
              palette.categorical,
              palette.sequential,
              palette.diverging,
            ]) {
              for (final color in colors) {
                expect(
                  GalleryColorSpace.contrast(color, palette.surface),
                  greaterThanOrEqualTo(highContrast ? 4.5 : 3),
                );
              }
            }
            for (final fraction in [0.0, .13, .5, .79, 1.0]) {
              expect(
                GalleryColorSpace.contrast(
                  palette.sequence(fraction),
                  palette.surface,
                ),
                greaterThanOrEqualTo(highContrast ? 4.5 : 3),
              );
            }
            expect(
              GalleryColorSpace.contrast(palette.label, palette.surface),
              greaterThanOrEqualTo(textTarget),
            );
            expect(
              GalleryColorSpace.contrast(
                palette.tooltipText,
                palette.tooltipSurface,
              ),
              greaterThanOrEqualTo(textTarget),
            );
          }
        }
      }
    });
  }

  test('1.4 keeps the 1.1 dark gold palette without re-toning the seed', () {
    final t = GalleryTokens.forPalette(
      'blue',
      dark: true,
      monetSeed: const Color(0xfffbc02d),
    );
    // Reference sRGB values from the 1.1 OKLCH equations, not HCT tone 65.
    expect(t.canvas.toARGB32(), 0xff16130d);
    expect(t.surface.toARGB32(), 0xff201c16);
    expect(t.inputContainer.toARGB32(), 0xff282319);
    expect(t.surfaceContainerHigh.toARGB32(), 0xff332d21);
    expect(t.action.toARGB32(), 0xffbfa062);
    expect(t.tone.toARGB32(), 0xff392b0c);
    expect(t.onTone.toARGB32(), 0xffebc983);
    expect(t.mutedText.toARGB32(), 0xff8995a1);
    expect(t.disabledText.toARGB32(), 0xff697582);
    expect(t.cardChart.tooltipSurface, t.surface);
    expect(t.canvasChart.tooltipSurface, t.surface);
  });

  test('near-neutral seeds do not get a minimum dark tint', () {
    final t = GalleryTokens.forPalette(
      'blue',
      dark: true,
      monetSeed: const Color(0xff80817f),
    );
    for (final color in [
      t.canvas,
      t.surface,
      t.surface2,
      t.surfaceContainerHigh,
      t.outline,
      t.action,
      t.tone,
      t.onTone,
    ]) {
      expect(GalleryColorSpace.toOklch(color).c, lessThan(.00001));
    }
  });

  test('available Monet accents affect only the corresponding tonal roles', () {
    const seed = Color(0xff806c98);
    final fallback = GalleryTokens.forPalette(
      'blue',
      dark: false,
      monetSeed: seed,
    );
    final accents = GalleryTokens.forPalette(
      'blue',
      dark: false,
      monet: (
        primary: seed,
        secondary: const Color(0xff347864),
        tertiary: const Color(0xff9a6a25),
      ),
    );
    expect(accents.action, fallback.action);
    expect(accents.secondary, isNot(fallback.secondary));
    expect(accents.accent, isNot(fallback.accent));
    expect(accents.cardChart, same(fallback.cardChart));
    expect(accents.dynamic, isTrue);
    expect(GalleryTokens.forPalette('blue', dark: false).dynamic, isFalse);
    expect(
      galleryMonetColors(
        TonalPalette.of(284, 42),
        TonalPalette.of(152, 24),
        TonalPalette.of(78, 49),
      )!.secondary,
      Color(TonalPalette.of(152, 24).get(40)),
    );
  });

  test(
    'chart palette adapts to its surface independent of theme brightness',
    () {
      final light = GalleryColorEngine.generate(
        GalleryThemeSpec.indigo,
        dark: false,
      );
      final dark = GalleryColorEngine.generate(
        GalleryThemeSpec.indigo,
        dark: true,
      );
      final alternate = GalleryChartPaletteGenerator.generate((
        hue: light.chartContext.hue,
        chroma: light.chartContext.chroma,
        surface: dark.canvasChart.surface,
        tooltipSurface: light.chartContext.tooltipSurface,
        highContrast: light.chartContext.highContrast,
      ));
      expect(alternate.categorical, isNot(light.cardChart.categorical));
      expect(alternate.categorical, dark.canvasChart.categorical);
    },
  );

  test('OKLCH gamut mapping holds hue and lightness', () {
    final mapped = GalleryColorSpace.fromOklch((l: .70, c: .8, h: 150));
    final measured = GalleryColorSpace.toOklch(mapped);
    expect(measured.l, closeTo(.70, .0001));
    expect(measured.h, closeTo(150, .001));
    expect(measured.c, lessThan(.8));
    final precise = GalleryColorSpace.toOklch(const Color(0xff4e7098));
    expect(GalleryColorSpace.fromOklch(precise).toARGB32(), 0xff4e7098);
  });
}

class _ChartSurface extends Color {
  const _ChartSurface(super.value, this.onRead);

  final VoidCallback onRead;

  @override
  double computeLuminance() {
    onRead();
    return super.computeLuminance();
  }
}
