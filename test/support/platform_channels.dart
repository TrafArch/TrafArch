import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_models.dart';
import 'package:transit_card_analyzer/platform/nfc/nfc_service.dart';

/// A channel for screens that do not start a real NFC session.
class IdleNfcChannel implements NfcChannel {
  @override
  Future<NfcScanResult?> scanOnce() async => null;

  @override
  Future<void> stopScan() async {}

  @override
  Future<List<int>> transceive(List<int> apdu) async => const [0x6A, 0x82];
}

void _observePlatform(WidgetTester tester, void Function(MethodCall) record) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    record(call);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

List<Object?> interceptHaptics(WidgetTester tester) {
  final haptics = <Object?>[];
  _observePlatform(tester, (call) {
    if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
  });
  return haptics;
}

List<String> interceptClipboard(WidgetTester tester) {
  final copies = <String>[];
  _observePlatform(tester, (call) {
    if (call.method == 'Clipboard.setData') {
      copies.add((call.arguments as Map)['text'] as String);
    }
  });
  return copies;
}

/// Look up the last style on demand as system bars change between frames.
Map<dynamic, dynamic> Function() interceptSystemStyle(WidgetTester tester) {
  final calls = <MethodCall>[];
  _observePlatform(tester, calls.add);
  return () =>
      calls
              .lastWhere(
                (call) => call.method == 'SystemChrome.setSystemUIOverlayStyle',
              )
              .arguments
          as Map<dynamic, dynamic>;
}
