import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/trips/journey_transport_icon.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/gallery/gallery_design.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_back_gesture.dart';
import 'support/gallery_async.dart';
import 'support/gallery_fixture.dart';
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
            cityLabel: '北京市',
            isCrossCity: crossCity,
            size: 23,
            fallbackIcon: Icons.train_outlined,
            fallbackColor: Colors.teal,
          ),
        ),
      ),
    );
    await tester.mountAndSettle(badge());
    final fallback = find.byIcon(Icons.train_outlined);
    expect(tester.widget<Icon>(fallback).color, Colors.teal);
    expect(tester.widget<Icon>(fallback).size, 23);
    expect(find.byType(SvgPicture), findsNothing);

    await tester.runAsync(() async {
      final bytes = visualFixture(work, cityName: '北京');
      await installDownloadedVisualPack(
        revision: 1,
        sha256: sha256.convert(bytes).toString(),
        sqliteBytes: bytes,
      );
    });
    expect(downloadedVisualChanges.value, 1);
    await tester.waitUntil(
      () => find.byType(SvgPicture).evaluate().isNotEmpty,
      '启用视觉包后已挂载的同城行程应刷新地铁标识',
    );
    expect(tester.widget<SvgPicture>(find.byType(SvgPicture)).height, 23);
    await tester.mountAndSettle(badge(crossCity: true));
    expect(find.byType(SvgPicture), findsNothing);
    expect(fallback, findsOneWidget);

    // The premium treatment must keep the actual metro company mark and
    // normal travel-mode typography, including the city and foreign badge.
    final controller = sampleGalleryController()
      ..hasRead = true
      ..navigate(GalleryPage.trips);
    addTearDown(controller.dispose);
    final rail = {
      ...controller.trips.first,
      'city': '北京',
      'kind': 'rail',
      'entryLine': '大兴机场线',
      'exitLine': '大兴机场线',
      'amount': '-¥50.00',
      'foreign': true,
      'isCrossCity': false,
    };
    controller.trips
      ..clear()
      ..add(rail);
    await tester.mountAndSettle(GalleryApp(controller: controller));
    final mark = find.descendant(
      of: find.byType(JourneyTransportIcon),
      matching: find.byType(SvgPicture),
    );
    expect(find.byType(JourneyTransportIcon), findsOneWidget);
    await tester.waitUntil(() => mark.evaluate().isNotEmpty, '普通票应显示北京地铁公司标志');
    final original = tester.widget<SvgPicture>(mark);
    expect(original.colorFilter, isNull);
    const goldLogo = ColorFilter.mode(Color(0xFFFFE1A1), BlendMode.srcIn);
    final foilMark = find.byKey(const ValueKey('business-foil-emblem'));
    expect(foilMark, findsNothing);
    final mode = find.text('轨道交通');
    final normal = tester.widget<Text>(mode).style!;
    controller.update(
      () => controller.trips[0] = {...rail, 'seatLabel': '商务座'},
    );
    await tester.pumpTicketTransition();
    expect(find.byKey(const ValueKey('trip-vip-ticket')), findsOneWidget);
    expect(find.text('异地用卡'), findsOneWidget);
    expect(find.text('北京'), findsOneWidget);
    expect(mode, findsOneWidget);
    final premium = tester.widget<Text>(mode).style!;
    expect(premium.fontSize, GalleryJourneyTypography.mode.fontSize);
    expect(premium.fontWeight, normal.fontWeight);
    expect(premium.height, normal.height);
    await tester.waitUntil(() => mark.evaluate().isNotEmpty, '商务座应沿用北京地铁公司标志');
    final vip = tester.widget<SvgPicture>(mark);
    expect(vip.colorFilter, goldLogo);
    expect(foilMark, findsOneWidget);
    final foilSvg = find.descendant(
      of: foilMark,
      matching: find.byType(SvgPicture),
    );
    expect(tester.widget<SvgPicture>(foilSvg).key, original.key);
    expect(tester.widget<SvgPicture>(foilSvg).colorFilter, isNull);
    expect(
      tester.getCenter(foilMark).dx,
      greaterThan(tester.getCenter(mode).dx),
    );
    expect(tester.getSize(foilMark).width, greaterThan(3 * original.width!));
    expect(
      find.descendant(of: foilMark, matching: find.byType(ClipPath)),
      findsWidgets,
    );
    expect(vip.key, original.key);
    expect(vip.width, original.width);
    expect(vip.height, original.height);
    expect(tester.getTopLeft(mark).dx, lessThan(tester.getTopLeft(mode).dx));
    expect(tester.getCenter(mode).dy, closeTo(tester.getCenter(mark).dy, 1));
    final seat = find.text('商务座');
    final foreign = find.text('异地用卡');
    final plane = find.byIcon(Icons.flight_takeoff_rounded);
    expect(
      tester.getTopLeft(plane).dx - tester.getTopRight(find.text('北京')).dx,
      inInclusiveRange(7, 16),
    );
    expect(tester.getCenter(seat).dy, closeTo(tester.getCenter(mode).dy, 1));
    expect(tester.getCenter(seat).dy, closeTo(tester.getCenter(foreign).dy, 1));
    expect(
      tester.getTopRight(seat).dx,
      lessThan(tester.getTopLeft(foreign).dx),
    );
    expect(find.textContaining('VIP'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('VIP')), findsNothing);
    expect(find.bySemanticsLabel(RegExp('商务座')), findsWidgets);
    final ticket = find.byKey(const ValueKey('trip-vip-ticket'));
    final fare = find.descendant(of: ticket, matching: find.text('-¥50.00'));
    expect(fare, findsOneWidget);
    expect(
      find.descendant(of: ticket, matching: find.byType(Divider)),
      findsNothing,
    );
    expect(
      tester.getTopRight(fare).dx,
      closeTo(tester.getTopRight(ticket).dx - 15, 1),
    );
    expect(
      tester.getTopRight(fare).dy,
      greaterThan(tester.getBottomRight(foreign).dy),
    );
    final start = tester.getTopLeft(plane);
    controller.update(
      () => controller.trips[0] = {...controller.trips.first, 'foreign': false},
    );
    await tester.pumpTicketTransition();
    expect(foreign, findsNothing);
    expect(tester.getTopLeft(plane), start);
    expect(tester.getCenter(fare).dy, closeTo(tester.getCenter(seat).dy, 1));
    expect(
      tester.getTopLeft(fare).dx,
      greaterThan(tester.getTopRight(seat).dx),
    );
    expect(
      tester.getTopRight(fare).dx,
      closeTo(tester.getTopRight(ticket).dx - 15, 1),
    );
    // A new overlay subtree must use the verified logo on its first frame.
    void expectFlyingLogo() {
      final flight = find.byKey(const ValueKey('trip-flight-ticket'));
      final flyingLogo = find.descendant(of: flight, matching: mark);
      expect(find.descendant(of: flight, matching: foilMark), findsOneWidget);
      expect(flyingLogo, findsOneWidget);
      expect(tester.widget<SvgPicture>(flyingLogo).key, original.key);
      expect(tester.widget<SvgPicture>(flyingLogo).colorFilter, goldLogo);
      expect(
        find.descendant(
          of: flight,
          matching: find.byIcon(Icons.train_outlined),
        ),
        findsNothing,
      );
    }

    await tester.tapAndPump(ticket);
    expectFlyingLogo();
    await tester.pumpTicketTransition();
    final summary = find.byKey(const ValueKey('trip-vip-summary'));
    expect(find.descendant(of: summary, matching: foilMark), findsOneWidget);
    final detailLogo = find.descendant(of: summary, matching: mark);
    expect(tester.widget<SvgPicture>(detailLogo).colorFilter, goldLogo);
    await tester.previewBackSwipe(.4);
    expectFlyingLogo();
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpTicketTransition();
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pumpTicketTransition();
    expect(foilMark, findsOneWidget);
    expect(tester.widget<SvgPicture>(foilSvg).key, original.key);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(highContrast: true);
    await tester.pumpTicketTransition();
    expect(foilMark, findsNothing);
    expect(tester.widget<SvgPicture>(mark).key, original.key);
    expect(tester.widget<SvgPicture>(mark).colorFilter, goldLogo);
    controller.update(() => controller.trips[0] = rail);
    await tester.pumpTicketTransition();
    expect(tester.widget<SvgPicture>(mark).colorFilter, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
