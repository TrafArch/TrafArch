import 'package:flutter_test/flutter_test.dart';

/// Archive and NFC workers deliver events on the real event loop. Advance it
/// alongside Flutter's simulated frame clock until the requested UI is ready.
Future<void> pumpUntilGalleryReady(
  WidgetTester tester,
  bool Function() ready,
  String reason,
) async {
  const step = Duration(milliseconds: 20);
  await tester.pump();
  for (var attempt = 0; attempt < 250 && !ready(); attempt++) {
    await tester.runAsync(() => Future<void>.delayed(step));
    await tester.pump(step);
  }
  expect(ready(), isTrue, reason: reason);
}
