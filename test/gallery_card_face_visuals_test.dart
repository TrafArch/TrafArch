import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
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

  final sourceImage = find.byKey(const ValueKey('face-source-image'));
  final exposure = find.byKey(const ValueKey('face-dark-exposure'));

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
    expect(sourceImage, findsNWidgets(18));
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
      expect(tester.widget<ColoredBox>(exposure).color.a, closeTo(.2975, .005));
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

  testWidgets('详情直接显示裁切原图，卡名和余额周围保留原始像素', (tester) async {
    final card = c.savedCards.first;
    const size = Size(656, 204);
    const sky = Color(0xffa6d4fa);
    const ground = Color(0xff275638);
    final bytes = await testImage(tester, size, (canvas) {
      canvas.drawColor(Colors.red, BlendMode.src);
      canvas.drawRect(
        const Rect.fromLTWH(328, 0, 328, 112),
        Paint()..color = sky,
      );
      canvas.drawRect(
        const Rect.fromLTWH(328, 112, 328, 92),
        Paint()..color = ground,
      );
    });
    card.name = '泉城通';
    card.image = bytes;
    card.imageSize = size;
    card.detailCrop = const GalleryFaceCrop(offsetX: -1);
    c.openCard(card);
    await mount(tester, reduced: true, height: 800);
    final face = find.byKey(ValueKey('card-face-${card.id}'));
    final title = find.byKey(ValueKey('face-title-${card.id}'));
    final number = find.byKey(ValueKey('face-number-${card.id}'));
    final raw = find.descendant(
      of: sourceImage,
      matching: find.byType(RawImage),
    );
    await pumpUntilGalleryReady(
      tester,
      () =>
          textColor(tester, title) == GalleryCardFace.imageDarkForeground &&
          tester.widget<RawImage>(raw).image != null,
      '详情原图加载完成',
    );
    expect(textColor(tester, number), GalleryCardFace.imageForeground);
    expect(tester.widget<Image>(sourceImage).image, MemoryImage(bytes));
    expect(exposure, findsNothing);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.ancestor(of: face, matching: find.byType(RepaintBoundary)).first,
    );
    final pixels = await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        return await image.toByteData();
      } finally {
        image.dispose();
      }
    });
    Color pixel(int x, int y) {
      final offset = (y * boundary.size.width.round() + x) * 4;
      return Color.fromARGB(
        pixels!.getUint8(offset + 3),
        pixels.getUint8(offset),
        pixels.getUint8(offset + 1),
        pixels.getUint8(offset + 2),
      );
    }

    expect(pixel(135, 32), sky);
    expect(pixel(170, 100), sky);
    // Sample just inside the former balance plate, clear of the text at x=20.
    expect(pixel(18, 150), ground);
    expect(pixel(90, 196), ground);
  });

  testWidgets('wallet and detail sample independent crops', (tester) async {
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
    final wallet = find.byKey(ValueKey('wallet-number-${card.id}'));
    expect(textColor(tester, wallet), GalleryCardFace.imageForeground);
    c.openCard(card);
    await tester.pumpAndSettle();
    final title = find.byKey(ValueKey('face-title-${card.id}'));
    await pumpUntilGalleryReady(
      tester,
      () => textColor(tester, title) == GalleryCardFace.imageDarkForeground,
      'detail crop selects the white side',
    );
    c.update(() => card.detailCrop = const GalleryFaceCrop(offsetX: -1));
    await pumpUntilGalleryReady(
      tester,
      () => textColor(tester, title) == GalleryCardFace.imageForeground,
      'modified detail crop selects the black side',
    );
    c.back();
    await tester.pumpAndSettle();
    expect(textColor(tester, wallet), GalleryCardFace.imageForeground);
  });

  testWidgets('卡包长短标题和主题切换共用原图，仅暗色高亮图降低曝光', (tester) async {
    final card = c.savedCards.first;
    const size = Size(328, 128);
    final bytes = await testImage(tester, size, (canvas) {
      canvas.drawColor(Colors.white, BlendMode.src);
    });
    card.image = bytes;
    card.imageSize = size;
    c.navigate(GalleryPage.cards);
    await mount(tester, reduced: true, height: 900);
    final amount = find.byKey(ValueKey('wallet-number-${card.id}'));
    await pumpUntilGalleryReady(
      tester,
      () => textColor(tester, amount) == GalleryCardFace.imageDarkForeground,
      '卡包字色就绪',
    );
    expect(tester.widget<Image>(sourceImage).image, MemoryImage(bytes));
    expect(exposure, findsNothing);
    c.update(() => c.themeMode = ThemeMode.dark);
    await tester.pumpAndSettle();
    expect(tester.widget<ColoredBox>(exposure).color.a, closeTo(.2975, .005));
    c.update(() => card.name = List.filled(28, '长').join());
    await tester.pumpAndSettle();
    expect(tester.widget<Image>(sourceImage).image, MemoryImage(bytes));
    expect(tester.takeException(), isNull);
  });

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

  testWidgets('切走再返回时首帧复用已解析的字色', (tester) async {
    final bytes = await testImage(tester, const Size(24, 24), (canvas) {
      canvas.drawColor(Colors.white, BlendMode.src);
    });
    final card = c.savedCards.first;
    card.image = bytes;
    c.navigate(GalleryPage.cards);
    await mount(tester, reduced: true, height: 900);
    final amount = find.byKey(ValueKey('wallet-number-${card.id}'));
    await pumpUntilGalleryReady(
      tester,
      () => textColor(tester, amount) == GalleryCardFace.imageDarkForeground,
      'first resolved foreground',
    );
    final resolved = textColor(tester, amount);

    c.navigate(GalleryPage.home);
    await tester.pumpAndSettle();
    c.navigate(GalleryPage.cards);
    await tester.pump();
    expect(textColor(tester, amount), resolved);
    expect(tester.widget<Image>(sourceImage).image, MemoryImage(bytes));
    expect(tester.takeException(), isNull);
  });
}
