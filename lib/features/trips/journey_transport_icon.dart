import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../services/downloaded_visual_pack.dart';
import '../reference_data/domain/rail_visual_evidence.dart';
import '../transit_analysis/transaction_scene.dart';
import 'transaction_scene_icon.dart';
import 'trip_filters.dart';

/// A selection from one immutable verified pack, including a no-image result.
/// The list, moving ticket and popup may render it without consulting the store.
class JourneyTransportVisual {
  const JourneyTransportVisual._(this.operators, this._citySvg);

  factory JourneyTransportVisual.resolve({
    required DownloadedVisualPack? pack,
    required Iterable<JourneyRailVisualEndpoint> endpoints,
    required String? cityLabel,
    required bool isCrossCity,
    bool explicitLinesOnly = false,
  }) {
    final icons = <String, VisualOperatorIcon>{};
    if (pack != null && pack.schemaVersion >= 2) {
      for (final endpoint in endpoints) {
        final city = pack.operatorVisualCityCode(
          endpoint.cityCode,
          endpoint.protocol,
        );
        if (city == null) continue;
        final icon = explicitLinesOnly
            ? pack.operatorLineIcon(city, endpoint.lineCode, endpoint.protocol)
            : pack.operatorIcon(city, endpoint.lineCode, endpoint.protocol);
        if (icon != null) icons.putIfAbsent(icon.operatorId, () => icon);
      }
    }
    final city = _canonicalCity(cityLabel);
    return JourneyTransportVisual._(
      List.unmodifiable(icons.values),
      icons.isEmpty && !isCrossCity && city != null
          ? pack?.systemSvg(city)
          : null,
    );
  }

  final List<VisualOperatorIcon> operators;
  final Uint8List? _citySvg;
}

/// Uses the journey's resolved city, never the card issuer or a station-name guess.
class JourneyTransportIcon extends StatelessWidget {
  const JourneyTransportIcon({
    super.key,
    required this.mode,
    required this.cityLabel,
    required this.isCrossCity,
    this.scene,
    this.size = 21,
    this.operatorGap = 4,
    this.logoFilter,
    this.fallbackIcon,
    this.fallbackColor,
    this.visual,
  });

  final TripModeFilter mode;
  final String? cityLabel;
  final bool isCrossCity;
  final TransactionScene? scene;
  final double size;
  final double operatorGap;
  final ColorFilter? logoFilter;
  final IconData? fallbackIcon;
  final Color? fallbackColor;
  final JourneyTransportVisual? visual;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Rail is a filter, not proof that this is the city's metro system.
    final specific = scene;
    if ((visual?.operators.isEmpty ?? true) &&
        specific != null &&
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
    final selection = visual;
    if (mode == TripModeFilter.rail && selection != null) {
      if (selection.operators.isNotEmpty) {
        return FittedBox(
          key: const ValueKey('trip-operator-logos'),
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            textDirection: TextDirection.ltr,
            spacing: operatorGap,
            children: [
              for (final icon in selection.operators)
                SizedBox(
                  width: size,
                  height: size,
                  child: SvgPicture.memory(
                    icon.svg,
                    key: ValueKey('trip-operator-${icon.operatorId}'),
                    width: size,
                    height: size,
                    fit: BoxFit.contain,
                    semanticsLabel: icon.operatorName,
                    errorBuilder: (_, _, _) => fallback,
                  ),
                ),
            ],
          ),
        );
      }
      return _cityMark(selection._citySvg, fallback);
    }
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
        return _cityMark(pack?.systemSvg(city), fallback);
      },
    );
  }

  Widget _cityMark(Uint8List? svg, Widget fallback) => svg == null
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
