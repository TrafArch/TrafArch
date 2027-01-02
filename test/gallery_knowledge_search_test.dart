import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_knowledge_index.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/gallery_wallpaper.dart';
import 'support/gallery_knowledge_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GalleryKnowledgeIndex index;
  setUpAll(() {
    index = gallerySearchFixture();
  });

  test('search keeps full keys, leading zeros, TU and CU isolated', () {
    final stations = index.search('示例终点')[GalleryKnowledgeKind.station]!;
    expect(stations.single.city.system, 'TU');
    expect(index.search('１号线')[GalleryKnowledgeKind.line], isNotEmpty);
    expect(
      index
          .search('290000100018')[GalleryKnowledgeKind.code]!
          .first
          .station!
          .name,
      '示例终点',
    );
    expect(
      index
          .search('200011023400')[GalleryKnowledgeKind.code]!
          .first
          .city
          .system,
      'CU',
    );
    expect(index.search('00100018')[GalleryKnowledgeKind.code], isNull);
  });

  test(
    'a fresh installation without station packages has an empty index',
    () async {
      final loaded = await GalleryKnowledgeIndex.load();
      expect(loaded.cities, isEmpty);
      expect(loaded.search('1号线'), isEmpty);
    },
  );

  Future<GalleryController> openKnowledge(
    WidgetTester tester,
    Future<GalleryKnowledgeIndex> Function() load,
  ) async {
    tester.useGallerySize(const Size(412, 892));
    final controller = GalleryController(GalleryData(galleryKnowledgeFixture()))
      ..navigate(GalleryPage.knowledge);
    addTearDown(controller.dispose);
    await tester.mountAndSettle(
      GalleryApp(controller: controller, loadKnowledgeIndex: load),
    );
    return controller;
  }

  final entry = find.byValueKey('knowledge-search-entry');
  final input = find.byValueKey('knowledge-search-input');

  Future<void> submitQuery(WidgetTester tester, String query) async {
    await tester.enterText(input, query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  testWidgets('同一查询的四组标题和结果按顺序衔接，最后一条编码仍可打开', (tester) async {
    final controller = await openKnowledge(tester, () async => index);
    await tester.tapAndSettle(entry);
    await submitQuery(tester, '1');

    final groups = index.search('1');
    expect(groups.keys, GalleryKnowledgeKind.values);
    final results = find.byValueKey('knowledge-search-results');
    final list = tester.widget<ListView>(results);
    expect(
      list.childrenDelegate.estimatedChildCount,
      groups.values.fold<int>(0, (total, hits) => total + hits.length + 1),
    );
    final scroll = results.descendant(find.byType(Scrollable)).first;
    for (final heading in ['城市', '线路', '站点', '编码']) {
      final label = results.descendant(find.text(heading));
      await tester.scrollUntilVisible(label, 300, scrollable: scroll);
      expect(label, findsOneWidget);
    }
    final last = groups[GalleryKnowledgeKind.code]!.last;
    final tile = find.widgetWithText(ListTile, last.code!);
    await tester.scrollUntilVisible(tile, 300, scrollable: scroll);
    await tester.pumpAndSettle();
    await tester.tapAndSettle(tile);
    expect(controller.knowledgeCityCode, last.code);
    expect(controller.selectedKnowledgeCity!.system, last.city.system);
    expect(controller.selectedKnowledgeCity!.code, last.city.code);
  });

  testWidgets('TU 同码的线路前缀与站点结果分别定位到线路标题和站点行', (tester) async {
    const key = '10000A';
    final shared = gallerySearchFixture(
      extraRows: (data) {
        data.add('1000', key, 'M0.i0.a', '同码线', '同码站');
        data.prefixes.add({
          'source_field': 'M0.i0.a',
          'source_key': key,
          'raw_value': ['轨道', '同码线', '', '附加值'],
        });
      },
    );
    final controller = await openKnowledge(tester, () async => shared);
    await tester.tapAndSettle(entry);
    await submitQuery(tester, key);
    expect(find.widgetWithText(ListTile, key), findsNWidgets(2));
    final matched = find.text('匹配编码 $key');
    final toggle = find.byValueKey('knowledge-line-toggle-TU:24');
    final station = find.byValueKey('knowledge-city-station-TU:24:0');
    await tester.tapAndSettle(find.textContaining('同码站 · M0.i0.a'));
    expect(controller.knowledgeCityStation, '同码站');
    expect(station.descendant(matched).hitTestable(), findsOneWidget);
    await tester.popAndSettle();
    await tester.tapAndSettle(find.textContaining('同码线 · M0.i0.a'));
    expect(controller.knowledgeCityStation, isNull);
    expect(toggle.descendant(matched).hitTestable(), findsOneWidget);
    expect(station.descendant(matched), findsNothing);
  });

  testWidgets('开启减少动态效果后，搜索远处站点直接定位且返回保留查询', (tester) async {
    tester.disableGalleryAnimations();
    final controller = await openKnowledge(tester, () async => index);
    await tester.tapAndSettle(entry);
    await submitQuery(tester, '站24');
    await tester.tapAndSettle(find.widgetWithText(ListTile, '站24'));
    expect(tester.takeException(), isNull);
    expect(controller.knowledgeCityStation, '站24');
    expect(find.text('站24').hitTestable(), findsOneWidget);
    await tester.popAndSettle();
    expect(controller.page, GalleryPage.knowledgeSearch);
    expect(tester.widget<TextField>(input).controller!.text, '站24');
  });

  testWidgets('搜索长线路末端的站名或编码时，命中站点直接可见', (tester) async {
    final longLine = gallerySearchFixture(stationsBeforeTerminus: 32);
    final controller = await openKnowledge(tester, () async => longLine);
    await tester.tapAndSettle(entry);
    for (final query in ['示例终点', '290000100018']) {
      await submitQuery(tester, query);
      await tester.tapAndSettle(find.widgetWithText(ListTile, query).first);
      expect(controller.knowledgeCityStation, '示例终点');
      final station = find.text('示例终点');
      expect(station.hitTestable(), findsOneWidget);
      expect(
        tester.getTopLeft(station).dy,
        greaterThan(tester.getRect(entry).bottom),
      );
      if (query == '290000100018') {
        expect(find.text('匹配编码 $query').hitTestable(), findsOneWidget);
        expect(find.text('来源字段 M0.i0.a').hitTestable(), findsOneWidget);
      }
      await tester.popAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, query);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('手动开合线路保留搜索高亮和编码来源，不重复定位或自动展开', (tester) async {
    await openKnowledge(tester, () async => index);
    await tester.tapAndSettle(entry);
    const code = '1000010001';
    await submitQuery(tester, code);
    await tester.tapAndSettle(find.widgetWithText(ListTile, code));
    final first = find.byValueKey('knowledge-line-toggle-TU:0');
    final second = find.byValueKey('knowledge-line-toggle-TU:1');
    final row = find.byValueKey('knowledge-city-station-TU:0:0');
    void expectMatch() {
      expect(row.descendant(find.text('站1')), findsOneWidget);
      expect(row.descendant(find.text('匹配编码 $code')), findsOneWidget);
      expect(row.descendant(find.text('来源字段 M0.i0.a')), findsOneWidget);
      final tokens = Theme.of(tester.element(row)).extension<GalleryTokens>()!;
      expect(
        (tester.widget<Container>(row).decoration! as BoxDecoration).color,
        tokens.tone,
      );
    }

    expectMatch();
    final initial = tester.getTopLeft(first).dy;
    await tester.dragAndSettle(second, const Offset(0, 120));
    final moved = tester.getTopLeft(first).dy;
    expect(moved, greaterThan(initial));
    await tester.tapAndSettle(second);
    expect(find.text('站2'), findsOneWidget);
    expectMatch();
    expect(tester.getTopLeft(first).dy, closeTo(moved, .1));

    await tester.tapAndSettle(first);
    await tester.tapAndSettle(second);
    expect(row, findsNothing);
    await tester.tapAndSettle(first);
    expectMatch();
    expect(tester.getTopLeft(first).dy, closeTo(moved, .1));
  });

  testWidgets('同城三层搜索各自保留开合、命中和滚动位置，正常重进仍记住外层展开', (tester) async {
    final controller = await openKnowledge(tester, () async => index);
    const code = '1000010001';
    final first = find.byValueKey('knowledge-line-toggle-TU:0');
    final second = find.byValueKey('knowledge-line-toggle-TU:1');
    final match = find.text('匹配编码 $code');

    Future<void> openMatch() async {
      await tester.tapAndSettle(entry);
      await submitQuery(tester, code);
      await tester.tapAndSettle(find.widgetWithText(ListTile, code));
      expect(match.hitTestable(), findsOneWidget);
    }

    Future<void> backThroughSearch() async {
      await tester.popAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, code);
      await tester.popAndSettle();
    }

    await openMatch();
    final city = controller.selectedKnowledgeCity!;
    final initialY = tester.getTopLeft(first).dy;
    await tester.dragAndSettle(second, const Offset(0, 120));
    final savedY = tester.getTopLeft(first).dy;
    expect(savedY, greaterThan(initialY));
    await openMatch();
    await tester.tapAndSettle(first);
    await tester.tapAndSettle(second);
    expect(match, findsNothing);
    expect(find.text('站2'), findsOneWidget);

    await openMatch();
    expect(find.text('站2'), findsOneWidget);
    await backThroughSearch();
    expect(match, findsNothing);
    expect(find.text('站2'), findsOneWidget);
    await backThroughSearch();
    expect(match.hitTestable(), findsOneWidget);
    expect(find.text('来源字段 M0.i0.a'), findsOneWidget);
    expect(find.text('站2'), findsNothing);
    expect(tester.getTopLeft(first).dy, closeTo(savedY, .1));

    await backThroughSearch();
    controller.openKnowledgeCity(city);
    await tester.pumpAndSettle();
    expect(find.text('站1'), findsOneWidget);
    expect(find.text('站2'), findsNothing);
    expect(match, findsNothing);
  });

  testWidgets('nested knowledge cities retain their own route selection', (
    tester,
  ) async {
    final controller = await openKnowledge(tester, () async => index);
    final shanghai = index
        .search('290000100018')[GalleryKnowledgeKind.code]!
        .first;
    final beijing = index.cities.firstWhere(
      (city) => city.system == 'TU' && city.code == '1000',
    );
    controller.openKnowledgeResult(shanghai);
    await tester.pumpAndSettle();
    await tester.tapAndSettle(entry);
    controller.openKnowledgeCity(GalleryKnowledgeCityView.fromCity(beijing));
    await tester.pumpAndSettle();
    expect(controller.selectedKnowledgeCity?.code, '1000');
    final toggle = find.byValueKey('knowledge-line-toggle-TU:0');
    await tester.tapAndSettle(toggle);
    expect(find.text('站1'), findsOneWidget);
    await tester.tapAndSettle(entry);
    controller.openKnowledgeCity(
      GalleryKnowledgeCityView.fromCity(shanghai.city),
    );
    await tester.pumpAndSettle();
    expect(find.text('示例终点'), findsOneWidget);
    await tester.tapAndSettle(toggle);
    expect(find.text('示例终点'), findsNothing);
    await tester.popAndSettle();
    await tester.popAndSettle();
    expect(controller.selectedKnowledgeCity?.code, '1000');
    expect(find.text('站1'), findsOneWidget);
    await tester.popAndSettle();
    await tester.popAndSettle();
    expect(controller.selectedKnowledgeCity?.code, '2900');
    expect(controller.knowledgeCityCode, '290000100018');
    expect(find.text('匹配编码 290000100018'), findsOneWidget);
  });

  testWidgets('query changes immediately retire tappable results', (
    tester,
  ) async {
    await openKnowledge(tester, () async => index);
    await tester.tapAndSettle(entry);
    await tester.enterText(input, '290000100018');
    await tester.pump(const Duration(milliseconds: 280));
    await tester.pumpAndSettle();
    final old = find.widgetWithText(ListTile, '290000100018');
    expect(old.hitTestable(), findsWidgets);
    await tester.enterText(input, '北京');
    await tester.pump(const Duration(milliseconds: 50));
    expect(old, findsNothing);
    await tester.pump(const Duration(milliseconds: 230));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile).hitTestable(), findsWidgets);
  });

  testWidgets('a route without station data shows an unknown count in search', (
    tester,
  ) async {
    await openKnowledge(tester, () async => index);
    await tester.tapAndSettle(entry);
    await submitQuery(tester, '100030010');
    final line = find.text('线路 · CU\n北京市 · 站点未知');
    expect(line, findsOneWidget);
    await tester.tapAndSettle(line);
    expect(find.text('站点未知').hitTestable(), findsWidgets);
  });

  testWidgets(
    'a code without a line opens its city and shows the matched code',
    (tester) async {
      final controller = await openKnowledge(tester, () async => index);
      await tester.tapAndSettle(entry);
      await submitQuery(tester, '51802');
      await tester.tapAndSettle(find.widgetWithText(ListTile, '51802'));
      expect(controller.page, GalleryPage.knowledgeCity);
      expect(controller.selectedKnowledgeCity?.code, '5840');
      expect(controller.knowledgeCityLine, isNull);
      expect(find.text('51802').hitTestable(), findsOneWidget);
      await tester.popAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, '51802');
    },
  );

  testWidgets(
    'search debounces, preserves focus on theme changes and routes to the exact station',
    (tester) async {
      mockGalleryWallpaper(tester, () => const Color(0xff497253));
      var loads = 0;
      final controller = await openKnowledge(tester, () async {
        loads++;
        return index;
      });
      expect(
        tester.getTopLeft(entry).dy,
        greaterThan(tester.getTopLeft(find.text('知识库')).dy),
      );
      expect(
        tester.getTopLeft(entry).dy,
        lessThan(tester.getTopLeft(find.text('交通联合 TU')).dy),
      );
      expect(tester.getSize(entry).height, 52);
      await tester.tapAndSettle(entry);
      expect(find.text('查找知识库'), findsOneWidget);
      final field = tester.widget<TextField>(input);
      expect(field.focusNode!.hasFocus, isTrue);
      await tester.enterText(input, '290000100018');
      await tester.pump(const Duration(milliseconds: 279));
      expect(loads, 0);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      expect(loads, 1);

      final initialRect = tester.getRect(input);
      for (final palette in [
        'blue',
        'teal',
        'violet',
        'rose',
        'amber',
        'mist',
      ]) {
        for (final mode in [ThemeMode.light, ThemeMode.dark]) {
          controller.update(() {
            controller.monet = false;
            controller.palette = palette;
            controller.themeMode = mode;
          });
          await tester.pumpAndSettle();
          final current = tester.widget<TextField>(input);
          final tokens = Theme.of(tester.element(input))
              .extension<GalleryTokens>()!;
          expect(current.decoration!.fillColor, tokens.inputContainer);
          expect(
            current.decoration!.focusedBorder!.borderSide.color,
            tokens.inputFocusedOutline,
          );
          expect(current.controller, same(field.controller));
          expect(current.focusNode!.hasFocus, isTrue);
          expect(tester.getRect(input), initialRect);
        }
      }
      controller.update(() => controller.monet = true);
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(input)).extension<GalleryTokens>()!.dynamic,
        isTrue,
      );
      expect(
        tester.widget<TextField>(input).controller,
        same(field.controller),
      );
      expect(field.focusNode!.hasFocus, isTrue);
      expect(loads, 1);
      await tester.tapAndSettle(
        find.widgetWithText(ListTile, '290000100018').first,
      );
      // US-008：编码结果并入二级城市页，不再有站点详情页（spec §2.1/§12）。
      expect(controller.page, GalleryPage.knowledgeCity);
      expect(controller.knowledgeCityLine, '10号线');
      expect(controller.knowledgeCityStation, '示例终点');
      expect(controller.knowledgeCityCode, '290000100018');
      expect(find.text('匹配编码 290000100018'), findsOneWidget);
      expect(find.text('来源字段 M0.i0.a'), findsOneWidget);
      expect(find.text('示例终点'), findsOneWidget);
      final city = controller.selectedKnowledgeCity!;
      final lineIndex = city.lines.indexWhere(
        (line) => line.name == controller.knowledgeCityLine,
      );
      final stationIndex = city.lines[lineIndex].stations.indexWhere(
        (station) => station.name == '示例终点',
      );
      expect(stationIndex, greaterThanOrEqualTo(0));
      final row = find.byValueKey(
        'knowledge-city-station-${city.system}:$lineIndex:$stationIndex',
      );
      expect(row, findsOneWidget);
      final tokens = Theme.of(tester.element(row)).extension<GalleryTokens>()!;
      expect(
        (tester.widget<Container>(row).decoration! as BoxDecoration).color,
        tokens.tone,
      );
      await tester.popAndSettle();
      expect(controller.page, GalleryPage.knowledgeSearch);
      expect(tester.widget<TextField>(input).controller!.text, '290000100018');
      await tester.tapAndSettle(find.byTooltip('清除搜索'));
      expect(find.text('查找知识库'), findsOneWidget);
      expect(find.byTooltip('清除搜索'), findsNothing);
      await tester.tapAndSettle(find.byTooltip('返回'));
      expect(controller.page, GalleryPage.knowledge);
      expect(entry, findsOneWidget);
    },
  );

  testWidgets(
    'city and line results keep the search query and scroll when popping',
    (tester) async {
      final controller = await openKnowledge(tester, () async => index);
      await tester.tapAndSettle(entry);
      await tester.enterText(input, '上海');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pumpAndSettle();
      await tester.tapAndSettle(find.widgetWithText(ListTile, '上海').first);
      expect(controller.page, GalleryPage.knowledgeCity);
      expect(controller.selectedKnowledgeCity?.name, '上海');
      expect(controller.knowledgeCityLine, isNull);
      expect(find.text('城市编码'), findsOneWidget);
      await tester.popAndSettle();
      expect(controller.page, GalleryPage.knowledgeSearch);
      await tester.enterText(input, '号线');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pumpAndSettle();
      final results = find.byValueKey('knowledge-search-results');
      final scroll = tester.widget<ListView>(results).controller!;
      await tester.dragAndSettle(results, const Offset(0, -420));
      final saved = scroll.offset;
      expect(saved, greaterThan(0));
      final visible = results.descendant(find.byType(ListTile)).hitTestable();
      // 线路结果定位到城市详情页，并预先展开目标线路（US-008）。
      final lineTitle = tester
          .getSemantics(visible.first)
          .label
          .split('\n')
          .first;
      await tester.tapAndSettle(visible.first);
      expect(controller.page, GalleryPage.knowledgeCity);
      expect(controller.knowledgeCityLine, lineTitle);
      final city = controller.selectedKnowledgeCity!;
      expect(
        controller.knowledgeExpanded,
        contains(
          GalleryKnowledgeLineView.idFor(city.system, city.code, lineTitle),
        ),
      );
      await tester.popAndSettle();
      expect(controller.page, GalleryPage.knowledgeSearch);
      expect(scroll.offset, closeTo(saved, .1));
      expect(tester.widget<TextField>(input).controller!.text, '号线');
    },
  );

  testWidgets(
    'search retains the input after an error and supports immediate IME submission',
    (tester) async {
      var attempts = 0;
      await openKnowledge(tester, () async {
        if (++attempts == 1) throw const FormatException('package unavailable');
        return index;
      });
      await tester.tapAndSettle(entry);
      await submitQuery(tester, '不存在的站点编号码');
      expect(find.text('知识库暂时无法搜索'), findsOneWidget);
      expect(tester.widget<TextField>(input).controller!.text, '不存在的站点编号码');
      await tester.tapAndSettle(find.text('重试'));
      expect(find.text('没有找到相关内容'), findsOneWidget);
      expect(attempts, 2);
    },
  );

  test('declared counts only affect the matching system and city', () {
    final index = gallerySearchFixture();
    final city = index.cities.firstWhere((c) => c.code == '2900');
    index.applyDeclaredLineCounts({
      'tu': {'2900': 42},
    });
    expect(GalleryKnowledgeCityView.fromCity(city).lineCount, 42);
    expect(
      index.cities
          .where((c) => c.system == 'CU')
          .every((c) => c.declaredLineCount == null),
      isTrue,
    );
  });
}
