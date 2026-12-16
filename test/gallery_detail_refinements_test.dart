import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_balance_presentation.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

import 'support/gallery_scroll.dart';

void main() {
  late GalleryController c;
  setUp(() {
    c = GalleryController(
      GalleryData(
        jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
            as GalleryRecord,
      ),
    );
    c.themeMode = ThemeMode.light;
    c.monet = false;
  });
  tearDown(() => c.dispose());

  Future<void> mount(
    WidgetTester tester, {
    double width = 360,
    bool reduceMotion = false,
  }) async {
    tester.view.physicalSize = Size(width, 1000);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduceMotion);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(GalleryApp(controller: c));
    await tester.pumpAndSettle();
  }

  testWidgets('wallet keeps balances under names at every reading width', (
    tester,
  ) async {
    c.navigate(GalleryPage.cards);
    await mount(tester);
    for (final width in [320.0, 360.0, 412.0]) {
      tester.view.physicalSize = Size(width, 1000);
      await tester.pumpAndSettle();
      for (final card in c.savedCards) {
        final title = tester.getRect(find.text(card.name));
        final number = tester.getRect(
          find.byKey(ValueKey('wallet-number-${card.id}')),
        );
        expect(number.top, greaterThan(title.bottom));
        expect(
          tester
              .renderObject<RenderBox>(find.text(card.name))
              .constraints
              .maxWidth,
          greaterThanOrEqualTo(4 * 17),
        );
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'footprint metrics stay in one row at narrow widths and large text',
    (tester) async {
      c.navigate(GalleryPage.footprints);
      await mount(tester, width: 320);
      for (final scale in [1.0, 1.5, 2.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        await tester.pumpAndSettle();
        final summary = find.byKey(const ValueKey('footprint-summary'));
        final labels = ['去过站点', '累计到访', '本月新站点']
            .map(
              (s) => tester.getRect(
                find.descendant(of: summary, matching: find.text(s)),
              ),
            )
            .toList();
        expect(labels[0].top, closeTo(labels[1].top, .1));
        expect(labels[1].top, closeTo(labels[2].top, .1));
        expect(labels[0].right, lessThan(labels[1].left));
        expect(labels[1].right, lessThan(labels[2].left));
        expect(tester.takeException(), isNull);
      }
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    },
  );

  testWidgets('light segment track stays pale while the capsule is distinct', (
    tester,
  ) async {
    c.navigate(GalleryPage.settings);
    await mount(tester);
    await tester.scrollUntilVisible(
      find.text('外观主题'),
      250,
      scrollable: galleryVerticalScroll(),
    );
    final indicator = find.byKey(const ValueKey('segments-跟随系统-indicator'));
    final tokens = Theme.of(tester.element(indicator))
        .extension<GalleryTokens>()!;
    expect(tokens.segmentTrack.computeLuminance(), greaterThan(.8));
    expect(
      tokens.segmentTrack.computeLuminance() - tokens.tone.computeLuminance(),
      greaterThan(.08),
    );
  });

  testWidgets('detail face mirrors the home card field positions', (
    tester,
  ) async {
    c.openCard(c.current);
    await mount(tester, width: 320);
    for (final scale in [1.0, 2.0]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpAndSettle();
      final face = find.byKey(ValueKey('card-face-${c.current.id}'));
      final texts = tester
          .widgetList<Text>(
            find.descendant(of: face, matching: find.byType(Text)),
          )
          .map((w) => w.data)
          .toList();
      expect(texts, [
        c.current.name,
        'CN ¥',
        GalleryBalancePresentation.parse(
          c.current.balance(c.includeOverdraft),
          currencyCode: 'CNY',
        ).number,
        '3100 0000 0000 6821',
      ]);
      final title = tester.getRect(
        find.byKey(ValueKey('face-title-${c.current.id}')),
      );
      final currency = tester.getRect(
        find.byKey(ValueKey('face-currency-${c.current.id}')),
      );
      final balance = tester.getRect(
        find.byKey(ValueKey('face-number-${c.current.id}')),
      );
      final number = tester.getRect(
        find.byKey(ValueKey('face-card-number-${c.current.id}')),
      );
      final brand = tester.getRect(
        find.byKey(ValueKey('detail-face-brand-${c.current.id}')),
      );
      final faceRect = tester.getRect(face);
      expect(title.left, closeTo(faceRect.left + 20, 1.5));
      expect(title.top, closeTo(faceRect.top + 20, 1.5));
      expect(currency.left, closeTo(title.left, 1.5));
      expect(number.left, closeTo(title.left, 1.5));
      expect(number.top, greaterThan(title.bottom));
      expect(balance.bottom + 4, closeTo(number.top, 1.5));
      expect(number.bottom, closeTo(faceRect.bottom - 20, 1.5));
      expect(brand.right, closeTo(faceRect.right - 20, 1.5));
      expect(brand.bottom, closeTo(number.bottom, 1.5));
      expect(
        find.descendant(of: face, matching: find.byType(SvgPicture)),
        findsOneWidget,
      );
      final cityUnion = tester.widget<Image>(
        find.byKey(ValueKey('detail-face-cu-${c.current.id}')),
      );
      expect(
        cityUnion.image,
        const AssetImage('assets/gallery/city-union-logo.png'),
      );
      expect(tester.takeException(), isNull);
    }
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });

  testWidgets('recent transactions group all trips from the same day', (
    tester,
  ) async {
    final card = c.current;
    final sample = {...c.trips.first, 'isoDate': '2026-11-21'};
    c.liveLedgers = {
      card.id: [
        {...sample, 'date': '11月21日', 'entryStation': '中关村'},
        {...sample, 'date': null, 'isoDate': null, 'entryStation': '西单'},
        {...sample, 'date': '11月21日', 'entryStation': '五道口'},
      ],
    };
    c.openCard(card);
    await mount(tester);

    expect(find.text('11月21日'), findsOneWidget);
    final labels = ['11月21日', '中关村', '五道口', '日期未记录', '西单'];
    final positions = labels
        .map((label) => tester.getTopLeft(find.text(label)).dy)
        .toList();
    expect(positions, orderedEquals(positions.toList()..sort()));
    final scroll = tester.state<ScrollableState>(galleryVerticalScroll());
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.textContaining('可能不代表完整历史'), findsNothing);
  });

  testWidgets('recent transactions retain only the empty-state title', (
    tester,
  ) async {
    final card = c.current;
    c.liveLedgers = {card.id: []};
    c.openCard(card);
    await mount(tester);

    expect(find.text('暂无交易记录'), findsOneWidget);
    expect(find.text('卡内记录可能不完整'), findsNothing);
    expect(find.textContaining('可能不代表完整历史'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('recent transactions distinguish the same date across years', (
    tester,
  ) async {
    final card = c.current;
    final sample = {...c.trips.first, 'date': '11月21日'};
    c.liveLedgers = {
      card.id: [
        {...sample, 'isoDate': '2026-11-21', 'entryStation': '中关村'},
        {...sample, 'isoDate': '2025-11-21', 'entryStation': '西单'},
        {...sample, 'isoDate': null, 'entryStation': '五道口'},
      ],
    };
    c.openCard(card);
    await mount(tester);

    final labels = ['2026年11月21日', '中关村', '2025年11月21日', '西单', '11月21日', '五道口'];
    for (final label in labels) {
      expect(find.text(label), findsOneWidget);
    }
    final positions = labels
        .map((label) => tester.getTopLeft(find.text(label)).dy)
        .toList();
    expect(positions, orderedEquals(positions.toList()..sort()));
  });

  testWidgets(
    'short ledger still contracts to the capsule by riding content up',
    (tester) async {
      c.openCard(c.cards.firstWhere((card) => card.id == 'suica'));
      await mount(tester);
      final face = find.byKey(const ValueKey('detail-card-face-suica'));
      final scroll = tester.state<ScrollableState>(galleryVerticalScroll());
      // 记录较短也补足滚动距离，滚到底时卡面完整收为胶囊，内容随之上移。
      expect(scroll.position.maxScrollExtent, greaterThan(0));
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(tester.getSize(face).height, lessThan(80));
      final sample = c.trips.first;
      c.data
          .ledger('suica')
          .addAll(
            List.generate(
              30,
              (index) => {...sample, 'entryStation': '站点 $index'},
            ),
          );
      c.update(() {});
      await tester.pumpAndSettle();
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(tester.getSize(face).height, lessThan(80));
      expect(tester.takeException(), isNull);
    },
  );

  for (final reduceMotion in [false, true]) {
    for (final readAnytime in [false, true]) {
      testWidgets(
        'read smoothly reveals a compact identified card, reduce=$reduceMotion readAnytime=$readAnytime',
        (tester) async {
          c.readAnytime = readAnytime;
          await mount(tester, reduceMotion: reduceMotion);
          final layout = find.byKey(const ValueKey('home-read-layout'));
          var before = tester.getSize(layout).height;
          double? partial;
          await tester.tap(find.text('开始读取'));
          await tester.pump();
          // Sample real frame intervals so exit completion, layout and entry
          // each receive frames rather than advancing past a pending tick.
          for (var frame = 0; frame < 150; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            if (!c.hasRead) before = tester.getSize(layout).height;
            final fade = tester.widget<FadeTransition>(
              find.byKey(const ValueKey('home-read-stage')),
            );
            if (c.hasRead &&
                find
                    .byKey(const ValueKey('card-face-shanghai'))
                    .evaluate()
                    .isNotEmpty &&
                fade.opacity.value > .4 &&
                fade.opacity.value < .8) {
              partial ??= tester.getSize(layout).height;
            }
          }
          expect(c.hasRead, isTrue);
          await tester.pumpAndSettle();
          final after = tester.getSize(layout).height;
          final face = tester.getSize(
            find.byKey(const ValueKey('card-face-shanghai')),
          );
          expect(face.width, 328);
          expect(face.height, lessThan(240));
          if (reduceMotion) {
            expect(
              tester
                  .widget<FadeTransition>(
                    find.byKey(const ValueKey('home-read-stage')),
                  )
                  .opacity
                  .value,
              1,
            );
          } else {
            expect(partial, isNotNull);
            expect(
              partial!,
              inExclusiveRange(
                before < after ? before : after,
                before > after ? before : after,
              ),
            );
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
