import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_knowledge_index.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/gallery/gallery_theme.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_view.dart';
import 'support/rail_visual_fixture.dart';
import 'support/gallery_knowledge_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late GalleryRailLineCatalog railLineCatalog;
  late GalleryKnowledgeIndex searchData;
  setUpAll(() async {
    searchData = gallerySearchFixture();
    railLineCatalog = await loadRailVisualFixture(code: '1000', city: '北京');
    final data = railLineCatalog.downloadedLineSvg('1000/download.svg')!;
    await SvgBytesLoader(data).loadBytes(null);
  });

  GalleryRecord fixture() => galleryKnowledgeFixture();

  GalleryKnowledgeLineView line(
    String name, {
    int stations = 3,
    List<String> lineCodes = const [],
    List<List<String>> stationCodes = const [],
  }) => GalleryKnowledgeLineView(
    name: name,
    stations: [
      for (var i = 0; i < stations; i++)
        GalleryKnowledgeStationView(
          name: '本站$name-$i',
          codes: i < stationCodes.length ? stationCodes[i] : const [],
        ),
    ],
    codes: lineCodes,
  );

  GalleryKnowledgeCityView city({
    String name = '测试市',
    String code = '9999',
    int? lineCount,
    required List<GalleryKnowledgeLineView> lines,
  }) => GalleryKnowledgeCityView(
    system: 'TU',
    name: name,
    code: code,
    province: '测试省',
    lineCount: lineCount ?? lines.length,
    codeCount: 0,
    lines: lines,
    hasStationData: true,
  );

  Future<GalleryController> openCity(
    WidgetTester tester,
    GalleryKnowledgeCityView view,
  ) async {
    tester.useGallerySize(const Size(412, 892));
    final controller = GalleryController(GalleryData(fixture()))
      ..openKnowledgeCity(view);
    addTearDown(controller.dispose);
    await tester.mountAndSettle(
      GalleryApp(controller: controller, railLineCatalog: railLineCatalog),
    );
    return controller;
  }

  Finder card(int index) => find.byValueKey('knowledge-city-line-TU:$index');
  Finder toggle(int index) =>
      find.byValueKey('knowledge-line-toggle-TU:$index');
  Finder stationRow(int lineIndex, int stationIndex) =>
      find.byValueKey('knowledge-city-station-TU:$lineIndex:$stationIndex');
  Finder stationRowOf(String system, int lineIndex, int stationIndex) => find
      .byValueKey('knowledge-city-station-$system:$lineIndex:$stationIndex');

  double height(WidgetTester tester, int index) =>
      tester.getSize(card(index)).height;

  Finder lineIcon() => find.byWidgetPredicate(
    (widget) => widget is SvgPicture && widget.bytesLoader is SvgBytesLoader,
  );

  testWidgets('福州城市页在线路之前展示换乘依据，按体系区分同码城市', (tester) async {
    await openCity(
      tester,
      city(name: '福州市', code: '3910', lines: [line('1号线')]),
    );
    expect(find.text('换乘依据'), findsOneWidget);
    expect(find.textContaining('3–90 分钟'), findsOneWidget);
    expect(find.textContaining('公交、地铁刷卡均享 9 折'), findsOneWidget);
    expect(find.textContaining('公交转地铁：地铁再减 1 元'), findsOneWidget);
    expect(find.textContaining('地铁转公交、公交转公交：后程公交再减 0.5 元'), findsOneWidget);
    expect(find.textContaining('地铁按出闸时间'), findsOneWidget);
    expect(find.textContaining('重新计时'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('换乘依据')).dy,
      lessThan(tester.getTopLeft(card(0)).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('非福州 TU 城市不套用同码 CU 换乘规则', (tester) async {
    await openCity(tester, city(code: '3500', lines: []));
    expect(find.textContaining('地铁按出闸时间'), findsNothing);
  });

  testWidgets('a line icon replaces the name and keeps the line accessible', (
    tester,
  ) async {
    await openCity(
      tester,
      city(
        name: '北京市',
        code: '1000',
        lines: [
          line('1号线', lineCodes: ['0001'], stations: 1),
          line('99号线', stations: 1),
        ],
      ),
    );

    final icon = card(0).descendant(lineIcon());
    expect(icon, findsOneWidget);
    expect(find.text('1号线'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('1号线')), findsAtLeastNWidgets(1));
    expect(find.text('线路编码 0001'), findsOneWidget);
    expect(tester.getSize(icon).height, closeTo(24, .1));
    expect(find.text('99号线'), findsOneWidget);
    expect(card(1).descendant(find.byType(SvgPicture)), findsNothing);

    await tester.tapAndSettle(icon);
    expect(stationRow(0, 0), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a line card expands into stations with raw codes and collapses',
    (tester) async {
      await openCity(
        tester,
        city(
          lines: [
            line('1号线', lineCodes: ['L1'], stations: 3),
            line('2号线', stations: 2),
          ],
        ),
      );
      final collapsed = height(tester, 0);
      expect(collapsed, greaterThan(0));
      expect(stationRow(0, 0), findsNothing);
      expect(find.text('线路编号未知'), findsWidgets);

      await tester.tapAndSettle(toggle(0));
      expect(stationRow(0, 0), findsOneWidget);
      expect(find.text('本站1号线-0'), findsOneWidget);
      expect(height(tester, 0), greaterThan(collapsed));
      expect(
        tester
            .widget<AnimatedRotation>(
              card(0).descendant(find.byType(AnimatedRotation)),
            )
            .turns,
        .5,
      );
      // 站点没有编码时显示「编码未知」，不猜测、不留空白。
      expect(stationRow(0, 0).descendant(find.text('编码未知')), findsOneWidget);

      await tester.tapAndSettle(toggle(0));
      expect(stationRow(0, 0), findsNothing);
      expect(height(tester, 0), closeTo(collapsed, .1));
      expect(
        tester
            .widget<AnimatedRotation>(
              card(0).descendant(find.byType(AnimatedRotation)),
            )
            .turns,
        0,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('station codes keep their original spelling', (tester) async {
    await openCity(
      tester,
      city(
        lines: [
          line(
            '1号线',
            stations: 1,
            stationCodes: const [
              ['??-0001', '0900/未登记'],
            ],
          ),
        ],
      ),
    );
    await tester.tapAndSettle(toggle(0));
    expect(find.text('??-0001、0900/未登记'), findsOneWidget);
    expect(find.text('编码未知'), findsNothing);
  });

  testWidgets('each line card keeps its own expansion state', (tester) async {
    await openCity(
      tester,
      city(lines: [line('1号线', stations: 2), line('2号线', stations: 4)]),
    );
    await tester.tapAndSettle(toggle(0));
    await tester.tapAndSettle(toggle(1));
    expect(stationRow(0, 0), findsOneWidget);
    expect(stationRow(1, 3), findsOneWidget);
    final second = height(tester, 1);

    await tester.tapAndSettle(toggle(0));
    expect(stationRow(0, 0), findsNothing);
    // 收起一张卡不会改动另一张卡的展开状态与高度。
    expect(stationRow(1, 3), findsOneWidget);
    expect(height(tester, 1), closeTo(second, .1));
  });

  testWidgets('a rapid second tap retracts from the current height', (
    tester,
  ) async {
    await openCity(tester, city(lines: [line('1号线', stations: 6)]));
    final collapsed = height(tester, 0);
    await tester.tapAndPump(toggle(0), advanceMs: 90);
    final growing = height(tester, 0);
    expect(growing, greaterThan(collapsed));

    await tester.tapAndPump(toggle(0), advanceMs: 60);
    final retracting = height(tester, 0);
    expect(retracting, lessThan(growing));

    await tester.pumpAndSettle();
    expect(height(tester, 0), closeTo(collapsed, .1));
    expect(stationRow(0, 0), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion jumps straight to the target state', (
    tester,
  ) async {
    tester.disableGalleryAnimations();
    await openCity(tester, city(lines: [line('1号线', stations: 6)]));
    final collapsed = height(tester, 0);

    await tester.tapAndPump(toggle(0));
    expect(stationRow(0, 0), findsOneWidget);
    final expanded = height(tester, 0);
    expect(expanded, greaterThan(collapsed));
    await tester.pump(const Duration(milliseconds: 400));
    expect(height(tester, 0), closeTo(expanded, .1));

    await tester.tapAndPump(toggle(0));
    expect(stationRow(0, 0), findsNothing);
    expect(height(tester, 0), closeTo(collapsed, .1));
  });

  testWidgets('content of a closing card is no longer operable', (
    tester,
  ) async {
    await openCity(tester, city(lines: [line('1号线', stations: 5)]));
    await tester.tapAndSettle(toggle(0));
    final station = find.text('本站1号线-0');
    expect(station.hitTestable(), findsOneWidget);

    await tester.tapAndPump(toggle(0), advanceMs: 100);
    // 收起动画进行中内容仍在树里，但已退出触控与焦点。
    expect(station, findsOneWidget);
    expect(station.hitTestable(), findsNothing);
    final ignoring = tester.widget<IgnorePointer>(
      station.ancestor(find.byType(IgnorePointer)).first,
    );
    expect(ignoring.ignoring, isTrue);
    await tester.pumpAndSettle();
    expect(station, findsNothing);
  });

  Future<GalleryKnowledgeIndex> index() async => searchData;

  Future<GalleryController> openSearch(
    WidgetTester tester,
    GalleryKnowledgeIndex loaded,
  ) async {
    tester.useGallerySize(const Size(412, 892));
    final controller = GalleryController(GalleryData(fixture()))
      ..navigate(GalleryPage.knowledge);
    addTearDown(controller.dispose);
    await tester.mountAndSettle(
      GalleryApp(
        controller: controller,
        railLineCatalog: railLineCatalog,
        loadKnowledgeIndex: () async => loaded,
      ),
    );
    return controller;
  }

  testWidgets('a line search result opens the city page with that line open', (
    tester,
  ) async {
    final loaded = await index();
    final controller = await openSearch(tester, loaded);
    await tester.tapAndSettle(find.byValueKey('knowledge-search-entry'));
    await tester.enterText(find.byValueKey('knowledge-search-input'), '1号线');
    await tester.pump(const Duration(milliseconds: 280));
    await tester.pumpAndSettle();
    final result = lineIcon().ancestor(find.byType(ListTile));
    expect(result, findsOneWidget);
    expect(result.descendant(find.text('1号线')), findsNothing);
    await tester.tapAndSettle(result);

    expect(controller.page, GalleryPage.knowledgeCity);
    expect(controller.knowledgeCityLine, '1号线');
    final city = controller.selectedKnowledgeCity!;
    expect(city.code, '1000');
    final lineIndex = city.lines.indexWhere((line) => line.name == '1号线');
    expect(lineIndex, greaterThanOrEqualTo(0));
    // 定位滚动后吸顶头已收合（与首页一致）：城市名淡出，搜索条顶进标题栏
    // 且仍可点。
    expect(find.byValueKey('knowledge-city-search-position'), findsOneWidget);
    expect(find.text(city.name), findsNothing);
    expect(
      find.byValueKey('knowledge-search-entry').hitTestable(),
      findsOneWidget,
    );
    expect(stationRowOf(city.system, lineIndex, 0), findsOneWidget);
    expect(
      stationRowOf(city.system, lineIndex, 0).hitTestable(),
      findsOneWidget,
    );
    // 定位让出了吸顶头的收合高度：目标线路卡不被标题栏压住。
    expect(
      tester
          .getTopLeft(
            find.byValueKey('knowledge-city-line-${city.system}:$lineIndex'),
          )
          .dy,
      greaterThan(
        tester
            .getRect(find.byValueKey('knowledge-city-search-position'))
            .bottom,
      ),
    );
    // 其它线路保持收起：搜索定位不应把所有卡片一起展开。
    final other = lineIndex == 0 ? 1 : 0;
    expect(stationRowOf(city.system, other, 0), findsNothing);

    await tester.popAndSettle();
    expect(controller.page, GalleryPage.knowledgeSearch);
    expect(
      tester
          .widget<TextField>(find.byValueKey('knowledge-search-input'))
          .controller!
          .text,
      '1号线',
    );
  });

  testWidgets('a station search result opens and highlights that station', (
    tester,
  ) async {
    final loaded = await index();
    final controller = await openSearch(tester, loaded);
    await tester.tapAndSettle(find.byValueKey('knowledge-search-entry'));
    await tester.enterText(find.byValueKey('knowledge-search-input'), '示例终点');
    await tester.pump(const Duration(milliseconds: 280));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.widgetWithText(ListTile, '示例终点').first);

    expect(controller.page, GalleryPage.knowledgeCity);
    expect(controller.knowledgeCityStation, '示例终点');
    final city = controller.selectedKnowledgeCity!;
    final lineIndex = city.lines.indexWhere(
      (line) => line.name == controller.knowledgeCityLine,
    );
    final stationIndex = city.lines[lineIndex].stations.indexWhere(
      (station) => station.name == '示例终点',
    );
    expect(stationIndex, greaterThanOrEqualTo(0));
    final row = stationRowOf(city.system, lineIndex, stationIndex);
    expect(row, findsOneWidget);
    expect(row.hitTestable(), findsOneWidget);
    final tokens = Theme.of(tester.element(row)).extension<GalleryTokens>()!;
    expect(
      (tester.widget<Container>(row).decoration! as BoxDecoration).color,
      tokens.tone,
    );
  });

  testWidgets('the city page restores its scroll position after search', (
    tester,
  ) async {
    tester.useGallerySize(const Size(412, 892));
    final controller = GalleryController(GalleryData(fixture()))
      ..navigate(GalleryPage.knowledge);
    addTearDown(controller.dispose);
    await tester.mountAndSettle(
      GalleryApp(controller: controller, loadKnowledgeIndex: index),
    );
    final firstCard = find.byValueKey('knowledge-city-tu:0');
    await tester.tapAndSettle(firstCard);
    final city = controller.selectedKnowledgeCity!;
    final list = find.byStorageKey(
      'gallery-${controller.generation}-knowledge-city-${city.system}-${city.code}',
    );
    double offset() => tester
        .state<ScrollableState>(list.descendant(find.byType(Scrollable)).first)
        .position
        .pixels;

    await tester.dragAndSettle(list, const Offset(0, -260));
    final saved = offset();
    expect(saved, greaterThan(0));

    await tester.tapAndSettle(find.byValueKey('knowledge-search-entry'));
    expect(controller.page, GalleryPage.knowledgeSearch);
    await tester.tapAndSettle(find.byTooltip('返回'));
    expect(controller.page, GalleryPage.knowledgeCity);
    expect(offset(), closeTo(saved, .1));
  });

  testWidgets('long line lists build cards on demand and release stations', (
    tester,
  ) async {
    final controller = await openCity(
      tester,
      city(
        lines: [for (var i = 0; i < 240; i++) line('线路$i', stations: 2)],
        lineCount: 240,
      ),
    );
    final built = find.byWidgetPredicate((widget) {
      final key = widget.key;
      return key is ValueKey<String> &&
          key.value.startsWith('knowledge-city-line-TU:');
    });
    expect(built.evaluate().length, lessThan(240));
    expect(find.byValueKey('knowledge-city-line-TU:239'), findsNothing);
    final list = find.byStorageKey(
      'gallery-${controller.generation}-knowledge-city-TU-9999',
    );
    await tester.scrollGalleryTo(
      find.byValueKey('knowledge-city-line-TU:239'),
      400,
      within: list,
    );
    expect(find.byValueKey('knowledge-city-line-TU:239'), findsOneWidget);
  });

  testWidgets('a station heavy line only builds rows while expanded', (
    tester,
  ) async {
    await openCity(tester, city(lines: [line('长线', stations: 150)]));
    expect(stationRow(0, 149), findsNothing);
    await tester.tapAndSettle(toggle(0));
    expect(stationRow(0, 149), findsOneWidget);
    await tester.tapAndSettle(toggle(0));
    expect(stationRow(0, 149), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('a city with route rows but no station rows reports unknown', () {
    final support = Directory.systemTemp.createTempSync(
      'trafarch-knowledge-city-',
    );
    addTearDown(() => support.delete(recursive: true));
    final path = '${support.path}/tu-routes.sqlite';
    final database = sqlite3.open(path);
    try {
      database.execute(
        'CREATE TABLE regions (region_id INTEGER, region_code TEXT, '
        'region_name TEXT, province TEXT)',
      );
      database.execute(
        "INSERT INTO regions VALUES (1, '0999', '只有线路市', '测试省')",
      );
      database.execute(
        'CREATE TABLE region_aliases (region_id INTEGER, '
        'source_region_name TEXT)',
      );
      database.execute("INSERT INTO region_aliases VALUES (1, '线路别称')");
      database.execute(
        'CREATE TABLE all_records (region_id INTEGER, station_id INTEGER, '
        'line_name TEXT, station_name TEXT, source_key TEXT, source_field TEXT)',
      );
      database.execute(
        "INSERT INTO all_records VALUES "
        "(1, 1, '1号线', '', 'line-key', 'routes')",
      );
    } finally {
      database.close();
    }
    final loaded = GalleryKnowledgeIndex.fromPaths({'TU': path});
    expect(
      loaded.search('线路别称')[GalleryKnowledgeKind.city]!.single.city,
      same(loaded.cities.single),
    );
    final view = GalleryKnowledgeCityView.fromCity(loaded.cities.single);
    expect(view.lines, hasLength(1));
    expect(view.lines.single.codes, ['line-key']);
    expect(view.hasStationData, isFalse);
    expect(view.stationCount, isNull);
  });
}
