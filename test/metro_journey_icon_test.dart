import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/trips/journey_transport_icon.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';

import 'support/gallery_async.dart';
import 'support/rail_visual_fixture.dart';

void main() {
  testWidgets('a visual update replaces the fallback for local rail only', (
    tester,
  ) async {
    final work = Directory.systemTemp.createTempSync('metro-update-');
    addTearDown(() => work.deleteSync(recursive: true));
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathChannel, (_) async => work.path);
    addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
    // Complete the initial disk lookup before entering the widget's fake clock.
    await tester.runAsync(loadDownloadedVisualPack);
    Widget badge({bool crossCity = false}) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: JourneyTransportIcon(
            mode: TripModeFilter.rail,
            cityLabel: '示例市',
            isCrossCity: crossCity,
            size: 23,
            fallbackIcon: Icons.train_outlined,
            fallbackColor: Colors.teal,
          ),
        ),
      ),
    );
    await tester.pumpWidget(badge());
    await tester.pumpAndSettle();
    final fallback = find.byIcon(Icons.train_outlined);
    expect(tester.widget<Icon>(fallback).color, Colors.teal);
    expect(tester.widget<Icon>(fallback).size, 23);
    expect(find.byType(SvgPicture), findsNothing);

    await tester.runAsync(() async {
      final bytes = visualFixture(work, cityName: '示例');
      await installDownloadedVisualPack(
        revision: 1,
        sha256: sha256.convert(bytes).toString(),
        sqliteBytes: bytes,
      );
    });
    expect(downloadedVisualChanges.value, 1);
    await pumpUntilGalleryReady(
      tester,
      () => find.byType(SvgPicture).evaluate().isNotEmpty,
      '启用视觉包后已挂载的同城行程应刷新地铁标识',
    );
    expect(tester.widget<SvgPicture>(find.byType(SvgPicture)).height, 23);
    await tester.pumpWidget(badge(crossCity: true));
    await tester.pumpAndSettle();
    expect(find.byType(SvgPicture), findsNothing);
    expect(fallback, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
