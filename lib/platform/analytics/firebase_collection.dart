import 'package:flutter/services.dart';

abstract final class FirebaseCollection {
  static const _channel = MethodChannel('transit_card_analyzer/analytics');
  // Bound each acknowledgement, including the fallback stop. A late reply
  // must not resume an earlier choice after the gate has moved on.
  static const _replyTimeout = Duration(seconds: 3);

  static Future<bool> available() async {
    try {
      return await _channel
              .invokeMethod<bool>('isAvailable')
              .timeout(_replyTimeout) ==
          true;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> setEnabled(bool enabled) => _channel
      .invokeMethod<void>('setCollectionEnabled', enabled)
      .timeout(_replyTimeout);
}
