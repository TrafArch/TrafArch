import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../services/downloaded_visual_pack.dart';
import '../transit_analysis/transaction_scene.dart';
import 'transaction_scene_icon.dart';
import 'trip_filters.dart';

/// Uses the journey's resolved city, never the card issuer or a station-name guess.
class JourneyTransportIcon extends StatelessWidget {
  const JourneyTransportIcon({
    super.key,
    required this.mode,
    required this.cityLabel,
    required this.isCrossCity,
    this.scene,
    this.size = 21,
    this.logoFilter,
    this.fallbackIcon,
    this.fallbackColor,
  });

  final TripModeFilter mode;
  final String? cityLabel;
  final bool isCrossCity;
  final TransactionScene? scene;
  final double size;
  final ColorFilter? logoFilter;
  final IconData? fallbackIcon;
  final Color? fallbackColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Rail is a filter, not proof that this is the city's metro system.
    final specific = scene;
    if (specific != null &&
        specific != TransactionScene.metro &&
        specific != TransactionScene.bus) {
      return TransactionSceneIcon(
        scene: specific,
        color: fallbackColor ?? scheme.primary,
        size: size,
      );
    }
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
    // Header and foil must use the same verified revision on every frame,
    // including when a ticket is first mounted in a transition overlay.
    return ValueListenableBuilder<DownloadedVisualPack?>(
      valueListenable: downloadedVisualSnapshot,
      builder: (context, pack, _) {
        if (pack == null) unawaited(loadDownloadedVisualPack());
        final svg = pack?.systemSvg(city);
        return svg == null
            ? fallback
            : SvgPicture.memory(
                svg,
                key: ObjectKey(svg),
                width: size,
                height: size,
                fit: BoxFit.contain,
                colorFilter: logoFilter,
                excludeFromSemantics: true,
                placeholderBuilder: (_) => fallback,
                errorBuilder: (_, _, _) => fallback,
              );
      },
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
