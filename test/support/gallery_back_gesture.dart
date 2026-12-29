import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> sendBackGesture(
  WidgetTester tester,
  String method, [
  double progress = 0,
  int swipeEdge = 0,
]) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec().encodeMethodCall(
      MethodCall(
        method,
        method == 'startBackGesture' || method == 'updateBackGestureProgress'
            ? {
                'touchOffset': <double>[5, 300],
                'progress': progress,
                'swipeEdge': swipeEdge,
              }
            : null,
      ),
    ),
    (_) {},
  );
  await tester.pump();
}
