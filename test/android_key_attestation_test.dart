import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transit_card_analyzer/platform/attestation/android_key_attestation.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel(
    'transit_card_analyzer/android_key_attestation',
  );
  const client = AndroidKeyAttestationClient();
  const challenge = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('uses the attestation channel and preserves the wire payload', () async {
    const payload = {
      'challenge': challenge,
      'certificateChain': ['+/8=', 'MAMCAQA='],
      'proof': 'MAYCAQECAQI=',
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'createExchangePayload');
      expect(call.arguments, {'challenge': challenge});
      return payload;
    });
    expect(await client.createExchangePayload(challenge), payload);
  });

  test('rejects a response for a different challenge', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      return {
        'challenge': 'different',
        'certificateChain': ['AA=='],
        'proof': 'AA==',
      };
    });
    await expectLater(
      client.createExchangePayload(challenge),
      throwsFormatException,
    );
  });

  test('propagates native errors without a fallback', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'ATTESTATION_FAILED');
    });
    await expectLater(
      client.createExchangePayload(challenge),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'ATTESTATION_FAILED',
        ),
      ),
    );
  });
}
