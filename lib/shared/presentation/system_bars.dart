import 'package:flutter/services.dart';

/// The application paints both backdrops. Pick the higher-contrast icons
/// independently, including when a sheet covers only the navigation bar.
SystemUiOverlayStyle gallerySystemBars(
  Color background, {
  Color? navigationSurface,
}) {
  final dark = background.computeLuminance() < .179;
  final navDark = navigationSurface == null
      ? dark
      : navigationSurface.computeLuminance() < .179;
  return (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
      .copyWith(
        statusBarColor: const Color(0x00000000),
        systemStatusBarContrastEnforced: false,
        systemNavigationBarColor: const Color(0x00000000),
        systemNavigationBarDividerColor: const Color(0x00000000),
        systemNavigationBarContrastEnforced: false,
        systemNavigationBarIconBrightness: navDark
            ? Brightness.light
            : Brightness.dark,
      );
}
