import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_data.dart';
import 'package:transit_card_analyzer/gallery/gallery_rail_line_catalog.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';

import 'support/gallery_async.dart';
import 'support/rail_visual_fixture.dart';

void main() {
  testWidgets('无徽章首页不读视觉包，行程徽章共用首次加载并独立刷新，注入的目录优先', (tester) async {
    final work = Directory.systemTemp.createTempSync('visual-badges-');
    addTearDown(() => work.deleteSync(recursive: true));
    final cache = Directory.fromUri(work.uri.resolve('visual-packs-v1/'));
    await tester.runAsync(() async {
      final bytes = visualFixture(work);
      await DownloadedVisualPackStore(() async => cache).install(
        revision: 12,
        sha256: sha256.convert(bytes).toString(),
        sqliteBytes: bytes,
      );
    });
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    var requests = 0;
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getApplicationSupportDirectory') requests++;
      return work.path;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final controller = GalleryController(
      GalleryData(
        jsonDecode(File('assets/gallery/fixtures.json').readAsStringSync())
            as GalleryRecord,
      ),
    );
    addTearDown(controller.dispose);
    controller.trips = [
      {
        ...controller.trips.first,
        'kind': 'rail',
        // Explicit endpoints without a city-wide logo request.
        'isCrossCity': true,
        'entryLine': '1号线',
        'exitLine': '2号线',
        'entryLineCity': {'system': 'tu', 'code': '0100', 'name': '下载城市'},
        'exitLineCity': {'system': 'cu', 'code': '9900', 'name': '下载城市'},
      },
    ];
    GalleryApp gallery([GalleryRailLineCatalog? override]) =>
        GalleryApp(controller: controller, railLineCatalog: override);
    await tester.pumpWidget(gallery());
    await tester.pumpAndSettle();
    expect(find.text('开始读取'), findsOneWidget);
    expect(requests, 0);
    controller.hasRead = true;
    controller.navigate(GalleryPage.trips);
    await tester.pumpAndSettle();
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    Finder icon(String end) => find.descendant(
      of: find.byKey(ValueKey('trip-$end-line-badge')),
      matching: find.byType(SvgPicture),
    );
    await pumpUntilGalleryReady(
      tester,
      () => icon('entry').evaluate().isNotEmpty,
      '首个徽章挂载后应显示已下载的图标',
    );
    expect(requests, 1);
    expect(icon('exit'), findsNothing);
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)), same(app));

    await tester.runAsync(() async {
      final bytes = visualFixture(work, secondLine: true);
      await installDownloadedVisualPack(
        revision: 13,
        sha256: sha256.convert(bytes).toString(),
        sqliteBytes: bytes,
      );
    });
    await tester.pumpAndSettle();
    expect(icon('exit'), findsOneWidget);
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)), same(app));
    await tester.pumpWidget(gallery(GalleryRailLineCatalog.empty()));
    await tester.pumpAndSettle();
    expect(icon('entry'), findsNothing);
    expect(icon('exit'), findsNothing);
    await tester.pumpWidget(gallery());
    expect(icon('entry'), findsOneWidget);
    expect(icon('exit'), findsOneWidget);
    expect(requests, 2);
    expect(tester.takeException(), isNull);
  });
}
