import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/domain/rail_visual_evidence.dart';
import 'package:transit_card_analyzer/features/trips/journey_transport_icon.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';
import 'package:transit_card_analyzer/services/downloaded_visual_pack.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_back_gesture.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_fixture.dart';
import 'support/rail_visual_fixture.dart';

void main() {
  testWidgets('operators follow endpoint order and one route visual snapshot', (
    tester,
  ) async {
    final work = Directory.systemTemp.createTempSync('operator-journey-');
    addTearDown(() => work.deleteSync(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => work.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.runAsync(() async {
      await loadDownloadedVisualPack();
      final bytes = visualOperatorFixture(work);
      await installDownloadedVisualPack(
        revision: 1,
        schemaVersion: 2,
        sha256: sha256.convert(bytes).toString(),
        sqliteBytes: bytes,
      );
    });
    final controller = sampleGalleryController()
      ..hasRead = true
      ..navigate(GalleryPage.trips);
    addTearDown(controller.dispose);
    final original = {
      ...controller.trips.first,
      'kind': 'rail',
      'oneWay': false,
      'city': '新城市',
      'isCrossCity': true,
    };
    const line = (protocol: 'TU', cityCode: '0100', lineCode: '000A');
    const other = (protocol: 'TU', cityCode: '0100', lineCode: '000B');
    const cuAlias = (protocol: 'CU', cityCode: '9900', lineCode: '110A');
    const unknown = (protocol: 'CU', cityCode: '0100', lineCode: '110A');
    void setTicket(
      List<JourneyRailVisualEndpoint> endpoints, {
      String? scene,
    }) => controller.update(
      () => controller.trips
        ..clear()
        ..add({...original, 'railVisualEndpoints': endpoints, 'scene': scene}),
    );
    setTicket([line, other]);
    await tester.mountAndSettle(GalleryApp(controller: controller));

    final lineLogo = find.byValueKey('trip-operator-$fixtureLineOperator');
    final cityLogo = find.byValueKey('trip-operator-$fixtureCityOperator');
    final logos = find.byValueKey('trip-operator-logos');
    final header = find.byType(JourneyTransportIcon);
    void expectPair(Finder scope, double size, double gap) {
      final first = scope.descendant(lineLogo);
      final second = scope.descendant(cityLogo);
      expect(tester.widget<SvgPicture>(first).width, size);
      expect(tester.widget<SvgPicture>(second).width, size);
      expect(
        tester.getTopLeft(second).dx - tester.getTopRight(first).dx,
        closeTo(gap, .01),
      );
    }

    expectPair(header, 23, 4);
    tester.view.physicalSize = const Size(350, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpTicketTransition();
    expectPair(header, 20, 3);

    setTicket([other, line]);
    await tester.pumpTicketTransition();
    expect(
      tester.getTopLeft(header.descendant(lineLogo)).dx -
          tester.getTopRight(header.descendant(cityLogo)).dx,
      closeTo(3, .01),
    );

    setTicket([line, cuAlias]);
    await tester.pumpTicketTransition();
    expect(lineLogo, findsOneWidget);
    expect(cityLogo, findsNothing);
    setTicket([unknown, line]);
    await tester.pumpTicketTransition();
    expect(lineLogo, findsOneWidget);
    expect(cityLogo, findsNothing);
    setTicket([unknown]);
    await tester.pumpTicketTransition();
    expect(logos, findsNothing);
    expect(
      header.descendant(find.byIcon(Icons.train_outlined)),
      findsOneWidget,
    );
    setTicket([other], scene: 'railway');
    await tester.pumpTicketTransition();
    expect(logos, findsNothing);
    setTicket([line], scene: 'railway');
    await tester.pumpTicketTransition();
    expect(lineLogo, findsOneWidget);

    tester.view.resetPhysicalSize();
    await tester.pumpTicketTransition();
    setTicket([line, other]);
    await tester.pumpTicketTransition();
    await tester.tapAndPump(find.byValueKey('trip-direction-arrow'));
    final flight = find.byValueKey('trip-flight-ticket');
    expect(flight.descendant(lineLogo), findsOneWidget);
    expect(flight.descendant(cityLogo), findsOneWidget);
    final visual = controller.navigationStack.last.tripVisual;
    expect(visual?.operators.map((mark) => mark.operatorId), [
      fixtureLineOperator,
      fixtureCityOperator,
    ]);
    await tester.pumpTicketTransition();

    // Replace the pack while the popup is open. The detail and reverse
    // flight must keep both original logos, not look up the new city default.
    await tester.runAsync(() async {
      final bytes = visualOperatorFixture(
        work,
        prepareOperators: (db) {
          db.execute('DELETE FROM line_operator_alias');
        },
      );
      await installDownloadedVisualPack(
        revision: 2,
        schemaVersion: 2,
        sha256: sha256.convert(bytes).toString(),
        sqliteBytes: bytes,
      );
    });
    await tester.pumpTicketTransition();
    expect(controller.navigationStack.last.tripVisual, same(visual));
    final detail = find.byValueKey('trip-flight-detail');
    expect(detail.descendant(lineLogo), findsOneWidget);
    expect(detail.descendant(cityLogo), findsOneWidget);
    await tester.previewBackSwipe(.4);
    expect(flight.descendant(lineLogo), findsOneWidget);
    expect(flight.descendant(cityLogo), findsOneWidget);
    await sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpTicketTransition();
    expect(lineLogo, findsNothing);
    expect(cityLogo, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
