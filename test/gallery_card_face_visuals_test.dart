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

  Future<void> mount(WidgetTester tester, {bool reduced = false}) async {
    tester.view.physicalSize = const Size(360, 2400);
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

  LinearGradient gradient(WidgetTester tester, {Finder? onCard}) {
    final layer = onCard == null
        ? scrim
        : find.descendant(of: onCard, matching: scrim);
    final box = tester.widget<DecoratedBox>(layer);
    return (box.decoration as BoxDecoration).gradient! as LinearGradient;
  }

  double alphaAt(LinearGradient gradient, double y) {
    final stops = gradient.stops!;
    final end = stops.indexWhere((stop) => y <= stop, 1);
    final t = (y - stops[end - 1]) / (stops[end] - stops[end - 1]);
    return ui.lerpDouble(
      gradient.colors[end - 1].a,
      gradient.colors[end].a,
      t,
    )!;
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

  testWidgets(
    'invalid images retain the neutral, readable baseline in both themes',
    (tester) async {
      final card = c.savedCards.first;
      card.image = Uint8List.fromList([0, 1, 2, 3]);
      c.openCard(card);
      await mount(tester);
      final light = gradient(tester);
      c.update(() => c.themeMode = ThemeMode.dark);
      await tester.pump();
      await tester.pump(
        GalleryMotion.themeColors + const Duration(milliseconds: 1),
      );
      await tester.pump(GalleryMotion.cardScrim ~/ 2);
      expect(alphaAt(gradient(tester), .48), inExclusiveRange(.10, .44));
      await tester.pumpAndSettle();
      final dark = gradient(tester);
      expect(alphaAt(light, .48), closeTo(.10, 1e-6));
      expect(alphaAt(dark, .48), closeTo(.44, 1e-6));
      for (final mask in [light, dark]) {
        expect(
          mask.colors,
          everyElement(
            predicate<Color>(
              (color) => color.r == 0 && color.g == 0 && color.b == 0,
            ),
          ),
        );
        for (final y in [.18, .66, .86]) {
          final backdrop = Color.alphaBlend(
            Colors.black.withValues(alpha: alphaAt(mask, y)),
            Colors.white,
          );
          expect(
            contrast(GalleryCardFace.imageSecondaryForeground, backdrop),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('bright card-number band is protected independently of balance', (
    tester,
  ) async {
    final card = c.savedCards.first;
    const size = Size(328, 204);
    card.image = await testImage(tester, size, (canvas) {
      canvas.drawColor(const Color(0xff101010), BlendMode.src);
      canvas.drawRect(
        const Rect.fromLTWH(0, 173, 328, 31),
        Paint()..color = Colors.white,
      );
    });
    // Legacy cards without stored dimensions render centered BoxFit.cover.
    c.openCard(card);
    await mount(tester, reduced: true);
    await pumpUntilGalleryReady(
      tester,
      () => alphaAt(gradient(tester), .67) < .4,
      'Analyze the dark balance band separately from the white card-number band',
    );
    final light = gradient(tester);
    expect(alphaAt(light, .48), inExclusiveRange(.05, .10));
    expect(alphaAt(light, .87), greaterThan(.53));
    final image = find.byWidgetPredicate(
      (widget) =>
          widget is Image &&
          widget.image is MemoryImage &&
          identical((widget.image as MemoryImage).bytes, card.image),
    );
    final renderImage = tester.element(image);
    c.update(() => c.themeMode = ThemeMode.dark);
    await tester.pumpAndSettle();
    final dark = gradient(tester);
    expect(alphaAt(dark, .48), closeTo(.36 + .8 * alphaAt(light, .48), 1e-6));
    expect(tester.element(image), same(renderImage));
    c.update(() => c.palette = 'teal');
    await tester.pumpAndSettle();
    expect(gradient(tester), dark);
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
      double title(WidgetTester tester, {Finder? onCard}) =>
          alphaAt(gradient(tester, onCard: onCard), .2);
      await pumpUntilGalleryReady(
        tester,
        () => title(tester, onCard: row) < .2,
        'The wallet crop selects the black side',
      );
      final wallet = gradient(tester, onCard: row);

      c.openCard(card);
      await tester.pumpAndSettle();
      final detail = find.byKey(ValueKey('card-face-${card.id}'));
      await pumpUntilGalleryReady(
        tester,
        () => alphaAt(gradient(tester, onCard: detail), .48) > .10,
        'The detail crop selects the white side',
      );
      expect(title(tester, onCard: detail), greaterThan(.53));

      c.update(() => card.detailCrop = const GalleryFaceCrop(offsetX: -1));
      await pumpUntilGalleryReady(
        tester,
        () => title(tester, onCard: detail) < .2,
        'A crop change on the same image resamples the visible region',
      );

      c.back();
      await tester.pumpAndSettle();
      expect(gradient(tester, onCard: row), wallet);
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
}
