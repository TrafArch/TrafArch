import 'package:flutter/services.dart';

/// Creates the Android Keystore attestation exchange payload without sending it.
/// The receiving server is responsible for enforcing hardware-backed attestation.
class AndroidKeyAttestationClient {
  const AndroidKeyAttestationClient();

  static const _channel = MethodChannel(
    'transit_card_analyzer/android_key_attestation',
  );

  /// [challenge] is the server's unpadded base64url encoding of 32 bytes.
  /// Returns the challenge, leaf-first base64 DER chain, and base64 DER proof.
  Future<Map<String, Object>> createExchangePayload(String challenge) async {
    final payload = await _channel.invokeMapMethod<String, Object>(
      'createExchangePayload',
      {'challenge': challenge},
    );
    if (payload == null ||
        payload['challenge'] != challenge ||
        payload['certificateChain'] is! List ||
        payload['proof'] is! String) {
      throw const FormatException('Invalid Android key attestation payload.');
    }
    return {
      'challenge': challenge,
      'certificateChain': List<String>.from(
        payload['certificateChain'] as List,
      ),
      'proof': payload['proof'] as String,
    };
  }
}
