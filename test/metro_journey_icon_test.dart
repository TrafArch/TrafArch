import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/trips/journey_transport_icon.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';

final _cities = Map<String, String>.from(
  jsonDecode(File('dev/gallery/metro_logo_seed.json').readAsStringSync())
      as Map,
);

Uint8List _logo(String name) =>
    File('assets/metro/metro_logo_$name.svg').readAsBytesSync();

void main() {
  testWidgets(
    'custom badge size and fallback are used before a logo is downloaded',
    (tester) async {
      await tester.pumpWidget(
        DefaultAssetBundle(
          bundle: _MissingBundle(),
          child: const MaterialApp(
            home: Scaffold(
              body: Center(
                child: JourneyTransportIcon(
                  mode: TripModeFilter.rail,
                  cityLabel: '上海',
                  isCrossCity: false,
                  size: 23,
                  fallbackIcon: Icons.train_outlined,
                  fallbackColor: Colors.teal,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final fallback = find.byIcon(Icons.train_outlined);
      expect(fallback, findsOneWidget);
      expect(tester.widget<Icon>(fallback).color, Colors.teal);
      expect(tester.widget<Icon>(fallback).size, 23);
      expect(find.byType(SvgPicture), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets('$brightness theme leaves SVG surroundings transparent', (
      tester,
    ) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: key,
                child: SvgPicture.memory(
                  _logo(_cities['北京']!),
                  width: 21,
                  height: 21,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final pixels = await tester.runAsync(() async {
        final image =
            await (key.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!.buffer.asUint8List();
          var transparent = 0;
          var painted = 0;
          var white = 0;
          for (var index = 0; index < data.length; index += 4) {
            if (data[index + 3] == 0) transparent++;
            if (data[index + 3] > 128) painted++;
            if (data[index] > 200 &&
                data[index + 1] > 200 &&
                data[index + 2] > 200 &&
                data[index + 3] > 200) {
              white++;
            }
          }
          return (transparent: transparent, painted: painted, white: white);
        } finally {
          image.dispose();
        }
      });
      expect(pixels!.transparent, greaterThan(100));
      expect(pixels.painted, greaterThan(20));
      expect(pixels.white, 0);
      expect(
        tester.widget<SvgPicture>(find.byType(SvgPicture)).colorFilter,
        isNull,
      );
    });
  }

  test('all supplied SVGs decode and render nonempty colored pixels', () async {
    for (final city in _cities.entries) {
      final picture = await vg.loadPicture(
        SvgBytesLoader(_logo(city.value)),
        null,
      );
      final image = await picture.picture.toImage(100, 100);
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
      var colored = 0;
      for (var index = 0; index < pixels.length; index += 4) {
        if (pixels[index + 3] > 128 &&
            (pixels[index] != pixels[index + 1] ||
                pixels[index + 1] != pixels[index + 2])) {
          colored++;
        }
      }
      expect(colored, greaterThan(10), reason: city.key);
      image.dispose();
      picture.picture.dispose();
    }
  });

  testWidgets('logo contact sheet renders in both themes', (tester) async {
    final output = Platform.environment['TRAFARCH_METRO_PREVIEW_DIR'];
    final fontPath = Platform.environment['TRAFARCH_METRO_PREVIEW_FONT'];
    String? font;
    if (output != null && fontPath != null) {
      font = 'MetroPreview';
      await (FontLoader(font)..addFont(
            Future.value(
              ByteData.sublistView(File(fontPath).readAsBytesSync()),
            ),
          ))
          .load();
    }
    tester.view.physicalSize = const Size(900, 1320);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: boundary,
          child: Column(
            children: [
              for (final brightness in Brightness.values)
                Theme(
                  data: ThemeData(brightness: brightness, fontFamily: font),
                  child: Builder(
                    builder: (context) => ColoredBox(
                      color: Theme.of(context).colorScheme.surface,
                      child: SizedBox(
                        height: 660,
                        child: GridView.count(
                          crossAxisCount: 9,
                          childAspectRatio: 1.1,
                          physics: const NeverScrollableScrollPhysics(),
                          padding: const EdgeInsets.all(12),
                          children: [
                            for (final city in _cities.entries)
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  SvgPicture.memory(
                                    _logo(city.value),
                                    width: 36,
                                    height: 36,
                                  ),
                                  Text(
                                    city.key,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    if (output != null) {
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        try {
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$output/metro-logo-preview.png')
              .writeAsBytes(png!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
    }
  });
}

class _MissingBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) =>
      Future.error(StateError('synthetic missing SVG'));
}
