import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/features/qr/presentation/qr_validity_view.dart';
import 'package:transit_card_analyzer/protocols/transit/qr/jt_t1179_qr_parser.dart';

import 'support/jt_t1179_sample.dart';

void main() {
  testWidgets('详情不重建时也会在生效和过期边界刷新', (tester) async {
    final clock = tester.binding.clock;
    final start = clock.now().add(const Duration(seconds: 2));
    final qr = JtT1179QrParser.parse(
      sampleQr(generated: start, validitySeconds: 3),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: QrValidityView(
          qr: qr,
          now: clock.now,
          builder: (value) => Text(value.name),
        ),
      ),
    );
    expect(find.text('pending'), findsOneWidget);
    await tester.pump(qr.generationTimeUtc.difference(clock.now()));
    expect(find.text('valid'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('expired'), findsOneWidget);
  });
}
