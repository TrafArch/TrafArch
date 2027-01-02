import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/gallery/gallery_app.dart';
import 'package:transit_card_analyzer/gallery/gallery_controller.dart';

import 'support/gallery_actions.dart';
import 'support/gallery_finders.dart';
import 'support/gallery_fixture.dart';
import 'support/gallery_view.dart';

void main() {
  for (final kind in ['rail', 'other']) {
    testWidgets('$kind 票面与详情保留换乘和月累计，隐藏推测优惠和空白起算', (tester) async {
      final controller = sampleGalleryController();
      addTearDown(controller.dispose);
      tester.useGallerySize(const Size(390, 892));
      final trip = {
        ...controller.trips.first,
        'kind': kind,
        'sceneEvidence': '测试交易识别说明',
        'transferEvidence': '两次乘车间隔 40 分钟',
        'discountEvidence': '符合本地换乘规则，非实扣凭证',
        'discountStartEvidence': '   ',
        'monthlyEvidence': '卡内累计次数达到门槛',
      };
      controller.trips = [trip];
      controller.hasRead = true;
      controller.navigate(GalleryPage.trips);
      await tester.mountAndSettle(GalleryApp(controller: controller));
      expect(find.text('换乘'), findsOneWidget);
      expect(find.text('推测优惠'), findsNothing);
      expect(find.text('优惠'), findsNothing);
      expect(find.text('起算'), findsNothing);
      expect(find.text('月累计'), findsOneWidget);
      controller.showOverlay(GalleryOverlay.trip, trip: trip);
      await tester.pumpAndSettle();
      final surface = find.byValueKey('gallery-modal-surface');
      for (final label in ['换乘', '月累计']) {
        expect(surface.descendant(find.text(label)), findsOneWidget);
      }
      for (final label in [
        '推测优惠',
        '识别依据',
        '换乘依据',
        '推测优惠依据',
        '月累计依据',
        '测试交易识别说明',
        '两次乘车间隔 40 分钟',
        '符合本地换乘规则，非实扣凭证',
        '卡内累计次数达到门槛',
      ]) {
        expect(surface.descendant(find.text(label)), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
