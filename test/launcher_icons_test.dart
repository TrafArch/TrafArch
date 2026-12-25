import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const root = 'android/app/src/main/res';
  const densities = {
    'mdpi': 48,
    'hdpi': 72,
    'xhdpi': 96,
    'xxhdpi': 144,
    'xxxhdpi': 192,
  };

  for (final entry in densities.entries) {
    test(
      '${entry.key} launcher layers preserve themed cutouts and safe zone',
      () async {
        final layers = <String, ui.Image>{};
        try {
          for (final name in [
            'ic_launcher',
            'ic_launcher_background',
            'ic_launcher_foreground',
            'ic_launcher_monochrome',
          ]) {
            final codec = await ui.instantiateImageCodec(
              File('$root/mipmap-${entry.key}/$name.png').readAsBytesSync(),
            );
            layers[name] = (await codec.getNextFrame()).image;
            codec.dispose();
            final size = name == 'ic_launcher'
                ? entry.value
                : entry.value * 108 ~/ 48;
            expect(layers[name]!.width, size);
            expect(layers[name]!.height, size);
          }
          final foreground = layers['ic_launcher_foreground']!;
          final mono = layers['ic_launcher_monochrome']!;
          final fgBytes = (await foreground.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba,
          ))!;
          final monoBytes = (await mono.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba,
          ))!;
          final bgBytes = (await layers['ic_launcher_background']!.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba,
          ))!;
          var opaque = 0;
          final size = mono.width;
          for (var y = 0; y < size; y++) {
            for (var x = 0; x < size; x++) {
              final offset = (y * size + x) * 4;
              final alpha = monoBytes.getUint8(offset + 3);
              expect(alpha, fgBytes.getUint8(offset + 3));
              expect(bgBytes.getUint8(offset + 3), 255);
              if (alpha > 128) {
                opaque++;
                final radius = math.sqrt(
                  math.pow(x + 0.5 - size / 2, 2) +
                      math.pow(y + 0.5 - size / 2, 2),
                );
                expect(radius * 108 / size, lessThanOrEqualTo(33));
                for (var channel = 0; channel < 3; channel++) {
                  expect(monoBytes.getUint8(offset + channel), greaterThanOrEqualTo(250));
                }
              }
            }
          }
          expect(opaque / (size * size), inExclusiveRange(0.05, 0.25));
          for (final point in [
            (0.50, 0.36),
            (0.38, 0.42),
            (0.42, 0.50),
            (0.0, 0.0),
          ]) {
            final offset =
                ((size * point.$2).floor() * size + (size * point.$1).floor()) *
                4;
            expect(monoBytes.getUint8(offset + 3), 0);
          }
        } finally {
          for (final image in layers.values) {
            image.dispose();
          }
        }
      },
    );
  }

  test('night launcher layers reuse the light geometry with the dark palette', () async {
    const darkBackground = [89, 21, 29];
    const darkGold = [255, 216, 138];
    const darkLantern = [255, 99, 86];
    const lightBackground = [198, 40, 46];
    const lightForegroundColor = [255, 227, 160];
    for (final entry in densities.entries) {
      final size = entry.value * 108 ~/ 48;
      final lightPath = '$root/mipmap-${entry.key}';
      final nightPath = '$root/mipmap-night-${entry.key}';
      final layers = <String, ui.Image>{};
      try {
        for (final name in ['ic_launcher_background', 'ic_launcher_foreground']) {
          for (final (path, key) in [
            (lightPath, 'light_$name'),
            (nightPath, 'night_$name'),
          ]) {
            final codec = await ui.instantiateImageCodec(
              File('$path/$name.png').readAsBytesSync(),
            );
            layers[key] = (await codec.getNextFrame()).image;
            codec.dispose();
            expect(layers[key]!.width, size);
            expect(layers[key]!.height, size);
          }
        }
        final lightBackgroundBytes = (await layers['light_ic_launcher_background']!
            .toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
        final nightBackground = (await layers['night_ic_launcher_background']!
            .toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
        final nightForeground = (await layers['night_ic_launcher_foreground']!
            .toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
        final lightForeground = (await layers['light_ic_launcher_foreground']!
            .toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
        var sawGold = false;
        var sawLantern = false;
        for (var offset = 0; offset < size * size * 4; offset += 4) {
          expect(lightBackgroundBytes.getUint8(offset + 3), 255);
          expect(nightBackground.getUint8(offset + 3), 255);
          for (var channel = 0; channel < 3; channel++) {
            expect(
              lightBackgroundBytes.getUint8(offset + channel),
              lightBackground[channel],
            );
            expect(
              nightBackground.getUint8(offset + channel),
              darkBackground[channel],
            );
          }
          final alpha = lightForeground.getUint8(offset + 3);
          expect(nightForeground.getUint8(offset + 3), alpha);
          if (alpha == 0) continue;
          if (alpha < 255) continue;
          for (var channel = 0; channel < 3; channel++) {
            expect(
              lightForeground.getUint8(offset + channel),
              lightForegroundColor[channel],
            );
          }
          final nightRgb = [
            nightForeground.getUint8(offset),
            nightForeground.getUint8(offset + 1),
            nightForeground.getUint8(offset + 2),
          ];
          final isGold = nightRgb[0] == darkGold[0] &&
              nightRgb[1] == darkGold[1] &&
              nightRgb[2] == darkGold[2];
          final isLantern = nightRgb[0] == darkLantern[0] &&
              nightRgb[1] == darkLantern[1] &&
              nightRgb[2] == darkLantern[2];
          expect(isGold || isLantern, isTrue);
          sawGold = sawGold || isGold;
          sawLantern = sawLantern || isLantern;
        }
        expect(sawGold, isTrue);
        expect(sawLantern, isTrue);
      } finally {
        for (final image in layers.values) {
          image.dispose();
        }
      }
    }
  });

  test('both adaptive entries expose the monochrome layer', () {
    for (final name in ['ic_launcher', 'ic_launcher_round']) {
      final xml = File('$root/mipmap-anydpi/$name.xml').readAsStringSync();
      expect(
        xml,
        contains(
          '<background android:drawable="@mipmap/ic_launcher_background"',
        ),
      );
      expect(
        xml,
        contains(
          '<foreground android:drawable="@mipmap/ic_launcher_foreground"',
        ),
      );
      expect(
        xml,
        contains(
          '<monochrome android:drawable="@mipmap/ic_launcher_monochrome"',
        ),
      );
    }
  });

  test('Android 12 开屏的日夜图标和过渡背景都引用系统配色', () {
    final icon = File('$root/drawable-v31/launch_icon.xml').readAsStringSync();
    expect(icon, contains('android:src="@mipmap/ic_launcher_monochrome"'));
    expect(icon, contains('android:tint="@color/launch_foreground"'));
    for (final (folder, accent, neutral) in [
      ('values-v31', 600, 10),
      ('values-night-v31', 200, 900),
    ]) {
      final xml = File('$root/$folder/styles.xml').readAsStringSync();
      expect(
        xml,
        contains(
          'name="launch_foreground">@android:color/system_accent1_$accent<',
        ),
      );
      expect(
        xml,
        contains(
          'name="launch_canvas">@android:color/system_neutral1_$neutral<',
        ),
      );
      expect(
        xml,
        contains(
          'android:windowSplashScreenAnimatedIcon">@drawable/launch_icon<',
        ),
      );
      expect(
        xml,
        contains('android:windowSplashScreenBackground">@color/launch_canvas<'),
      );
      expect(xml, contains('android:windowBackground">@color/launch_canvas<'));
    }
  });

  test('in-app branding uses the new palette', () async {
    final codec = await ui.instantiateImageCodec(
      File('assets/icon/app_icon.png').readAsBytesSync(),
    );
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    try {
      expect(image.width, 512);
      expect(image.height, 512);
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      ))!;
      expect(
        [for (var i = 0; i < 4; i++) bytes.getUint8(i)],
        [198, 40, 46, 255],
      );
    } finally {
      image.dispose();
    }
  });
}
