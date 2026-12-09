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
          final canvas = GalleryColorSpace.toOklch(roles.canvas);
          final surface = GalleryColorSpace.toOklch(roles.surface);
          if (dark) {
            expect(canvas.l, inInclusiveRange(.10, .15));
            expect(canvas.c, lessThan(.008));
            expect(surface.l, greaterThan(canvas.l));
            if (monet == null) expect(surface.c, greaterThan(canvas.c));
            expect(
              roles.surfaceElevated.computeLuminance(),
              greaterThan(roles.surfaceContainerHigh.computeLuminance()),
            );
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
