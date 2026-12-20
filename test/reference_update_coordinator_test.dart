import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/reference_data/application/reference_update_coordinator.dart';
import 'package:transit_card_analyzer/features/reference_data/visual_update_service.dart';

void main() {
  test(
    'startup and manual share one round; a failed stream does not stop it',
    () async {
      final ready = Completer<void>();
      final calls = <ReferenceUpdateStream>[];
      const order = [
        ReferenceUpdateStream.tu,
        ReferenceUpdateStream.cu,
        ReferenceUpdateStream.visuals,
      ];
      final updates = ReferenceUpdateCoordinator((stream) async {
        calls.add(stream);
        return switch (stream) {
          ReferenceUpdateStream.tu => throw const VisualUpdateException(
            VisualUpdateFailure.gateway,
          ),
          ReferenceUpdateStream.cu => VisualUpdateResult.upToDate,
          ReferenceUpdateStream.visuals => VisualUpdateResult.updated,
        };
      }, prepare: () => ready.future);
      addTearDown(updates.dispose);

      final startup = updates.checkAtStartup();
      final manual = updates.check();
      expect(updates.check(), same(manual));
      await Future<void>.delayed(Duration.zero);
      expect(calls, isEmpty);
      ready.complete();
      expect(await manual, ['TU：更新服务暂不可用', 'CU：已是最新', '视觉库：已更新']);
      await startup;
      await updates.checkAtStartup();
      expect(calls, order);
      await updates.check();
      expect(calls, [...order, ...order]);
    },
  );

  test('disposing the app stops remaining streams', () async {
    final entered = Completer<void>();
    final pending = Completer<VisualUpdateResult>();
    final calls = <ReferenceUpdateStream>[];
    final updates = ReferenceUpdateCoordinator((stream) {
      calls.add(stream);
      entered.complete();
      return pending.future;
    });
    final check = updates.check();
    await entered.future;
    updates.dispose();
    pending.complete(VisualUpdateResult.upToDate);
    await check;
    expect(calls, [ReferenceUpdateStream.tu]);
  });
}
