import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../services/downloaded_visual_pack.dart';
import 'trip_filters.dart';

/// Uses the journey's resolved city, never the card issuer or a station-name guess.
class JourneyTransportIcon extends StatelessWidget {
  const JourneyTransportIcon({
    super.key,
    required this.mode,
    required this.cityLabel,
    required this.isCrossCity,
    this.size = 21,
    this.fallbackIcon,
    this.fallbackColor,
  });

  final TripModeFilter mode;
  final String? cityLabel;
  final bool isCrossCity;
  final double size;
  final IconData? fallbackIcon;
  final Color? fallbackColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Icon(
      fallbackIcon ??
          (mode == TripModeFilter.bus
              ? Icons.directions_bus_outlined
              : Icons.subway_outlined),
      color: fallbackColor ?? scheme.primary,
      size: size,
    );
    final city = _canonicalCity(cityLabel);
    if (mode != TripModeFilter.rail || isCrossCity || city == null) {
      return fallback;
    }
    return ValueListenableBuilder<int>(
      valueListenable: downloadedVisualChanges,
      builder: (context, _, _) => FutureBuilder<DownloadedVisualPack?>(
        future: loadDownloadedVisualPack(),
        // A new transition subtree gets a waiting frame even for a completed
        // future. Keep the already verified logo visible through that frame.
        initialData: downloadedVisualSnapshot.value,
        builder: (context, snapshot) {
          final svg = snapshot.data?.systemSvg(city);
          return svg == null
              ? fallback
              : SvgPicture.memory(
                  svg,
                  key: ObjectKey(svg),
                  width: size,
                  height: size,
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                  placeholderBuilder: (_) => fallback,
                  errorBuilder: (_, _, _) => fallback,
                );
        },
      ),
    );
  }
}

String? _canonicalCity(String? label) {
  var city = label?.trim();
  if (city == null || city.isEmpty) return null;
  if (city.endsWith('市')) city = city.substring(0, city.length - 1);
  return switch (city) {
    '臺北' => '台北',
    '臺中' => '台中',
    '桃園' => '桃园',
    '澳門' || '澳门特别行政区' || '澳門特別行政區' => '澳门',
    '香港特别行政区' || '香港特別行政區' => '香港',
    _ => city,
  };
}
