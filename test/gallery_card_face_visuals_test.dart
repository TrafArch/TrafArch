import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_design.dart';
import 'package:transit_card_analyzer/gallery/gallery_motion.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

import 'support/gallery_async.dart';

void main() {
  late GalleryController c;
  setUp(() {
    c = GalleryController(
      GalleryData(
        jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
            as GalleryRecord,
      ),
    );
    c.monet = false;
    c.themeMode = ThemeMode.light;
  });
  tearDown(() => c.dispose());

  Future<void> mount(
    WidgetTester tester, {
    bool reduced = false,
    double height = 2400,
  }) async {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(GalleryApp(controller: c));
    await tester.pumpAndSettle();
  }

  GalleryTokens tokensAt(WidgetTester tester, Finder finder) =>
      Theme.of(tester.element(finder)).extension<GalleryTokens>()!;

  Color? textColor(WidgetTester tester, Finder finder) =>
      tester.widget<Text>(finder).style?.color;

  double contrast(Color a, Color b) {
    final la = a.computeLuminance(), lb = b.computeLuminance();
    return (math.max(la, lb) + .05) / (math.min(la, lb) + .05);
  }

  Uint8List faceImage() => File('assets/icon/app_icon.png').readAsBytesSync();

  final scrim = find.byKey(const ValueKey('face-image-scrim'));

  ColoredBox wash(WidgetTester tester, {Finder? onCard}) =>
      tester.widget<ColoredBox>(
        onCard == null ? scrim : find.descendant(of: onCard, matching: scrim),
      );

  // Paint the entire scrim over a solid colour, independently of the glyphs.
  Future<Color Function(int, int)> paintedMask(
    WidgetTester tester,
    Color base,
  ) async {
    final layer = tester.renderObject(scrim);
    final size = tester.getSize(scrim);
    final bytes = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawColor(base, BlendMode.src);
      TestRecordingPaintingContext(canvas).paintChild(layer, Offset.zero);
      final picture = recorder.endRecording();
      final image = await picture.toImage(
        size.width.ceil(),
        size.height.ceil(),
      );
      try {
        return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      } finally {
        image.dispose();
        picture.dispose();
      }
    });
    return (x, y) {
      final offset = (y * size.width.ceil() + x) * 4;
      return Color.fromARGB(
        255,
        bytes!.getUint8(offset),
        bytes.getUint8(offset + 1),
        bytes.getUint8(offset + 2),
      );
    };
  }

  Future<Uint8List> testImage(
    WidgetTester tester,
    Size size,
    void Function(Canvas) draw,
  ) async => (await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    draw(Canvas(recorder));
    final picture = recorder.endRecording();
    final image = await picture.toImage(
      size.width.toInt(),
      size.height.toInt(),
    );
    try {
      return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
          .asUint8List();
    } finally {
      image.dispose();
      picture.dispose();
    }
  }))!;

  testWidgets('wallet balance follows the card tokens in both themes', (
    tester,
  ) async {
    c.navigate(GalleryPage.cards);
    await mount(tester);
    final card = c.savedCards.first;
    final number = find.byKey(ValueKey('wallet-number-${card.id}'));
    final currency = find.byKey(ValueKey('wallet-currency-${card.id}'));
    expect(number, findsOneWidget);
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      c.update(() => c.themeMode = mode);
      await tester.pumpAndSettle();
      final t = tokensAt(tester, number);
      expect(textColor(tester, number), t.cardTextPrimary);
      expect(
        contrast(t.cardTextPrimary, t.cardSurface),
        greaterThanOrEqualTo(4.5),
      );
      if (currency.evaluate().isNotEmpty) {
        expect(textColor(tester, currency), t.cardTextSecondary);
        expect(
          contrast(t.cardTextSecondary, t.cardSurface),
          greaterThanOrEqualTo(4.5),
        );
      }
    }
    // The old dark-on-light face foreground must never leak into dark mode.
    expect(textColor(tester, number), isNot(const Color(0xff18263a)));
  });

  testWidgets('in-flight work survives eviction from the 16-image LRU', (
    tester,
  ) async {
    final bytes = await testImage(tester, const Size(16, 16), (canvas) {
      canvas.drawColor(Colors.white, BlendMode.src);
    });
    // The outer two rows have identical geometry and bytes. Sixteen other
    // identities force eviction before both debounced loads can finish.
    c.cards.clear();
    for (var i = 0; i < 18; i++) {
      c.cards.add(
        GalleryCard.fromJson({
          ...c.data.cards.first,
          'id': 'pressure-$i',
          'saved': true,
        })..image = i == 0 || i == 17 ? bytes : Uint8List.fromList([0, i]),
      );
    }
    final before = debugFaceAnalysisCounts;
    c.navigate(GalleryPage.cards);
    await mount(tester, reduced: true, height: 4200);
    expect(scrim, findsNWidgets(18));
    await pumpUntilGalleryReady(
      tester,
      () =>
          debugFaceAnalysisCounts.samples >= before.samples + 17 &&
          debugFaceAnalysisCounts.viewports > before.viewports,
      'both rows await the same successful viewport analysis',
    );
    final first = find.byKey(const ValueKey('wallet-number-pressure-0'));
    final last = find.byKey(const ValueKey('wallet-number-pressure-17'));
    await pumpUntilGalleryReady(
      tester,
      () => [first, last].every(
        (number) =>
            textColor(tester, number) == GalleryCardFace.imageDarkForeground,
      ),
      'both rows applied the resolved ink',
    );
    expect(debugFaceAnalysisCounts.samples, before.samples + 17);
    expect(debugFaceAnalysisCounts.viewports, before.viewports + 1);
  });

  testWidgets('failed sample can retry on reentry but not every frame', (
    tester,
  ) async {
    final card = c.savedCards.first;
    final invalid = Uint8List.fromList([0, 1, 2, 3]);
    final before = debugFaceAnalysisCounts;
    card.image = invalid;
    c.openCard(card);
    await mount(tester, reduced: true);
    await pumpUntilGalleryReady(
      tester,
      () => debugFaceAnalysisCounts.samples == before.samples + 1,
      'first failed sample',
    );
    for (var i = 0; i < 5; i++) {
      c.update(() {});
      await tester.pump(GalleryMotion.instant);
    }
    expect(debugFaceAnalysisCounts.samples, before.samples + 1);
    c.update(() => card.image = null);
    await tester.pumpAndSettle();
    c.update(() => card.image = invalid);
    await pumpUntilGalleryReady(
      tester,
      () => debugFaceAnalysisCounts.samples == before.samples + 2,
      'a failed sample is not a cached result',
    );
    expect(debugFaceAnalysisCounts.viewports, before.viewports);
    await tester.pumpAndSettle();
  });

  testWidgets(
    'same image reuses analysis across refresh, crop reset and resize',
    (tester) async {
      final card = c.savedCards.first;
      const size = Size(640, 80);
      final white = await testImage(tester, size, (canvas) {
        canvas.drawColor(Colors.white, BlendMode.src);
      });
      final black = await testImage(tester, size, (canvas) {
        canvas.drawColor(Colors.black, BlendMode.src);
      });
      card.image = white;
      card.imageSize = size;
      c.openCard(card);
      final before = debugFaceAnalysisCounts;
      Future<void> check(int samples, int viewports) async {
        final expected = (
          samples: before.samples + samples,
          viewports: before.viewports + viewports,
        );
        await pumpUntilGalleryReady(
          tester,
          () => debugFaceAnalysisCounts == expected,
          'completed sample and viewport work: $expected',
        );
        await tester.pumpAndSettle(GalleryMotion.instant);
        expect(debugFaceAnalysisCounts, expected);
      }

      await mount(tester, reduced: true);
      await check(1, 1);
      for (var i = 0; i < 5; i++) {
        c.update(
          () => c.themeMode = i.isEven ? ThemeMode.dark : ThemeMode.light,
        );
        await tester.pumpAndSettle(GalleryMotion.instant);
      }
      await check(1, 1);
      expect(wash(tester).color.a, closeTo(.20, 1e-5));
      c.update(() => card.detailCrop = const GalleryFaceCrop(scale: 2));
      await check(1, 2);
      c.update(() => card.detailCrop = const GalleryFaceCrop());
      await check(1, 2);
      tester.view.physicalSize = const Size(400, 2400);
      await check(1, 3);
      tester.view.physicalSize = const Size(360, 2400);
      await check(1, 3);
      c.update(() => card.image = black);
      await check(2, 4);
      final title = find.byKey(ValueKey('face-title-${card.id}'));
      expect(textColor(tester, title), GalleryCardFace.imageForeground);
      c.update(() => card.image = white);
      await check(2, 4);
      expect(textColor(tester, title), GalleryCardFace.imageDarkForeground);
    },
  );

  testWidgets('invalid images keep a neutral fallback and an animated wash', (
    tester,
  ) async {
    final card = c.savedCards.first;
    card.image = Uint8List.fromList([0, 1, 2, 3]);
    c.openCard(card);
    await mount(tester);
    expect(wash(tester).color.a, closeTo(.03, 1e-6));
    final pixel = await paintedMask(tester, Colors.white);
    expect(pixel(28, 32), pixel(280, 100));
    expect(pixel(28, 32).r, pixel(28, 32).b);
    c.update(() => c.themeMode = ThemeMode.dark);
    await tester.pump();
    await tester.pump(
      GalleryMotion.themeColors + const Duration(milliseconds: 1),
    );
    await tester.pump(GalleryMotion.cardScrim ~/ 2);
    expect(wash(tester).color.a, inExclusiveRange(.03, .14));
    await tester.pumpAndSettle();
    expect(wash(tester).color.a, closeTo(.14, 1e-6));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'white art uses dark ink without any horizontal stripe in either theme',
    (tester) async {
      final card = c.savedCards.first;
      card.image = await testImage(
        tester,
        const Size(328, 204),
        (canvas) => canvas.drawColor(Colors.white, BlendMode.src),
      );
      c.openCard(card);
      await mount(tester, reduced: true);
      final title = find.byKey(ValueKey('face-title-${card.id}'));
      await pumpUntilGalleryReady(
        tester,
        () => textColor(tester, title) == GalleryCardFace.imageDarkForeground,
        'sample white artwork',
      );
      final image = find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is MemoryImage &&
            identical((w.image as MemoryImage).bytes, card.image),
      );
      final renderImage = tester.element(image);
      for (final mode in ThemeMode.values.where((m) => m != ThemeMode.system)) {
        c.update(() => c.themeMode = mode);
        await tester.pumpAndSettle();
        final pixel = await paintedMask(tester, Colors.white);
        expect(
          wash(tester).color.a,
          closeTo(mode == ThemeMode.light ? .06 : .20, 1e-5),
        );
        expect(textColor(tester, title), GalleryCardFace.imageDarkForeground);
        expect(
          textColor(tester, find.byKey(ValueKey('face-number-${card.id}'))),
          GalleryCardFace.imageDarkForeground,
        );
        expect(
          contrast(GalleryCardFace.imageDarkSecondary, pixel(40, 172)),
          greaterThanOrEqualTo(4.5),
        );
        for (int y = 1; y < 203; y++) {
          expect(pixel(40, y), pixel(300, 100), reason: 'band at y=$y');
        }
        expect(tester.element(image), same(renderImage));
      }
      final washColor = wash(tester).color;
      c.update(() => c.palette = 'teal');
      await tester.pumpAndSettle();
      expect(wash(tester).color, washColor);
    },
  );

  for (final brightSpot in [true, false]) {
    testWidgets(
      'a ${brightSpot ? 'bright' : 'dark'} detail under the title leaves the scrim uniform',
      (tester) async {
        final card = c.savedCards.first;
        final spot = brightSpot ? Colors.white : Colors.black;
        card.image = await testImage(tester, const Size(328, 204), (canvas) {
          canvas.drawColor(
            brightSpot ? Colors.black : Colors.white,
            BlendMode.src,
          );
          canvas.drawRect(
            const Rect.fromLTWH(20, 20, 14, 20),
            Paint()..color = spot,
          );
        });
        c.openCard(card);
        await mount(tester, reduced: true);
        await pumpUntilGalleryReady(
          tester,
          () => brightSpot
              ? wash(tester).color.a < .02
              : wash(tester).color.a > .05,
          'sample small patch',
        );
        final title = find.byKey(ValueKey('face-title-${card.id}'));
        final ink = textColor(tester, title)!;
        expect(
          ink,
          brightSpot
              ? GalleryCardFace.imageForeground
              : GalleryCardFace.imageDarkForeground,
        );
        final pixel = await paintedMask(tester, spot);
        expect(tester.widget<Text>(title).style?.shadows ?? [], isEmpty);
        expect(pixel(270, 32), pixel(270, 96));
        expect(pixel(26, 32), pixel(270, 32));
        expect(pixel(26, 94), pixel(270, 94));
      },
    );
  }

  testWidgets('isolated white title and dark balance may use opposite ink', (
    tester,
  ) async {
    final card = c.savedCards.first;
    card.image = await testImage(tester, const Size(328, 204), (canvas) {
      canvas.drawColor(Colors.black, BlendMode.src);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 328, 80),
        Paint()..color = Colors.white,
      );
    });
    c.openCard(card);
    await mount(tester, reduced: true);
    final title = find.byKey(ValueKey('face-title-${card.id}'));
    await pumpUntilGalleryReady(
      tester,
      () => textColor(tester, title) == GalleryCardFace.imageDarkForeground,
      'sample separate regions',
    );
    expect(
      textColor(tester, find.byKey(ValueKey('face-number-${card.id}'))),
      GalleryCardFace.imageForeground,
    );
  });

  testWidgets(
    'wallet and detail sample their own crops and reuse cached results',
    (tester) async {
      final card = c.savedCards.first;
      const size = Size(640, 80);
      card.image = await testImage(tester, size, (canvas) {
        canvas.drawColor(Colors.black, BlendMode.src);
        canvas.drawRect(
          const Rect.fromLTWH(0, 0, 320, 80),
          Paint()..color = Colors.white,
        );
      });
      card.imageSize = size;
      card.detailCrop = const GalleryFaceCrop(offsetX: 1);
      card.listCrop = const GalleryFaceCrop(offsetX: -1);
      c.navigate(GalleryPage.cards);
      await mount(tester, reduced: true);
      final row = find.byKey(ValueKey('wallet-card-${card.id}'));
      double alpha(Finder onCard) => wash(tester, onCard: onCard).color.a;
      await pumpUntilGalleryReady(
        tester,
        () => alpha(row) < .001,
        'The wallet crop selects the black side',
      );
      final wallet = wash(tester, onCard: row).color;
      expect(
        textColor(tester, find.byKey(ValueKey('wallet-number-${card.id}'))),
        GalleryCardFace.imageForeground,
      );
      c.openCard(card);
      await tester.pumpAndSettle();
      final detail = find.byKey(ValueKey('card-face-${card.id}'));
      await pumpUntilGalleryReady(
        tester,
        () => alpha(detail) > .055,
        'The detail crop selects the white side',
      );
      final title = find.byKey(ValueKey('face-title-${card.id}'));
      expect(textColor(tester, title), GalleryCardFace.imageDarkForeground);
      c.update(() => card.detailCrop = const GalleryFaceCrop(offsetX: -1));
      await pumpUntilGalleryReady(
        tester,
        () => alpha(detail) < .001,
        'The changed crop selects the black side',
      );
      expect(textColor(tester, title), GalleryCardFace.imageForeground);
      c.back();
      await tester.pumpAndSettle();
      expect(wash(tester, onCard: row).color, wallet);
    },
  );

  testWidgets(
    'a light wallet image uses dark ink and a uniform scrim even over dark details',
    (tester) async {
      final card = c.savedCards.first;
      final image = await testImage(tester, const Size(328, 127), (canvas) {
        canvas.drawColor(Colors.white, BlendMode.src);
        canvas.drawRect(
          const Rect.fromLTWH(112, 26, 16, 40),
          Paint()..color = Colors.black,
        );
      });
      c.navigate(GalleryPage.cards);
      await mount(tester, reduced: true);
      c.update(() => card.image = image);
      final amount = find.byKey(ValueKey('wallet-number-${card.id}'));
      await pumpUntilGalleryReady(
        tester,
        () => textColor(tester, amount) == GalleryCardFace.imageDarkForeground,
        'wallet ink adapts to new photo',
      );
      final currency = find.byKey(ValueKey('wallet-currency-${card.id}'));
      final drag = find.descendant(
        of: find.byKey(ValueKey('wallet-drag-${card.id}')),
        matching: find.byType(Icon),
      );
      expect(textColor(tester, currency), GalleryCardFace.imageDarkSecondary);
      expect(tester.widget<Text>(amount).style?.shadows ?? [], isEmpty);
      expect(
        tester.widget<Icon>(drag).color,
        GalleryCardFace.imageDarkSecondary,
      );
      final pixel = await paintedMask(tester, Colors.white);
      for (int y = 1; y < tester.getSize(scrim).height.floor(); y++) {
        expect(pixel(120, y), pixel(220, 15));
      }
      c.update(() => card.image = null);
      await tester.pumpAndSettle();
      expect(scrim, findsNothing);
      expect(
        textColor(tester, amount),
        tokensAt(tester, amount).cardTextPrimary,
      );
    },
  );

  testWidgets('image card surfaces drop the duplicate border, plain keep one', (
    tester,
  ) async {
    final card = c.savedCards.first;
    c.navigate(GalleryPage.cards);
    await mount(tester);
    BoxDecoration decoration() =>
        tester
                .widget<Container>(
                  find.byKey(ValueKey('wallet-card-${card.id}')),
                )
                .decoration!
            as BoxDecoration;
    expect(decoration().border, isNotNull);
    c.update(() => card.image = faceImage());
    await tester.pumpAndSettle();
    expect(decoration().border, isNull);
  });

  testWidgets('切走再返回时首帧即复用已解析的遮罩，不再先露原图', (tester) async {
    final bytes = await testImage(tester, const Size(24, 24), (canvas) {
      canvas.drawColor(Colors.white, BlendMode.src);
    });
    final card = c.savedCards.first;
    card.image = bytes;
    c.navigate(GalleryPage.cards);
    await mount(tester, reduced: true, height: 900);
    await pumpUntilGalleryReady(
      tester,
      () => wash(tester).color.a > .055,
      'first resolved mask',
    );
    final resolved = wash(tester).color;

    c.navigate(GalleryPage.home);
    await tester.pumpAndSettle();
    c.navigate(GalleryPage.cards);
    await tester.pump();
    // 重新挂载的第一帧就带着上次的遮罩，而不是先画裸图再补。
    expect(wash(tester).color, resolved);
    expect(tester.takeException(), isNull);
  });
}
