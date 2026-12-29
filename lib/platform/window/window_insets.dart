import 'package:flutter/services.dart';

/// Android reports the gesture bar through navigation and mandatory-gesture
/// insets. Flutter's viewPadding can miss the larger of those values.
abstract final class WindowInsets {
  static const channel = MethodChannel('transit_card_analyzer/window_insets');

  /// Bottom inset in physical pixels. Missing plugins and non-Android hosts
  /// report 0 so layout falls back to Flutter's own MediaQuery insets.
  static Future<double> bottomPhysicalPixels() async {
    try {
      final value = await channel.invokeMethod<num>('bottomInset');
      return value?.toDouble() ?? 0;
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
    }
  }
}
