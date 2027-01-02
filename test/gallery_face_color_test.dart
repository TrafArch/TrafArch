import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_design.dart';
import 'package:transit_card_analyzer/gallery/gallery_preferences.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_fixture.dart';

void main() {
  test('自选卡面精确保留 RGB，深浅和中间色正文都有足够对比度', () {
    for (final pair in [
      ('#0102A0', const Color(0xff0102a0)),
      ('#767676', const Color(0xff767676)),
      ('#FF00FF', const Color(0xffff00ff)),
      ('#FDFDFD', const Color(0xfffdfdfd)),
    ]) {
      final face = GalleryCardFace.byId(pair.$1);
      expect(face.start, pair.$2);
      expect(face.end, pair.$2);
      for (final ink in [face.foreground, face.secondaryForeground]) {
        final lum = [ink.computeLuminance(), pair.$2.computeLuminance()]
          ..sort();
        expect((lum.last + .05) / (lum.first + .05), greaterThanOrEqualTo(4.5));
      }
    }
    for (final id in ['#00FF', '#-10000', '#000000FF', 'unknown']) {
      expect(GalleryCardFace.byId(id).id, 'blue');
    }
    expect(GalleryCardFace.byId('amber').end, const Color(0xffd9ad83));
  });

  late GalleryController c;
  late GalleryPreferences preferences;

  Future<void> openEditor(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    c = sampleGalleryController()..navigate(GalleryPage.cards);
    preferences = GalleryPreferences(faceStore: EmptyGalleryFaceStore());
    addTearDown(c.dispose);
    addTearDown(preferences.dispose);
    await tester.mountAndSettle(
      GalleryApp(controller: c, preferences: preferences),
    );
    c.showOverlay(GalleryOverlay.face, card: c.current);
    await tester.pumpAndSettle();
  }

  Finder field(String name) => find.byValueKey('face-color-$name');
  String value(WidgetTester tester, String name) =>
      tester.widget<TextField>(field(name)).controller!.text;

  Future<void> enter(WidgetTester tester, String name, String text) async {
    await tester.enterText(field(name), text);
    await tester.pumpAndSettle();
  }

  testWidgets('用 RGB 或 HEX 实时预览同一颜色，仅完成后写入目标卡', (tester) async {
    await openEditor(tester);
    final original = c.current.face;
    expect(find.text('海蓝'), findsNothing);
    expect(find.text('青玉'), findsNothing);
    expect(find.text('暖铜'), findsNothing);
    expect(find.text('鸢紫'), findsNothing);
    await enter(tester, 'hex', '#0c22FE');
    expect(value(tester, 'r'), '12');
    expect(value(tester, 'g'), '34');
    expect(value(tester, 'b'), '254');
    await enter(tester, 'g', '8');
    expect(value(tester, 'hex'), '#0C08FE');
    expect(c.current.face, original);
    final preview = tester.widget<Container>(
      find.byValueKey('card-face-${c.current.id}'),
    );
    final fill = (preview.decoration! as BoxDecoration).gradient!;
    expect(fill.colors, everyElement(const Color(0xff0c08fe)));
    await tester.ensureVisibleAndSettle(find.text('完成'));
    await tester.tapAndSettle(find.text('完成'));
    expect(c.current.face, '#0C08FE');
    expect(c.overlay, isNull);
    expect(preferences.faceRevision(c.current.id), 1);
  });

  testWidgets('RGB 越界或 HEX 未输完时不写入，修正后返回放弃草稿', (tester) async {
    await openEditor(tester);
    final original = c.current.face;
    final done = find.widgetWithText(TextButton, '完成');
    for (final input in ['256', '-1', '', '1.5']) {
      await enter(tester, 'b', input);
      expect(tester.widget<TextButton>(done).onPressed, isNull);
    }
    await enter(tester, 'b', '255');
    expect(tester.widget<TextButton>(done).onPressed, isNotNull);
    for (final input in ['#FE', 'xxxxxx', '00000000', '-00000']) {
      await enter(tester, 'hex', input);
      expect(tester.widget<TextButton>(done).onPressed, isNull);
    }
    await enter(tester, 'hex', '00aa11');
    expect(value(tester, 'g'), '170');
    expect(tester.widget<TextButton>(done).onPressed, isNotNull);
    await tester.popAndSettle();
    expect(c.current.face, original);
    expect(preferences.faceRevision(c.current.id), 0);
  });

  testWidgets('调色盘点选和拖动色相同步两个输入区，切到黑色后仍可重新调色', (tester) async {
    await openEditor(tester);
    await enter(tester, 'hex', '#FF0000');
    final sv = field('sv');
    final rect = tester.getRect(sv);
    await tester.tapAt(rect.bottomLeft + const Offset(1, -0.01));
    await tester.pumpAndSettle();
    expect(value(tester, 'hex'), '#000000');
    await tester.tapAt(tester.getCenter(field('hue')));
    await tester.pumpAndSettle();
    await tester.tapAt(rect.topRight + const Offset(-0.01, 0.01));
    await tester.pumpAndSettle();
    expect(value(tester, 'hex'), '#00FFFF');
    expect(value(tester, 'g'), '255');
    await tester.dragFrom(tester.getCenter(sv), const Offset(-400, -200));
    await tester.pumpAndSettle();
    expect(value(tester, 'hex'), '#FFFFFF');
    expect(tester.takeException(), isNull);
  });

  testWidgets('在色板内竖直拖动调节明度，半模态不抢走手势', (tester) async {
    await openEditor(tester);
    await enter(tester, 'hex', 'FF0000');
    final rect = tester.getRect(field('sv'));
    final pointer = await tester.startGesture(
      rect.topRight + const Offset(-.01, 1),
    );
    for (var i = 0; i < 14; i++) {
      await pointer.moveBy(const Offset(0, 10));
      await tester.pump();
    }
    await pointer.up();
    await tester.pumpAndSettle();
    expect(value(tester, 'hex'), '#000000');
    expect(tester.getRect(field('sv')), rect);
  });

  testWidgets('键盘与窗口变化保留正在编辑的颜色，卡包和详情显示同一色值', (tester) async {
    await openEditor(tester);
    c.back();
    await tester.pumpAndSettle();
    final card = c.savedCards.first;
    c.showOverlay(GalleryOverlay.face, card: card);
    await tester.pumpAndSettle();
    await enter(tester, 'hex', '#101132');
    tester.view.physicalSize = const Size(360, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pumpAndSettle();
    expect(value(tester, 'hex'), '#101132');
    expect(value(tester, 'r'), '16');
    await tester.ensureVisibleAndSettle(find.text('完成'));
    await tester.tapAndSettle(find.text('完成'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    final row = find.byValueKey('wallet-card-${card.id}');
    final decoration =
        tester.widget<Container>(row).decoration! as BoxDecoration;
    expect(decoration.color, const Color(0xff101132));
    final title = row.descendant(find.text(card.name));
    expect(tester.widget<Text>(title).style!.color, Colors.white);
    await tester.tapAndSettle(row);
    final detail = find.byValueKey('card-face-${card.id}');
    final fill = detail.descendant(
      find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).gradient?.colors.first ==
                const Color(0xff101132),
      ),
    );
    expect(fill, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
