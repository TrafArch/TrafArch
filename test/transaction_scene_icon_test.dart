import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/transit_analysis/transaction_scene.dart';
import 'package:transit_card_analyzer/features/trips/journey_transport_icon.dart';
import 'package:transit_card_analyzer/features/trips/transaction_scene_icon.dart';
import 'package:transit_card_analyzer/features/trips/trip_filters.dart';

void main() {
  testWidgets('all scene icons have a label and respect the ticket size', (
    tester,
  ) async {
    for (final scene in TransactionScene.values) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(child: TransactionSceneIcon(scene: scene, size: 23)),
        ),
      );
      expect(
        tester.getSize(find.byType(TransactionSceneIcon)),
        const Size.square(23),
      );
      expect(find.bySemanticsLabel(scene.label), findsOneWidget);
    }
  });

  testWidgets('specific rail vehicles bypass city logos but keep ticket ink', (
    tester,
  ) async {
    for (final scene in [
      TransactionScene.maglev,
      TransactionScene.monorail,
      TransactionScene.railway,
      TransactionScene.lightRail,
      TransactionScene.tram,
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: JourneyTransportIcon(
              mode: TripModeFilter.rail,
              cityLabel: '测试市',
              isCrossCity: false,
              scene: scene,
              fallbackColor: Colors.amber,
              size: 23,
            ),
          ),
        ),
      );
      final icon = tester.widget<TransactionSceneIcon>(
        find.byType(TransactionSceneIcon),
      );
      expect(icon.scene, scene);
      expect(icon.color, Colors.amber);
      expect(icon.size, 23);
      expect(find.byIcon(Icons.subway_outlined), findsNothing);
    }
  });

  testWidgets('facility fallback and generic cross-city rail are retained', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Row(
          children: [
            JourneyTransportIcon(
              mode: TripModeFilter.bus,
              cityLabel: '重庆',
              isCrossCity: false,
              fallbackIcon: Icons.escalator_outlined,
            ),
            JourneyTransportIcon(
              mode: TripModeFilter.rail,
              cityLabel: '测试市',
              isCrossCity: true,
              scene: TransactionScene.metro,
            ),
            TransactionSceneIcon(scene: TransactionScene.other),
            TransactionSceneIcon(scene: TransactionScene.unknown),
          ],
        ),
      ),
    );
    expect(find.byIcon(Icons.escalator_outlined), findsOneWidget);
    expect(find.byIcon(Icons.subway_outlined), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz), findsOneWidget);
    expect(find.byIcon(Icons.help_outline), findsOneWidget);
  });
}
