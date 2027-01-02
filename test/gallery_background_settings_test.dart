import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_appearance.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';
import 'package:transit_card_analyzer/platform/qr/qr_image_picker.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_fixture.dart';
import 'support/picked_image_fixture.dart';

void main() {
  late GalleryController c;
  late GalleryPreferences preferences;
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance;
  Future<void> mount(WidgetTester tester, {GlobalKey? frame}) async {
    tester.view.physicalSize = Size(412, frame == null ? 2400 : 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    c = sampleGalleryController()..navigate(GalleryPage.settings);
    preferences = GalleryPreferences(faceStore: EmptyGalleryFaceStore());
    addTearDown(c.dispose);
    addTearDown(preferences.dispose);
    addTearDown(
      () => messenger.defaultBinaryMessenger.setMockMethodCallHandler(
        qrImagePickerChannel,
        null,
      ),
    );
    final gallery = GalleryApp(controller: c, preferences: preferences);
    await tester.mountAndSettle(
      frame == null ? gallery : RepaintBoundary(key: frame, child: gallery),
    );
  }

  void pick(Future<String?> Function() result) {
    messenger.defaultBinaryMessenger.setMockMethodCallHandler(
      qrImagePickerChannel,
      (call) async {
        expect(call.method, 'pickImage');
        expect(call.arguments['maxBytes'], 20 * 1024 * 1024);
        return result();
      },
    );
  }

  Future<void> select(WidgetTester tester, String label) async {
    await tester.ensureVisibleAndSettle(find.text(label));
    await tester.runAsync(() async {
      await tester.tap(find.text(label));
      await tester.waitForGalleryPicker();
    });
    await tester.pumpAndSettle();
  }

  testWidgets('界面与外观可选择、调节和移除私人背景，卡片仍能单独交互', (tester) async {
    final cache = pickedImageCache();
    final copy = File('assets/icon/app_icon.png')
        .copySync(File.fromUri(cache.uri.resolve('picked_42.img')).path);
    await mount(tester);
    expect(find.byValueKey('gallery-background-image'), findsNothing);
    pick(() async => copy.path);
    await select(tester, '选择背景图');
    expect(copy.existsSync(), isFalse);
    final image = find.byValueKey('gallery-background-image');
    expect(image, findsOneWidget);
    final slider = find.byValueKey('background-transparency');
    await tester.ensureVisibleAndSettle(slider);
    await tester.tapAndSettle(slider);
    expect(tester.widget<Slider>(slider).value, 50);
    expect(
      tester
          .widget<Opacity>(image.ancestor(find.byType(Opacity)).first)
          .opacity,
      .5,
    );
    c.navigate(GalleryPage.cards);
    await tester.pumpAndSettle();
    expect(image, findsOneWidget);
    await tester.tapAndSettle(find.byValueKey('wallet-card-shenzhen'));
    expect(c.page, GalleryPage.detail);
    expect(image, findsOneWidget);
    c.navigate(GalleryPage.settings);
    await tester.pumpAndSettle();
    await tester.ensureVisibleAndSettle(find.text('移除背景图'));
    await tester.tapAndSettle(find.text('移除背景图'));
    expect(image, findsNothing);
    expect(find.text('选择背景图'), findsOneWidget);
  });

  testWidgets('取消、损坏图片和平台异常均保留原背景，不泄漏路径', (tester) async {
    await mount(tester);
    pick(() async => File('assets/icon/app_icon.png').absolute.path);
    await select(tester, '选择背景图');
    final image = find.byValueKey('gallery-background-image');
    final original = tester.widget<Image>(image).image;
    pick(() async => null);
    await select(tester, '更换背景图');
    expect(tester.widget<Image>(image).image, original);
    pick(() async => File('assets/gallery/fixtures.json').absolute.path);
    await select(tester, '更换背景图');
    expect(find.text('无法读取所选图片，请选择其他图片重试'), findsOneWidget);
    expect(tester.widget<Image>(image).image, original);
    pick(
      () async => throw PlatformException(
        code: 'IMAGE_TOO_LARGE',
        message: 'private.file',
      ),
    );
    await select(tester, '更换背景图');
    expect(find.textContaining('private.file'), findsNothing);
    expect(find.textContaining('20 MiB'), findsOneWidget);
    expect(tester.widget<Image>(image).image, original);
  });

  testWidgets('离开设置后才到达的选图只释放缓存，不能偷偷替换背景', (tester) async {
    final cache = pickedImageCache();
    final copy = File('assets/icon/app_icon.png')
        .copySync(File.fromUri(cache.uri.resolve('picked_21.img')).path);
    final result = Completer<String?>();
    await mount(tester);
    pick(() => result.future);
    await tester.ensureVisibleAndSettle(find.text('选择背景图'));
    await tester.runAsync(() async {
      await tester.tapAndSettle(find.text('选择背景图'));
      expect(find.text('正在打开相册…'), findsOneWidget);
      c.back();
      await tester.pumpAndSettle();
      result.complete(copy.path);
      for (var i = 0; i < 100 && copy.existsSync(); i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(copy.existsSync(), isFalse);
    expect(find.byValueKey('gallery-background-image'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('主页面的转场图层不遮挡背景，透明度只影响图片', (tester) async {
    final frame = GlobalKey();
    await mount(tester, frame: frame);
    c.navigate(GalleryPage.cards);
    await tester.pumpAndSettle();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(frame),
    );
    // Sample the gap below the wallet, not just the image widget which may
    // still be covered by a page or its transition layer.
    Future<int> pixel() async {
      final result = await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          return bytes!.getUint32((705 * image.width + 8) * 4);
        } finally {
          image.dispose();
        }
      });
      return result!;
    }

    final original = await pixel();
    final row = find.byValueKey('wallet-card-shenzhen');
    final before = tester.getRect(row);
    final background = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(const Color(0xff103060), BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(8, 8);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      final background = await GalleryBackground.decode(
        bytes!.buffer.asUint8List(),
      );
      await precacheImage(MemoryImage(background.bytes), tester.element(row));
      return background;
    });
    final appearance = preferences.appearance;
    await appearance.setBackground(background!);
    await appearance.setTransparency(0);
    await tester.pumpAndSettle();
    expect(await pixel(), 0x103060FF);
    expect(tester.getRect(row), before);
    await appearance.setTransparency(50);
    await tester.pumpAndSettle();
    final halfway = await pixel();
    expect(halfway >> 24, closeTo(((original >> 24) + 16) / 2, 1));
    await appearance.setTransparency(100);
    await tester.pumpAndSettle();
    expect(await pixel(), original);
    expect(tester.getRect(row), before);
    expect(appearance.background, same(background));
  });

  testWidgets('组件材质能独立切换，实际应用于卡包和行程', (tester) async {
    await mount(tester);
    expect(find.text('组件材质'), findsOneWidget);
    expect(find.text('无'), findsWidgets);
    for (final label in ['Mica', 'Mica Alt', 'Acrylic']) {
      final option = find.text(label);
      await tester.ensureVisibleAndSettle(option);
      await tester.tapAndSettle(option);
      expect(find.byValueKey('surface-$label'), findsWidgets);
    }
    c.navigate(GalleryPage.cards);
    await tester.pumpAndSettle();
    final row = find.byValueKey('wallet-card-shenzhen');
    expect(row.descendant(find.byType(BackdropFilter)), findsOneWidget);
    c.hasRead = true;
    c.navigate(GalleryPage.trips);
    await tester.pumpAndSettle();
    expect(find.byValueKey('surface-Acrylic'), findsWidgets);
    c.navigate(GalleryPage.settings);
    await tester.pumpAndSettle();
    final off = find
        .byValueKey('component-material')
        .descendant(find.text('无'));
    await tester.ensureVisibleAndSettle(off);
    await tester.tapAndSettle(off);
    expect(find.byValueKey('surface-Acrylic'), findsNothing);
    expect(find.byValueKey('gallery-background-image'), findsNothing);
  });

  testWidgets('自定义颜色的卡包项也能选用材质，移除材质后色值不变', (tester) async {
    await mount(tester);
    final card = c.savedCards.first..face = '#F3CE89';
    c.navigate(GalleryPage.cards);
    await preferences.appearance.setMaterial(GalleryMaterial.acrylic);
    await tester.pumpAndSettle();
    final row = find.byValueKey('wallet-card-${card.id}');
    expect(row.descendant(find.byType(BackdropFilter)), findsOneWidget);
    final surface = row.descendant(find.byValueKey('surface-Acrylic'));
    final finish =
        tester.widget<DecoratedBox>(surface).decoration as BoxDecoration;
    expect(
      finish.gradient!.colors.first.r,
      greaterThan(finish.gradient!.colors.first.b),
    );
    await preferences.appearance.setMaterial(GalleryMaterial.none);
    await tester.pumpAndSettle();
    final fill = tester.widget<Container>(row).decoration as BoxDecoration;
    expect(fill.color, const Color(0xfff3ce89));
    expect(card.face, '#F3CE89');
    expect(preferences.faceRevision(card.id), 0);
  });

  testWidgets('亮暗模式的普通卡片材质在极端背景上保持辅助文字可读', (tester) async {
    await mount(tester);
    c.navigate(GalleryPage.cards);
    await tester.pumpAndSettle();
    final row = find.byValueKey('wallet-card-shenzhen');
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      c.setThemeMode(mode);
      await tester.pumpAndSettle();
      final t = Theme.of(tester.element(row)).extension<GalleryTokens>()!;
      for (final material in [
        GalleryMaterial.mica,
        GalleryMaterial.micaAlt,
        GalleryMaterial.acrylic,
      ]) {
        await preferences.appearance.setMaterial(material);
        await tester.pumpAndSettle();
        final fill = row.descendant(
          find.byValueKey('surface-${material.label}'),
        );
        final box =
            tester.widget<DecoratedBox>(fill).decoration as BoxDecoration;
        for (final color in box.gradient!.colors) {
          for (final backdrop in [Colors.white, Colors.black]) {
            final background = Color.alphaBlend(color, backdrop);
            final l = [
              background.computeLuminance(),
              t.muted.computeLuminance(),
            ]..sort();
            expect(
              (l.last + .05) / (l.first + .05),
              greaterThanOrEqualTo(4.5),
              reason: '$mode $material $backdrop',
            );
          }
        }
      }
    }
  });

  testWidgets('背景图下的日期标题有独立衬底，开启高对比度停用透明材质但记住选择', (tester) async {
    await mount(tester);
    final background = await tester.runAsync(
      () async => GalleryBackground.decode(
        await File('assets/icon/app_icon.png').readAsBytes(),
      ),
    );
    await preferences.appearance.setBackground(background!);
    await preferences.appearance.setMaterial(GalleryMaterial.acrylic);
    c.hasRead = true;
    c.navigate(GalleryPage.trips);
    await tester.pumpAndSettle();
    final title = find.byValueKey('trip-date-今天');
    expect(title.descendant(find.byType(DecoratedBox)), findsOneWidget);
    expect(find.byValueKey('surface-Acrylic'), findsWidgets);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(highContrast: true);
    await tester.pumpAndSettle();
    expect(find.byValueKey('surface-Acrylic'), findsNothing);
    expect(preferences.appearance.material, GalleryMaterial.acrylic);
    expect(find.byValueKey('gallery-background-image'), findsOneWidget);
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    await tester.pumpAndSettle();
    expect(find.byValueKey('surface-Acrylic'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
